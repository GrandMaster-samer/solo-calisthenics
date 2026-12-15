-- Behaviour tests for 003_community_clips.sql. Run with supabase/tests/run.sh.
-- Every check raises on failure, so psql stops with an error.
\set ON_ERROR_STOP on

insert into auth.users values
  ('11111111-1111-4111-8111-111111111111', 'athlete@example.com'),
  ('22222222-2222-4222-8222-222222222222', 'other@example.com'),
  ('33333333-3333-4333-8333-333333333333', 'admin@example.com');
insert into public.admins values ('33333333-3333-4333-8333-333333333333');

create function pg_temp.as_user(uid text) returns void language sql
  as $$ select set_config('request.jwt.claim.sub', uid, false) $$;
create function pg_temp.check(ok boolean, what text) returns void language plpgsql
  as $$ begin if not ok then raise exception 'FAILED: %', what; end if; end $$;
-- Uploads a file the way the app does, returning its path.
create function pg_temp.upload(uid text, n int, mime text default 'video/mp4') returns text language plpgsql as $$
declare p text := uid || '/' || (1765000000000 + n)::text || '.mp4';
begin
  insert into storage.objects (bucket_id, name, metadata)
  values ('community-uploads', p, jsonb_build_object('mimetype', mime, 'size', 3000000));
  return p;
end $$;
create function pg_temp.submit(path text, name text default 'Samer', url text default null,
  w int default 1280, h int default 720, ms int default 4800, age boolean default true,
  consent text default '2026-12-v1', note text default '') returns jsonb language sql as $$
  select public.submit_community_clip('push_up', path, name, url, note, ms, w, h, 3000000, age, consent)
$$;
grant execute on all functions in schema pg_temp to authenticated;

set role authenticated;
select pg_temp.as_user('11111111-1111-4111-8111-111111111111');

-- A valid submission.
select pg_temp.check((pg_temp.submit(pg_temp.upload('11111111-1111-4111-8111-111111111111', 1),
  url => 'https://www.instagram.com/samer'))->>'ok' = 'true', 'valid submission accepted');
select pg_temp.check((select status from public.community_clips) = 'pending', 'starts pending');

-- Refusals are reported with a code and logged (the log survives).
select pg_temp.check((pg_temp.submit(pg_temp.upload('11111111-1111-4111-8111-111111111111', 2),
  name => '<script>'))->>'code' = 'invalid', 'markup in the credit name refused');
select pg_temp.check((pg_temp.submit('11111111-1111-4111-8111-111111111111/1765000000002.mp4',
  age => false))->>'code' = 'invalid', 'age must be confirmed');
select pg_temp.check((pg_temp.submit('11111111-1111-4111-8111-111111111111/1765000000002.mp4',
  consent => 'old'))->>'code' = 'invalid', 'current consent version required');
select pg_temp.check((pg_temp.submit('11111111-1111-4111-8111-111111111111/1765000000002.mp4',
  w => 640, h => 360))->>'code' = 'invalid', 'below 720p refused');
select pg_temp.check((pg_temp.submit('11111111-1111-4111-8111-111111111111/1765000000002.mp4',
  ms => 9000))->>'code' = 'invalid', 'over 5.5 s refused');
select pg_temp.check((pg_temp.submit('11111111-1111-4111-8111-111111111111/1765000000002.mp4',
  url => 'https://evil.example/x'))->>'code' = 'invalid', 'unknown link host refused');
select pg_temp.check((pg_temp.submit('11111111-1111-4111-8111-111111111111/1765000000002.mp4',
  name => E'Sam‮er'))->>'code' = 'invalid', 'direction-override character refused');
select pg_temp.check((pg_temp.submit('22222222-2222-4222-8222-222222222222/1765000000009.mp4'))->>'code'
  = 'invalid', 'someone else''s path refused');
select pg_temp.check((pg_temp.submit('11111111-1111-4111-8111-111111111111/1765000000099.mp4'))->>'code'
  = 'invalid', 'file that was never uploaded refused');
select pg_temp.check((pg_temp.submit(pg_temp.upload('11111111-1111-4111-8111-111111111111', 3, 'image/png')))->>'code'
  = 'invalid', 'non-video upload refused');
select pg_temp.check((select count(*) from public.community_clips) = 1, 'refused submissions created no rows');

-- Uploads only into the user's own folder, with the expected name, max 5 waiting.
do $$ begin
  perform pg_temp.upload('22222222-2222-4222-8222-222222222222', 1);
  raise exception 'FAILED: upload into another user''s folder';
exception when insufficient_privilege then null; end $$;
do $$ begin
  insert into storage.objects (bucket_id, name, metadata)
  values ('community-uploads', '11111111-1111-4111-8111-111111111111/../x.sh', '{}');
  raise exception 'FAILED: odd file name accepted';
