# Connecting the optional cloud backend

The app is fully usable without any of this. Cloud features (Google sign-in,
encrypted cloud backup, coach review) only appear in builds that are given a
Supabase project. Everything here fits the Supabase free tier.

## One-time setup

1. Create a project at supabase.com (free plan).
2. SQL editor: paste and run `supabase/setup.sql`.
3. Authentication, Providers, Google: enable it. This needs an OAuth client
   from Google Cloud Console (type "Web application") whose authorised redirect
   URI is the callback URL Supabase shows on that page.
4. Authentication, URL configuration, Redirect URLs: add
   `com.grandmastersamer.solocalisthenics://login-callback`
5. Run the app with your project's URL and publishable key:

   ```bash
   flutter run --dart-define=SUPABASE_URL=https://YOUR-PROJECT.supabase.co --dart-define=SUPABASE_KEY=YOUR_PUBLISHABLE_KEY
   ```

   The publishable key is safe to ship in the app; access is enforced by the
   row-level security policies from step 2. Never put the service-role key in the app.
6. Sign in once in the app, then make yourself the coach (SQL editor):

   ```sql
   insert into public.coaches (user_id)
   select id from auth.users where email = 'you@example.com';
   ```

   Sign out and in again; the Coach inbox appears.

## Publishing exercise clips (no app update needed)

Apps built with your project check
`https://YOUR-PROJECT.supabase.co/storage/v1/object/public/exercise-clips/manifest.json`
about once a day (Settings > Exercise clips; it can be switched off). They
download only new or changed clips, check every file's SHA-256, and keep them in
app storage, so playback never needs internet. A build can also point at another
host with `--dart-define=CLIP_MANIFEST_URL=https://...`.

One-time: run `supabase/migrations/002_exercise_clips.sql` in the SQL editor
(public, read-only bucket; 300 KB per file; WebP and JSON only). Rollback:
`002_exercise_clips_down.sql`.

To publish (until the stage 3 automation exists):

1. Prepare each clip for download instead of bundling:

   ```bash
   python3 tool/make_clip.py video.mov front_lever --out-dir staging --credit-name "Athlete" --credit-url https://www.instagram.com/athlete
   ```

2. Build the manifest. Keep the `published` folder between runs; it is how
   versions keep going up:

   ```bash
   python3 tool/build_manifest.py staging --publish-dir published
   ```

3. In the dashboard (Storage > exercise-clips), upload every `.webp` from
   `published`, then `manifest.json` last, replacing the old one.

To take a clip down (for example, its owner withdraws consent), run
`python3 tool/build_manifest.py --publish-dir published --remove front_lever`,
upload the new `manifest.json` and delete the files the script lists. Apps delete
the clip on their next check.

The dashboard caches public files for up to an hour, so a new `manifest.json`
can take that long to reach apps. Clip files get a new name for every version,
so a stale cache never shows an old clip.

## Community clips (users send clips, you approve them)

Signed-in users can send a short clip of themselves for an exercise (Progress >
Share your clip, or "Share a clip of this exercise" on an exercise page). If you
approve it, it becomes that exercise's example clip, with their credit.

### One-time setup

1. SQL editor: run `supabase/migrations/003_community_clips.sql` (after 002).
2. Make yourself the admin (sign in once in the app first):

   ```sql
   insert into public.admins (user_id) select id from auth.users where email = 'you@example.com';
   ```

   Sign out and in again; "Review community clips" appears on the Share your
   clip screen.
3. GitHub > repository Settings > Secrets and variables > Actions: add
   `SUPABASE_URL` and `SUPABASE_SERVICE_ROLE_KEY` (Supabase > Project Settings >
   API). The service-role key bypasses every security rule: it lives only in
   GitHub secrets, never in the app or the repository.

### Day to day

1. In the app, open Review community clips, watch each clip, then Approve, or
   Reject with a reason (the athlete sees the reason).
2. On GitHub, Actions > Publish community clips > Run workflow. Tick "dry run"
   the first time to see what it would do. The job re-checks every approved
   clip, converts it to the app's WebP format, publishes it with the manifest,
   marks it published and deletes the original upload. Phones pick it up on
   their next daily check.

### What the phone and the server check

* On the phone: 18+ confirmed, consent terms accepted (English and Arabic,
  stored with their version), exercise chosen, MP4/MOV checked by name and file
  content, 720p or higher, trimmed to 5 seconds in the app, compressed to 720p
  without sound, at most 20 MB, credit name and link checked by the same rules
  as bundled credits.
* On the server (migration 003):
  * row-level security: users read and withdraw only their own submissions;
    nobody inserts or updates rows directly, only through
    `submit_community_clip` and, for admins, `review_community_clip`;
  * private upload bucket: video/mp4 and video/quicktime only, 20 MB, own
    folder only, fixed file-name pattern, no overwriting, at most 5 waiting files;
  * 3 submissions per 24 hours and 5 waiting per user;
  * database checks on every field (credit name without markup, control or
    direction-override characters; links https to the five known platforms
    only; 720p; 1 to 5.5 s; current consent version; age confirmed);
  * an event log (`community_clip_events`, admin-only) of refused submissions,
    failed uploads (reported by the app, max 20 a day per user), decisions,
    publications and publishing failures;
  * indexes on user, status and exercise.
* While publishing (`tool/publish_community_clips.py`): the credit is checked
  again with the app's exact rule, the original is checked with ffprobe (MP4/MOV,
  H.264/HEVC, at most 5.5 s, at least 720p) and re-encoded, so nothing uploaded
  is ever served as-is. Originals are only ever readable by their owner and
  admins (10-minute signed links); published clips are public-read.
* The app shows server problems as plain, translated messages; no server
  details reach the screen or the logs.

The migrations are tested on a real PostgreSQL by `supabase/tests/run.sh`
(also on every push, in the "Database rules and publishing tools" check).

### Rollback

Empty the `community-uploads` bucket, then run
`supabase/migrations/003_community_clips_down.sql`. Clips already published stay
published (they live in `exercise-clips`). Apps simply stop offering
submissions successfully; nothing else in the app depends on it.

## How data is protected

* **Cloud backup** is the same passphrase-encrypted file as the local export.
  It is encrypted on the phone; the server only stores ciphertext. One backup per
  user, replaced on each upload, 50 MB limit.
* **Review clips** are at most 30 seconds, compressed to 720p without audio on the
  phone, and stored in a private bucket readable only by the athlete and coaches.
* **Deletion**: a clip is deleted the moment feedback is sent. Clips older than 30
  days are deleted whenever the athlete or a coach opens the coach screens.
  This cleanup runs from the app, so a clip of someone who never opens the app
  again stays until a coach opens the inbox. For a server-side guarantee, add a
  scheduled Edge Function later that removes old objects from `review-videos`.

## Changing provider or adding payments

* All server access goes through `CloudBackend`
  (`lib/features/cloud/domain/cloud_backend.dart`). Implement it for another
  provider and return it from `connectCloudBackend` in `lib/main.dart`.
* Coach review is gated by `Entitlements` in the same file. It currently allows
  every signed-in user. Add a subscription-backed implementation and override
  `entitlementsProvider`; no screen needs to change.
