-- Rollback of 002_exercise_clips.sql.
-- Empty the bucket first (Storage > exercise-clips > select all > delete), or
-- this fails. Apps keep showing the clips they already downloaded and fall
-- back to bundled clips; their next check simply finds no manifest.
delete from storage.buckets where id = 'exercise-clips';