exception when insufficient_privilege then null; end $$;
select pg_temp.upload('11111111-1111-4111-8111-111111111111', 4);
select pg_temp.upload('11111111-1111-4111-8111-111111111111', 5);
do $$ begin
  perform pg_temp.upload('11111111-1111-4111-8111-111111111111', 6);
  raise exception 'FAILED: sixth waiting upload accepted';
exception when insufficient_privilege then null; end $$;

-- Rate limit: 3 submissions per 24 hours.
select pg_temp.check((pg_temp.submit('11111111-1111-4111-8111-111111111111/1765000000004.mp4'))->>'ok' = 'true', 'second');
select pg_temp.check((pg_temp.submit('11111111-1111-4111-8111-111111111111/1765000000005.mp4'))->>'ok' = 'true', 'third');
select pg_temp.check((pg_temp.submit('11111111-1111-4111-8111-111111111111/1765000000002.mp4'))->>'code'
  = 'rate_limited', 'fourth in a day is rate limited');

-- No direct writes; users cannot approve their own clips.
do $$ begin
  insert into public.community_clips (user_id, exercise_id, credit_name, duration_ms, width, height,
    size_bytes, age_confirmed, consent_version)
  values (auth.uid(), 'push_up', 'x', 4000, 1280, 720, 1, true, '2026-12-v1');
  raise exception 'FAILED: direct insert allowed';
exception when insufficient_privilege then null; end $$;
update public.community_clips set status = 'approved';
select pg_temp.check((select count(*) from public.community_clips where status <> 'pending') = 0, 'cannot self-approve');
select pg_temp.check((public.review_community_clip((select id from public.community_clips limit 1), true, null))->>'code'
  = 'not_allowed', 'non-admin cannot review');
select pg_temp.check((select count(*) from public.community_clip_events) = 0, 'events hidden from users');

-- Another user sees nothing of it.
select pg_temp.as_user('22222222-2222-4222-8222-222222222222');
select pg_temp.check((select count(*) from public.community_clips) = 0, 'others cannot read submissions');
select pg_temp.check((select count(*) from storage.objects where bucket_id = 'community-uploads') = 0,
  'others cannot read uploads');

-- The admin reviews.
select pg_temp.as_user('33333333-3333-4333-8333-333333333333');
select pg_temp.check((select count(*) from public.community_clips) = 3, 'admin sees every submission');
select pg_temp.check((public.review_community_clip((select id from public.community_clips order by created_at limit 1),
  false, '  '))->>'code' = 'invalid', 'rejecting needs a reason');
select pg_temp.check((public.review_community_clip((select id from public.community_clips order by created_at limit 1),
  true, null))->>'ok' = 'true', 'admin approves');
select pg_temp.check((public.review_community_clip((select id from public.community_clips order by created_at offset 1 limit 1),
  false, 'Feet leave the frame'))->>'ok' = 'true', 'admin rejects with a reason');
select pg_temp.check((public.review_community_clip((select id from public.community_clips order by created_at limit 1),
  false, 'again'))->>'code' = 'invalid', 'a decided clip cannot be decided again');
select pg_temp.check((select count(*) from public.community_clip_events where kind = 'refused') = 11,
  'every refusal was logged');
select pg_temp.check((select count(*) from public.community_clip_events where reason_code = 'rate_limited') = 1,
  'the rate limit was logged');
select pg_temp.check((select count(*) from public.community_clip_events where kind in ('approved', 'rejected')) = 2,
  'decisions were logged');

-- The athlete can withdraw a pending clip, not a decided one.
select pg_temp.as_user('11111111-1111-4111-8111-111111111111');
delete from public.community_clips;
select pg_temp.check((select count(*) from public.community_clips) = 2, 'only the pending one was withdrawn');
select pg_temp.check((select review_reason from public.community_clips where status = 'rejected') = 'Feet leave the frame',
  'the athlete sees the reason');

-- Failed-upload reports are capped.
select public.log_community_upload_failure('network') from generate_series(1, 25);
select public.log_community_upload_failure('not a code');
reset role;
select pg_temp.check((select count(*) from public.community_clip_events where kind = 'upload_failed') = 20,
  'upload failures capped at 20 a day');

-- Not callable without signing in.
set role anon;
do $$ begin
  perform public.submit_community_clip('push_up', 'x', 'x', null, '', 4000, 1280, 720, 1, true, '2026-12-v1');
  raise exception 'FAILED: anon may submit';
exception when insufficient_privilege then null; end $$;
reset role;

\echo 'community clips: all checks passed'
