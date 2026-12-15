-- Rollback of 003_community_clips.sql.
-- Published clips stay published (they live in exercise-clips, see 002).
-- Empty the community-uploads bucket first (Storage > community-uploads >
-- select all > delete), or deleting the bucket fails.
drop policy if exists "community: upload into own folder" on storage.objects;
drop policy if exists "community: read own or admin" on storage.objects;
drop policy if exists "community: delete own or admin" on storage.objects;
delete from storage.buckets where id = 'community-uploads';

drop function if exists public.log_community_upload_failure(text);
drop function if exists public.review_community_clip(uuid, boolean, text);
drop function if exists public.submit_community_clip(text, text, text, text, text, int, int, int, int, boolean, text);
drop function if exists public.community_upload_slots_ok(uuid);
drop function if exists public.community_clip_quota_ok(uuid);
drop table if exists public.community_clip_events;
drop table if exists public.community_clips;
drop function if exists public.is_admin();
drop table if exists public.admins;
