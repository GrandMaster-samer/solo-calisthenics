-- Solo Calisthenics: community clip submissions (stage 3).
-- Run once in the Supabase SQL editor, after setup.sql and 002.
-- Rollback: 003_community_clips_down.sql.
--
-- Flow: a signed-in user uploads a short video into their own folder of the
-- private `community-uploads` bucket, then calls submit_community_clip(). The
-- row starts as 'pending'. Only an admin can approve or reject it
-- (review_community_clip). The publishing job (GitHub Action, service-role key,
-- never in the app) converts approved clips, publishes them to exercise-clips,
-- marks them 'published' and deletes the original.
--
-- Clients never insert or update rows directly: there are no insert/update
-- policies. Everything goes through the two functions below, which check
-- quotas, validate input and log what they refuse.

-- 1. Admins -----------------------------------------------------------------
-- After your first sign-in:
--   insert into public.admins (user_id) select id from auth.users where email = 'you@example.com';
create table if not exists public.admins (
  user_id uuid primary key references auth.users (id) on delete cascade
);
alter table public.admins enable row level security;  -- no policies: read via is_admin() only

create or replace function public.is_admin()
returns boolean
language sql stable security definer set search_path = public
as $$ select exists (select 1 from public.admins where user_id = auth.uid()) $$;

-- 2. Submissions ---------------------------------------------------------------
create table if not exists public.community_clips (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references auth.users (id) on delete cascade,
  exercise_id text not null check (exercise_id ~ '^[a-z0-9_]{1,64}$'),
  video_path text check (video_path is null
    or video_path ~ '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}/[0-9]{10,16}\.mp4$'),
  -- The app allows only letters, digits, spaces and . _ ' @ -; the server refuses
  -- markup, control and direction-override characters, and the publishing job
  -- checks the app's exact rule again before anything becomes public.
  credit_name text not null check (
    char_length(credit_name) between 1 and 40
    and credit_name = btrim(credit_name)
    and position('  ' in credit_name) = 0
    and credit_name !~ '[[:cntrl:]<>"`{}\[\]\\/=:;&%$#*+|~^]'
    and credit_name !~ '[‪-‮⁦-⁩‎‏]'),
  credit_url text check (credit_url is null or (
    char_length(credit_url) <= 200
    and credit_url ~ '^https://(www\.|m\.)?(instagram\.com|tiktok\.com|youtube\.com|youtu\.be|x\.com|twitter\.com|facebook\.com)(/[^[:space:][:cntrl:]<>"`]*)?$')),
  note text not null default '' check (
    char_length(note) <= 300
    and note !~ '[\x01-\x09\x0B-\x1F\x7F‪-‮⁦-⁩]'),
  duration_ms int not null check (duration_ms between 1000 and 5500),
  width int not null check (width between 1 and 8192),
  height int not null check (height between 1 and 8192),
  size_bytes int not null check (size_bytes between 1 and 20971520),
  age_confirmed boolean not null check (age_confirmed),
  consent_version text not null check (consent_version = '2026-12-v1'),
  consented_at timestamptz not null default now(),
  status text not null default 'pending' check (status in ('pending', 'approved', 'published', 'rejected')),
  review_reason text check (review_reason is null or char_length(review_reason) between 1 and 300),
  reviewed_by uuid references auth.users (id) on delete set null,
  reviewed_at timestamptz,
  published_version int,
  created_at timestamptz not null default now(),
  constraint community_clips_720p check (least(width, height) >= 720)
);
create index if not exists community_clips_user_idx on public.community_clips (user_id, created_at desc);
create index if not exists community_clips_status_idx on public.community_clips (status, created_at);
create index if not exists community_clips_exercise_idx on public.community_clips (exercise_id);
alter table public.community_clips enable row level security;

create policy "own or admin can read" on public.community_clips
  for select using (user_id = auth.uid() or public.is_admin());
create policy "withdraw own pending" on public.community_clips
  for delete using (user_id = auth.uid() and status = 'pending');

-- 3. Event log (rejected input, failed uploads, decisions) --------------------
create table if not exists public.community_clip_events (
  id bigint generated always as identity primary key,
  clip_id uuid references public.community_clips (id) on delete set null,
  user_id uuid references auth.users (id) on delete set null,
  kind text not null check (kind in ('submitted', 'refused', 'upload_failed', 'approved', 'rejected', 'published', 'publish_failed')),
  reason_code text check (reason_code is null or reason_code ~ '^[a-z_]{1,40}$'),
  created_at timestamptz not null default now()
);
create index if not exists community_clip_events_time_idx on public.community_clip_events (created_at desc);
create index if not exists community_clip_events_kind_idx on public.community_clip_events (kind, created_at desc);
alter table public.community_clip_events enable row level security;
create policy "admin reads events" on public.community_clip_events for select using (public.is_admin());

-- 4. Quotas -------------------------------------------------------------------
-- At most 3 submissions per 24 hours and 5 waiting for review, per user.
create or replace function public.community_clip_quota_ok(uid uuid)
returns boolean
language sql stable security definer set search_path = public
as $$
  select (select count(*) from public.community_clips
          where user_id = uid and created_at > now() - interval '24 hours') < 3
     and (select count(*) from public.community_clips
          where user_id = uid and status = 'pending') < 5
$$;

-- Unprocessed files in the user's upload folder (counts uploads that never
-- became a submission too).
create or replace function public.community_upload_slots_ok(uid uuid)
returns boolean
language sql stable security definer set search_path = public, storage
as $$
  select count(*) < 5 from storage.objects
  where bucket_id = 'community-uploads' and (storage.foldername(name))[1] = uid::text
$$;

