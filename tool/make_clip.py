#!/usr/bin/env python3
"""Turns a raw phone video into an exercise clip for the app.

    python3 tool/make_clip.py VIDEO EXERCISE_ID [options]

Takes MP4 or MOV in any orientation (phone rotation is applied), keeps at most 5
seconds, fits it to 16:9 and writes:
  assets/media/exercises/<id>.webp   looping animated WebP, 640x360, 15 fps
  assets/media/posters/<id>.webp     still frame for lists, 240x135
then prints the lines to put in assets/data/exercises.json (or, with --write,
updates that file itself).

With --out-dir DIR the clip is prepared for download instead of bundling:
  DIR/<id>.webp, DIR/<id>_poster.webp and DIR/<id>.json (credit)
Then run tool/build_manifest.py to publish it (see supabase/README.md).

Needs ffmpeg and ffprobe on PATH. --stick-figure also needs:
    pip install mediapipe pillow
and the pose model file (see --pose-model).

Only use videos you have the rights to: your own, or clips whose owner gave you
written permission. Re-encoding drops audio and all metadata from the source.
"""
import argparse
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile

ROOT = os.path.normpath(os.path.join(os.path.dirname(os.path.abspath(__file__)), '..'))
SEED = os.path.join(ROOT, 'assets', 'data', 'exercises.json')
CLIPS = os.path.join(ROOT, 'assets', 'media', 'exercises')
POSTERS = os.path.join(ROOT, 'assets', 'media', 'posters')

MAX_SECONDS = 5.0
WIDTH, HEIGHT, FPS = 640, 360, 15
POSTER_W, POSTER_H = 240, 136  # even numbers; ~16:9
BG = '0x0E0F12'  # app background, used for padding bars
LIME = (198, 255, 61)

# Same rules as lib/features/exercises/domain/credit.dart (the seed tests check
# the JSON against the Dart rules, so a mismatch is caught there too).
CREDIT_MAX_NAME = 40
CREDIT_MAX_URL = 200
CREDIT_HOSTS = {
    'instagram.com', 'www.instagram.com', 'tiktok.com', 'www.tiktok.com', 'youtube.com',
    'www.youtube.com', 'm.youtube.com', 'youtu.be', 'x.com', 'twitter.com', 'facebook.com',
    'www.facebook.com', 'm.facebook.com',
}


def fail(msg):
    print(f'error: {msg}', file=sys.stderr)
    sys.exit(1)


def run(cmd, **kw):
    r = subprocess.run(cmd, capture_output=True, text=kw.pop('text', True), **kw)
    if r.returncode != 0:
        tail = (r.stderr or '')[-1500:] if isinstance(r.stderr, str) else ''
        fail(f'{os.path.basename(cmd[0])} failed:\n{tail}')
    return r


def probe_info(path):
    """ffprobe facts about a video; raises ValueError if it is not one."""
    r = subprocess.run(['ffprobe', '-v', 'error', '-print_format', 'json', '-show_streams', '-show_format', path],
                       capture_output=True, text=True)
    if r.returncode != 0:
        raise ValueError('not a video')
    return _parse_probe(json.loads(r.stdout))


def _parse_probe(info):
    video = [s for s in info.get('streams', []) if s.get('codec_type') == 'video']
    if not video:
        raise ValueError('no video stream')
    v = video[0]
    w, h = int(v['width']), int(v['height'])
    rotation = 0
    for sd in v.get('side_data_list', []):
        if 'rotation' in sd:
            rotation = int(float(sd['rotation']))
    rotation = int(v.get('tags', {}).get('rotate', rotation))
    if abs(rotation) % 180 == 90:
        w, h = h, w
    duration = float(v.get('duration') or info.get('format', {}).get('duration') or 0)
    fmt = info.get('format', {}).get('format_name', '')
    return {'width': w, 'height': h, 'duration': duration, 'format': fmt, 'codec': v.get('codec_name')}


def probe(path):
    r = subprocess.run(['ffprobe', '-v', 'error', '-print_format', 'json', '-show_streams', '-show_format', path],
                       capture_output=True, text=True)
    if r.returncode != 0:
        fail(f'{os.path.basename(path)} is not a video file ffmpeg can read (expected MP4 or MOV)')
    info = json.loads(r.stdout)
    video = [s for s in info.get('streams', []) if s.get('codec_type') == 'video']
    if not video:
        fail('no video stream found')
    v = video[0]
    w, h = int(v['width']), int(v['height'])
    rotation = 0
    for sd in v.get('side_data_list', []):
        if 'rotation' in sd:
            rotation = int(float(sd['rotation']))
    rotation = int(v.get('tags', {}).get('rotate', rotation))
    if abs(rotation) % 180 == 90:
        w, h = h, w
    duration = float(v.get('duration') or info.get('format', {}).get('duration') or 0)
    fmt = info.get('format', {}).get('format_name', '')
    return {'width': w, 'height': h, 'duration': duration, 'format': fmt, 'codec': v.get('codec_name')}


