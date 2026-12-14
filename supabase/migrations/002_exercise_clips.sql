-- Solo Calisthenics: published exercise clips (stage 2).
-- Run once in the Supabase SQL editor, after setup.sql.
-- Rollback: 002_exercise_clips_down.sql.
--
-- A public, read-only bucket. Anyone can download a published clip by its URL
-- (that is what the app does, without signing in). Nobody can upload, replace or
-- delete through the API: there are no write policies, so only the dashboard and
-- the service-role key (never in the app) can change its contents.

insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values (
  'exercise-clips',
  'exercise-clips',
  true,
  307200,                                  -- 300 KB per file
  array['image/webp', 'application/json']  -- clips, posters, manifest.json
)
on conflict (id) do update
  set public = excluded.public,
      file_size_limit = excluded.file_size_limit,
      allowed_mime_types = excluded.allowed_mime_types;