-- 5. Submit (the only way to create a row) ----------------------------------
-- Returns {"ok": true, "id": ...} or {"ok": false, "code": "..."}; refusals are
-- logged rather than raised, so the log survives.
create or replace function public.submit_community_clip(
  p_exercise_id text, p_video_path text, p_credit_name text, p_credit_url text, p_note text,
  p_duration_ms int, p_width int, p_height int, p_size_bytes int,
  p_age_confirmed boolean, p_consent_version text)
returns jsonb
language plpgsql security definer set search_path = public, storage
as $$
declare
  uid uuid := auth.uid();
  obj record;
  new_id uuid;
  code text;
begin
  if uid is null then
    return jsonb_build_object('ok', false, 'code', 'not_signed_in');
  end if;
  if not public.community_clip_quota_ok(uid) then
    code := 'rate_limited';
  elsif p_video_path is null or split_part(p_video_path, '/', 1) <> uid::text then
    code := 'invalid';
  else
    select metadata into obj from storage.objects
      where bucket_id = 'community-uploads' and name = p_video_path;
    if not found then
      code := 'invalid';
    elsif coalesce(obj.metadata ->> 'mimetype', '') not in ('video/mp4', 'video/quicktime')
       or coalesce((obj.metadata ->> 'size')::bigint, 0) not between 1 and 20971520 then
      code := 'invalid';
    end if;
  end if;

  if code is null then
    begin
      insert into public.community_clips (user_id, exercise_id, video_path, credit_name, credit_url, note,
        duration_ms, width, height, size_bytes, age_confirmed, consent_version)
      values (uid, p_exercise_id, p_video_path, p_credit_name, nullif(p_credit_url, ''), coalesce(p_note, ''),
        p_duration_ms, p_width, p_height, p_size_bytes, coalesce(p_age_confirmed, false), p_consent_version)
      returning id into new_id;
    exception when check_violation or not_null_violation or invalid_text_representation then
      code := 'invalid';
    end;
  end if;

  if code is not null then
    insert into public.community_clip_events (user_id, kind, reason_code) values (uid, 'refused', code);
    return jsonb_build_object('ok', false, 'code', code);
  end if;
  insert into public.community_clip_events (clip_id, user_id, kind) values (new_id, uid, 'submitted');
  return jsonb_build_object('ok', true, 'id', new_id);
end
$$;

-- 6. Review (admin only) -------------------------------------------------------
create or replace function public.review_community_clip(p_id uuid, p_approve boolean, p_reason text)
returns jsonb
language plpgsql security definer set search_path = public
as $$
declare
  reason text := nullif(btrim(coalesce(p_reason, '')), '');
begin
  if not public.is_admin() then
    return jsonb_build_object('ok', false, 'code', 'not_allowed');
  end if;
  if not p_approve and (reason is null or char_length(reason) > 300) then
    return jsonb_build_object('ok', false, 'code', 'invalid');
  end if;
  update public.community_clips
     set status = case when p_approve then 'approved' else 'rejected' end,
         review_reason = case when p_approve then null else reason end,
         reviewed_by = auth.uid(), reviewed_at = now()
   where id = p_id and status = 'pending';
  if not found then
    return jsonb_build_object('ok', false, 'code', 'invalid');
  end if;
  insert into public.community_clip_events (clip_id, user_id, kind)
    values (p_id, auth.uid(), case when p_approve then 'approved' else 'rejected' end);
  return jsonb_build_object('ok', true);
end
$$;

-- 7. Failed uploads, reported by the app (capped at 20 a day per user) --------
create or replace function public.log_community_upload_failure(p_code text)
returns void
language plpgsql security definer set search_path = public
as $$
begin
  if auth.uid() is null or p_code !~ '^[a-z_]{1,40}$' then return; end if;
  if (select count(*) from public.community_clip_events
      where user_id = auth.uid() and kind = 'upload_failed' and created_at > now() - interval '24 hours') >= 20 then
    return;
  end if;
  insert into public.community_clip_events (user_id, kind, reason_code) values (auth.uid(), 'upload_failed', p_code);
end
$$;

revoke all on function public.submit_community_clip(text, text, text, text, text, int, int, int, int, boolean, text) from public, anon;
revoke all on function public.review_community_clip(uuid, boolean, text) from public, anon;
revoke all on function public.log_community_upload_failure(text) from public, anon;
revoke all on function public.community_clip_quota_ok(uuid) from public, anon, authenticated;
revoke all on function public.community_upload_slots_ok(uuid) from public, anon;
grant execute on function public.submit_community_clip(text, text, text, text, text, int, int, int, int, boolean, text) to authenticated;
grant execute on function public.review_community_clip(uuid, boolean, text) to authenticated;
grant execute on function public.log_community_upload_failure(text) to authenticated;
grant execute on function public.community_upload_slots_ok(uuid) to authenticated;

-- 8. Private upload bucket -------------------------------------------------------
insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('community-uploads', 'community-uploads', false, 20971520, array['video/mp4', 'video/quicktime'])
on conflict (id) do update
  set public = false,
      file_size_limit = excluded.file_size_limit,
      allowed_mime_types = excluded.allowed_mime_types;

create policy "community: upload into own folder" on storage.objects
  for insert with check (
    bucket_id = 'community-uploads'
    and (storage.foldername(name))[1] = auth.uid()::text
    and name ~ '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}/[0-9]{10,16}\.mp4$'
    and public.community_upload_slots_ok(auth.uid()));
create policy "community: read own or admin" on storage.objects
  for select using (
    bucket_id = 'community-uploads'
    and ((storage.foldername(name))[1] = auth.uid()::text or public.is_admin()));
create policy "community: delete own or admin" on storage.objects
  for delete using (
    bucket_id = 'community-uploads'
    and ((storage.foldername(name))[1] = auth.uid()::text or public.is_admin()));
-- No update policy: an uploaded file cannot be swapped after submission.