def valid_name(name):
    if not name or len(name) > CREDIT_MAX_NAME or name.strip() != name or '  ' in name:
        return False
    ok = all(ch.isalnum() or ch in " ._'@-" or _is_mark(ch) for ch in name)
    return ok and any(ch.isalnum() for ch in name)


def _is_mark(ch):
    import unicodedata
    return unicodedata.category(ch).startswith('M')


def valid_url(url):
    from urllib.parse import urlsplit
    if not url or len(url) > CREDIT_MAX_URL:
        return False
    try:
        u = urlsplit(url)
        port = u.port
    except ValueError:
        return False
    return (u.scheme == 'https' and not u.username and not u.password and port in (None, 443)
            and (u.hostname or '').lower() in CREDIT_HOSTS)


def fit_filter(mode, src_w, src_h, w, h):
    src = src_w / src_h
    target = w / h
    if mode == 'auto':
        # Close to 16:9: fill the frame. Far from it (a vertical phone video): pad,
        # so heads and feet are never cut off.
        mode = 'crop' if 0.8 <= src / target <= 1.25 else 'pad'
    if mode == 'crop':
        return f'scale={w}:{h}:force_original_aspect_ratio=increase,crop={w}:{h}', mode
    return (f'scale={w}:{h}:force_original_aspect_ratio=decrease,'
            f'pad={w}:{h}:(ow-iw)/2:(oh-ih)/2:color={BG}'), mode


def encode_webp(src_args, vf, out, target_bytes, fps, width, height):
    """Animated WebP at the highest quality that fits the size target."""
    def attempt(q):
        run(['ffmpeg', '-y', '-v', 'error', *src_args, '-vf', f'{vf},fps={fps}', '-an', '-map_metadata', '-1',
             '-c:v', 'libwebp_anim', '-loop', '0', '-q:v', str(q), '-compression_level', '6', out])
        return os.path.getsize(out)

    lo, hi, best = 5, 90, None
    while lo <= hi:
        q = (lo + hi) // 2
        size = attempt(q)
        if size <= target_bytes:
            best, lo = q, q + 1
        else:
            hi = q - 1
    if best is None:
        return None
    return best, attempt(best)


