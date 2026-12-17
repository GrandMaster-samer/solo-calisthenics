#!/usr/bin/env python3
"""Builds the clip manifest the app downloads (stage 2).

    python3 tool/build_manifest.py STAGING_DIR --publish-dir PUBLISH_DIR [--remove ID ...]

STAGING_DIR holds clips prepared with `tool/make_clip.py VIDEO ID --out-dir STAGING_DIR`.
PUBLISH_DIR mirrors the `exercise-clips` bucket: it keeps manifest.json and the
versioned files from earlier runs, so versions only go up.

For each staged clip it:
  * checks the exercise exists, the files are real WebP within the size limits,
    and the credit follows the app's rules;
  * gives it a version higher than the published one and the bundled one
    (unchanged files keep their version; a credit-only change keeps the version);
  * copies it to PUBLISH_DIR as <id>_v<version>.webp and <id>_v<version>_poster.webp
    (new names per version, so no cache ever serves an old file).

--remove ID takes an exercise's clip out of the manifest (for example when its
owner withdraws consent). Apps delete it on their next check.

Then upload everything in PUBLISH_DIR to the bucket (manifest.json last), see
supabase/README.md.
"""
import argparse
import hashlib
import json
import os
import shutil
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from make_clip import SEED, valid_name, valid_url  # noqa: E402

MAX_CLIP = 300 * 1024    # same limits as lib/features/exercises/media/clip_manifest.dart
MAX_POSTER = 60 * 1024


def fail(msg):
    print(f'error: {msg}', file=sys.stderr)
    sys.exit(1)


def sha256(path):
    h = hashlib.sha256()
    with open(path, 'rb') as f:
        h.update(f.read())
    return h.hexdigest()


def is_webp(path):
    with open(path, 'rb') as f:
        head = f.read(12)
    return len(head) == 12 and head[:4] == b'RIFF' and head[8:12] == b'WEBP'


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument('staging', nargs='?', help='folder with clips from make_clip.py --out-dir')
    ap.add_argument('--publish-dir', required=True)
    ap.add_argument('--remove', action='append', default=[], metavar='ID')
    a = ap.parse_args()

    seed = {e['id']: e for e in json.load(open(SEED, encoding='utf-8'))['exercises']}
    os.makedirs(a.publish_dir, exist_ok=True)
    manifest_path = os.path.join(a.publish_dir, 'manifest.json')
    previous = {}
    if os.path.exists(manifest_path):
        for e in json.load(open(manifest_path, encoding='utf-8')).get('clips', []):
            previous[e['exerciseId']] = e
    entries = dict(previous)

    staged = []
    if a.staging:
        staged = sorted(f[:-5] for f in os.listdir(a.staging)
                        if f.endswith('.webp') and not f.endswith('_poster.webp'))
    removing = set(a.remove)
    for id in staged:
        if id in removing:
            continue
        if id not in seed:
            fail(f'{id}: unknown exercise id')
        clip = os.path.join(a.staging, f'{id}.webp')
        poster = os.path.join(a.staging, f'{id}_poster.webp')
        if not os.path.exists(poster):
            fail(f'{id}: poster missing (make it with make_clip.py --out-dir)')
        for path, limit in ((clip, MAX_CLIP), (poster, MAX_POSTER)):
            if not is_webp(path):
                fail(f'{os.path.basename(path)} is not a WebP file')
            if os.path.getsize(path) > limit:
                fail(f'{os.path.basename(path)} is over {limit // 1024} KB')
        credit = {}
        credit_file = os.path.join(a.staging, f'{id}.json')
        if os.path.exists(credit_file):
            credit = json.load(open(credit_file, encoding='utf-8'))
        name, url = credit.get('creditName'), credit.get('creditUrl')
        if name is not None and not valid_name(name):
            fail(f'{id}: credit name not allowed: {name!r}')
        if url is not None and (name is None or not valid_url(url)):
            fail(f'{id}: credit link not allowed: {url!r}')

        clip_sha, poster_sha = sha256(clip), sha256(poster)
        prev = previous.get(id)
        if prev and prev['clip']['sha256'] == clip_sha and prev['poster']['sha256'] == poster_sha:
            version = prev['version']
            note = 'unchanged' if (prev.get('creditName'), prev.get('creditUrl')) == (name, url) else 'credit updated'
        else:
            version = max(prev['version'] if prev else 0, int(seed[id].get('mediaVersion') or 0)) + 1
            note = f'new version {version}'
        clip_name, poster_name = f'{id}_v{version}.webp', f'{id}_v{version}_poster.webp'
        shutil.copyfile(clip, os.path.join(a.publish_dir, clip_name))
        shutil.copyfile(poster, os.path.join(a.publish_dir, poster_name))
        entries[id] = {
            'exerciseId': id,
            'version': version,
            'clip': {'url': clip_name, 'sha256': clip_sha, 'bytes': os.path.getsize(clip)},
            'poster': {'url': poster_name, 'sha256': poster_sha, 'bytes': os.path.getsize(poster)},
            'creditName': name,
            'creditUrl': url if name else None,
        }
        print(f'{id}: {note}')

    for id in a.remove:
        # Also drop it from staging, so a later run cannot publish it again.
        if a.staging:
            for name in (f'{id}.webp', f'{id}_poster.webp', f'{id}.json'):
                path = os.path.join(a.staging, name)
                if os.path.exists(path):
                    os.remove(path)
        if entries.pop(id, None) is None:
            print(f'warning: {id} was not in the manifest')
        else:
            print(f'{id}: removed')

    referenced = {e[k]['url'] for e in entries.values() for k in ('clip', 'poster')}
    stale = sorted(f for f in os.listdir(a.publish_dir) if f.endswith('.webp') and f not in referenced)
    for f in stale:
        os.remove(os.path.join(a.publish_dir, f))

    manifest = {'version': 1, 'clips': [entries[k] for k in sorted(entries)]}
    with open(manifest_path, 'w', encoding='utf-8') as f:
        json.dump(manifest, f, ensure_ascii=False, indent=1)
        f.write('\n')
    print(f'\nmanifest.json: {len(entries)} clips')
    print('Upload to the exercise-clips bucket: every .webp first, then manifest.json.')
    if stale:
        print('No longer used (delete them from the bucket too): ' + ', '.join(stale))


if __name__ == '__main__':
    main()
