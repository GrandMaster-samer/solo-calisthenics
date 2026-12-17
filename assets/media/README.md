# Exercise clips

Each exercise can show a short looping clip of a real person doing the movement,
with a credit. Until it has one, the app shows a labeled placeholder. No
third-party or copyrighted media ships with the app: only clips you filmed
yourself, or clips whose owner gave you written permission.

## Filming

* **Landscape** (phone sideways), side view, whole body in frame from head to feet.
* Plain background, good light, nobody else in the picture.
* One clean rep (or a few seconds of a hold); the app shows at most 5 seconds.
* Upside-down and horizontal skills (handstand, planche, levers) work best filmed
  exactly from the side.

## Adding a clip

You need ffmpeg (https://ffmpeg.org/download.html) and Python 3.

```bash
python3 tool/make_clip.py my_video.mov push_up --start 1.5 --write
```

This keeps at most 5 seconds from `--start`, applies the phone's rotation, fits
it to 16:9 (crops near-16:9 video, adds dark bars to vertical video so heads and
feet are never cut off), and writes:

* `assets/media/exercises/push_up.webp`: looping animated WebP, 640x360, 15 fps,
  sized to about 180 KB (it steps down to 560 px and 12 fps if needed)
* `assets/media/posters/push_up.webp`: a still frame used in lists
* with `--write`, the `media`, `poster` and `mediaVersion` fields in
  `assets/data/exercises.json`; without it, the lines to add are printed

Credit for someone else's clip:

```bash
python3 tool/make_clip.py clip.mp4 front_lever --credit-name "Athlete Name" --credit-url https://www.instagram.com/athlete --write
```

The name may use letters of any script, digits, spaces and `. _ ' @ -` (up to 40
characters). The link must be https and point to Instagram, TikTok, YouTube, X or
Facebook. The same rules are enforced by the app and checked by
`test/exercises/seed_data_test.dart`.

### Stick figure instead of the person

```bash
pip install mediapipe pillow
```

```bash
python3 tool/make_clip.py clip.mp4 push_up --stick-figure --pose-model pose_landmarker_full.task --write
```

Download the model once from
https://storage.googleapis.com/mediapipe-models/pose_landmarker/pose_landmarker_full/float16/latest/pose_landmarker_full.task.
The figure is drawn in the app's lime on its dark background: no face, no
background. The script reports how many frames it tracked and refuses below
50% (warns below 80%). Pose tracking is weakest on upside-down and horizontal
bodies, so for handstands, planche and levers use the real video.

## Size budget

The base install must stay under 40 MB (the Android release build is about
29 MB without clips). So only about 30 clips are bundled, about 180 KB each,
about 5.5 MB in total. The tests fail if a bundled clip is over 260 KB or all
bundled clips and posters together exceed 6 MB, and the GitHub build fails if an
APK reaches 40 MB. The remaining clips are downloaded by the app into its own
storage, not the install: prepare them with `--out-dir` and publish them with
`tool/build_manifest.py` (see `supabase/README.md`).

Which clip is shown: a downloaded clip if its version is higher than the bundled
one, otherwise the bundled clip, otherwise the placeholder. All three work offline.

Suggested clips to bundle (the first steps people see):

* Push: wall_push_up, incline_push_up, knee_push_up, push_up, pike_push_up
* Dip: bench_dip, support_hold, dip
* Pull: dead_hang, scapular_pull_up, negative_pull_up, chin_up, pull_up
* Row: high_row, australian_row
* Legs: assisted_squat, bodyweight_squat, split_squat, glute_bridge, single_leg_glute_bridge
* Core: lying_knee_raise, hanging_knee_raise, knee_plank, plank, side_plank, hollow_body_hold,
  foot_supported_l_sit, tuck_l_sit
* Handstand: wall_walk, chest_to_wall_handstand

Each time you replace a clip, `--write` raises its `mediaVersion`.