def stick_figure_frames(src_args, vf, workdir, model, fps):
    """Pose landmarks of every frame drawn as a lime figure on the app background.
    Returns (frame pattern, share of frames where the pose was found)."""
    try:
        import mediapipe as mp
        import numpy as np
        from mediapipe.tasks.python import BaseOptions, vision
        from PIL import Image, ImageDraw
    except ImportError:
        fail('--stick-figure needs: pip install mediapipe pillow')
    if not model or not os.path.isfile(model):
        fail('--stick-figure needs the pose model: download pose_landmarker_full.task from\n'
             '  https://storage.googleapis.com/mediapipe-models/pose_landmarker/pose_landmarker_full/float16/latest/pose_landmarker_full.task\n'
             'and pass --pose-model PATH')
    raw = os.path.join(workdir, 'in_%04d.png')
    # Analyse at twice the output size for steadier landmarks.
    run(['ffmpeg', '-y', '-v', 'error', *src_args, '-vf', f'{vf},fps={fps}', raw])
    frames = sorted(f for f in os.listdir(workdir) if f.startswith('in_'))
    options = vision.PoseLandmarkerOptions(
        base_options=BaseOptions(model_asset_path=model),
        running_mode=vision.RunningMode.VIDEO,
        min_pose_detection_confidence=0.5,
        min_tracking_confidence=0.5,
    )
    # Body only: no face points are drawn, the head is a plain circle.
    bones = [(11, 12), (11, 13), (13, 15), (12, 14), (14, 16), (11, 23), (12, 24), (23, 24),
             (23, 25), (25, 27), (27, 29), (29, 31), (27, 31), (24, 26), (26, 28), (28, 30), (30, 32), (28, 32)]
    found, last = 0, None
    with vision.PoseLandmarker.create_from_options(options) as landmarker:
        for i, name in enumerate(frames):
            img = Image.open(os.path.join(workdir, name)).convert('RGB')
            w, h = img.size
            result = landmarker.detect_for_video(
                mp.Image(image_format=mp.ImageFormat.SRGB, data=np.asarray(img)), int(i * 1000 / fps))
            pose = result.pose_landmarks[0] if result.pose_landmarks else None
            if pose is not None and sum(p.visibility or 0 for p in pose[11:29]) / 18 >= 0.5:
                found += 1
                last = [(p.x * w, p.y * h) for p in pose]
            out = Image.new('RGB', (w, h), (14, 15, 18))
            if last is not None:  # hold the last good pose over a missed frame
                d = ImageDraw.Draw(out)
                lw = max(4, int(w / 90))
                for a, b in bones:
                    d.line([last[a], last[b]], fill=LIME, width=lw)
                for p in (11, 12, 23, 24, 13, 14, 25, 26):
                    x, y = last[p]
                    d.ellipse([x - lw / 2, y - lw / 2, x + lw / 2, y + lw / 2], fill=LIME)
                shoulder = ((last[11][0] + last[12][0]) / 2, (last[11][1] + last[12][1]) / 2)
                nose = last[0]
                r = max(lw * 2, ((last[11][0] - last[12][0]) ** 2 + (last[11][1] - last[12][1]) ** 2) ** 0.5 * 0.35)
                cx, cy = nose[0] * 0.6 + shoulder[0] * 0.4, nose[1] * 0.6 + shoulder[1] * 0.4
                d.ellipse([cx - r, cy - r, cx + r, cy + r], fill=LIME)
            out.save(os.path.join(workdir, name.replace('in_', 'out_')))
    return os.path.join(workdir, 'out_%04d.png'), (found / len(frames) if frames else 0)


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument('video')
    ap.add_argument('exercise_id')
    ap.add_argument('--start', type=float, default=0.0, help='seconds to skip at the start')
    ap.add_argument('--duration', type=float, default=MAX_SECONDS, help=f'seconds to keep (max {MAX_SECONDS:g})')
    ap.add_argument('--fit', choices=['auto', 'crop', 'pad'], default='auto',
                    help='how to reach 16:9: crop the edges or add dark bars (auto picks)')
    ap.add_argument('--size-kb', type=int, help='size target for the clip (default: 180 bundled, 250 with --out-dir)')
    ap.add_argument('--out-dir', help='prepare a clip for download (published with tool/build_manifest.py)')
    ap.add_argument('--stick-figure', action='store_true', help='replace the person by a stick figure (MediaPipe Pose)')
    ap.add_argument('--pose-model', help='path to pose_landmarker_full.task (for --stick-figure)')
    ap.add_argument('--force', action='store_true', help='keep a stick figure even when tracking was poor')
    ap.add_argument('--credit-name', help='who is in the clip (shown in the app)')
    ap.add_argument('--credit-url', help='https link to their profile (Instagram, TikTok, YouTube, X, Facebook)')
    ap.add_argument('--write', action='store_true', help='update assets/data/exercises.json directly')
    a = ap.parse_args()

    for tool in ('ffmpeg', 'ffprobe'):
        if not shutil.which(tool):
            fail(f'{tool} not found. Install ffmpeg (https://ffmpeg.org/download.html) and try again.')
    if not os.path.isfile(a.video):
        fail(f'file not found: {a.video}')
    if not re.fullmatch(r'[a-z0-9_]+', a.exercise_id):
        fail('exercise id must be lowercase letters, digits and _')
    seed = json.load(open(SEED, encoding='utf-8'))
    exercise = next((e for e in seed['exercises'] if e['id'] == a.exercise_id), None)
    if exercise is None:
        fail(f'unknown exercise id "{a.exercise_id}" (see assets/data/exercises.json)')
    if a.credit_name is not None and not valid_name(a.credit_name):
        fail('credit name: 1-40 letters, digits, spaces or . _ \' @ -, no leading/trailing spaces')
    if a.credit_url is not None and (a.credit_name is None or not valid_url(a.credit_url)):
        fail('credit url: needs --credit-name and an https link to instagram, tiktok, youtube, x or facebook')
    if a.out_dir and a.write:
        fail('--write is for bundled clips; with --out-dir use tool/build_manifest.py')
    if a.size_kb is None:
        a.size_kb = 250 if a.out_dir else 180
    if not (0 < a.duration <= MAX_SECONDS):
        fail(f'--duration must be between 0 and {MAX_SECONDS:g} seconds')

    info = probe(a.video)
    if not any(f in info['format'] for f in ('mov', 'mp4')):
        fail(f'expected MP4 or MOV, got "{info["format"]}"')
    available = info['duration'] - a.start
    if info['duration'] and available <= 0.2:
        fail(f'--start {a.start:g}s is past the end of the video ({info["duration"]:.1f}s)')
    duration = min(a.duration, available) if info['duration'] else a.duration
    src_args = ['-ss', f'{a.start:.3f}', '-t', f'{duration:.3f}', '-i', a.video]

    if a.out_dir:
        os.makedirs(a.out_dir, exist_ok=True)
        clip = os.path.join(a.out_dir, f'{a.exercise_id}.webp')
        poster = os.path.join(a.out_dir, f'{a.exercise_id}_poster.webp')
    else:
        os.makedirs(CLIPS, exist_ok=True)
        os.makedirs(POSTERS, exist_ok=True)
        clip = os.path.join(CLIPS, f'{a.exercise_id}.webp')
        poster = os.path.join(POSTERS, f'{a.exercise_id}.webp')
    target = a.size_kb * 1024

    with tempfile.TemporaryDirectory() as work:
        vf, mode = fit_filter(a.fit, info['width'], info['height'], WIDTH, HEIGHT)
        source, source_vf = src_args, vf
        if a.stick_figure:
            big_vf, _ = fit_filter(mode, info['width'], info['height'], WIDTH * 2, HEIGHT * 2)
            pattern, share = stick_figure_frames(src_args, big_vf, work, a.pose_model, FPS)
            print(f'pose found in {share:.0%} of frames')
            if share < 0.8:
                msg = (f'the pose was tracked in only {share:.0%} of frames. MediaPipe is weakest on upside-down '
                       'and horizontal bodies (handstands, planche, levers); use the real video for this one.')
                if share < 0.5 and not a.force:
                    fail(msg + ' (use --force to keep it anyway)')
                print('warning: ' + msg)
            source = ['-framerate', str(FPS), '-i', pattern]
            source_vf = f'scale={WIDTH}:{HEIGHT}'

        result = None
        for fps, w, h in ((FPS, WIDTH, HEIGHT), (FPS, 560, 316), (12, 560, 316)):
            vf_try = source_vf if (w, h) == (WIDTH, HEIGHT) else f'{source_vf},scale={w}:{h}'
            result = encode_webp(source, vf_try, clip, target, fps, w, h)
            if result:
                q, size = result
                print(f'clip: {w}x{h}, {fps} fps, {duration:.1f}s, quality {q}, {size / 1024:.0f} KB ({mode})')
                break
        if not result:
            if os.path.exists(clip):
                os.remove(clip)
            fail(f'could not get the clip under {a.size_kb} KB; try a shorter --duration')

        # Poster: the middle frame of the finished clip's source.
        mid = ['-ss', f'{a.start + duration / 2:.3f}', '-i', a.video] if not a.stick_figure else \
            ['-ss', f'{duration / 2:.3f}', '-framerate', str(FPS), '-i', source[-1]]
        pvf, _ = fit_filter(mode, info['width'], info['height'], POSTER_W, POSTER_H)
        if a.stick_figure:
            pvf = f'scale={POSTER_W}:{POSTER_H}'
        run(['ffmpeg', '-y', '-v', 'error', *mid, '-frames:v', '1', '-vf', pvf, '-map_metadata', '-1',
             '-c:v', 'libwebp', '-q:v', '70', poster])
        print(f'poster: {os.path.getsize(poster) / 1024:.0f} KB')

    if a.out_dir:
        credit = {'creditName': a.credit_name, 'creditUrl': a.credit_url if a.credit_name else None}
        with open(os.path.join(a.out_dir, f'{a.exercise_id}.json'), 'w', encoding='utf-8') as f:
            json.dump(credit, f, ensure_ascii=False)
        print(f'ready in {a.out_dir}; publish with: python3 tool/build_manifest.py {a.out_dir} --publish-dir PUBLISH_DIR')
        return

    version = int(exercise.get('mediaVersion') or 0) + 1
    fields = {'media': f'{a.exercise_id}.webp', 'poster': f'{a.exercise_id}.webp', 'mediaVersion': version}
    if a.credit_name is not None:
        fields['creditName'] = a.credit_name
        if a.credit_url is not None:
            fields['creditUrl'] = a.credit_url
    if a.write:
        exercise.update(fields)
        if a.credit_name is None:
            exercise.pop('creditName', None)
            exercise.pop('creditUrl', None)
        with open(SEED, 'w', encoding='utf-8') as f:
            json.dump(seed, f, ensure_ascii=False, indent=1)
            f.write('\n')
        print(f'updated assets/data/exercises.json ({a.exercise_id}, mediaVersion {version})')
    else:
        print(f'\nAdd to "{a.exercise_id}" in assets/data/exercises.json:')
        print(',\n'.join(f'  {json.dumps(k)}: {json.dumps(v, ensure_ascii=False)}' for k, v in fields.items()))


if __name__ == '__main__':
    main()
