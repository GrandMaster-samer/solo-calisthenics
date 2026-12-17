#!/usr/bin/env python3
"""Publishes approved community clips (stage 3). Runs as a GitHub Action
(.github/workflows/publish-clips.yml) or on your computer:

    SUPABASE_URL=https://xyz.supabase.co SUPABASE_SERVICE_ROLE_KEY=... \\
        python3 tool/publish_community_clips.py [--dry-run]

The service-role key bypasses row-level security: keep it in GitHub secrets or
your shell, never in the app or the repository.

For every clip an admin approved it:
  1. re-checks the exercise and the credit with the app's exact rules;
  2. downloads the original and re-checks it with ffprobe (MP4/MOV, H.264 or
     HEVC video, at most 5.5 s, at least 720p);
  3. converts it with make_clip.py (re-encoding: nothing from the upload is
     published as-is), then builds the manifest with build_manifest.py;
  4. uploads the new files and manifest.json to the public exercise-clips bucket
     and removes files of replaced versions;
  5. marks the row 'published', logs it and deletes the original upload.
A clip that fails a check is marked 'rejected' with a neutral reason, logged as
'publish_failed', and its original is deleted. Originals of rejected clips and
uploads that never became a submission (older than 48 hours) are deleted too.
"""
import argparse
import json
import os
import shutil
import subprocess
import sys
import tempfile
import urllib.error
import urllib.parse
import urllib.request
from datetime import datetime, timedelta, timezone

TOOL = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, TOOL)
from make_clip import SEED, probe_info, valid_name, valid_url  # noqa: E402

UPLOADS = 'community-uploads'
PUBLIC = 'exercise-clips'
MAX_MS = 5500
MIN_SHORT_SIDE = 720
CODECS = {'h264', 'hevc'}
ORPHAN_AGE = timedelta(hours=48)
NEUTRAL_REASON = 'The clip could not be processed. Please try again with another recording.'


class SupabaseApi:
    """The few REST calls the job needs, with the service-role key."""

    def __init__(self, url, key):
        self.url = url.rstrip('/')
        self.key = key

    def _req(self, method, path, body=None, headers=None, raw=False):
        h = {'apikey': self.key, 'Authorization': f'Bearer {self.key}'}
        h.update(headers or {})
        data = body
        if body is not None and not isinstance(body, (bytes, bytearray)):
            data = json.dumps(body).encode()
            h.setdefault('Content-Type', 'application/json')
        req = urllib.request.Request(self.url + path, data=data, method=method, headers=h)
        try:
            with urllib.request.urlopen(req, timeout=60) as r:
                content = r.read()
        except urllib.error.HTTPError as e:
            if e.code == 404 and method == 'GET':
                return None
            raise RuntimeError(f'{method} {path.split("?")[0]} failed: HTTP {e.code}') from None
        if raw:
            return content
        return json.loads(content) if content else None

    def approved_rows(self):
        return self._req('GET', '/rest/v1/community_clips?status=eq.approved&select=*&order=created_at')

    def rejected_with_video(self):
        return self._req('GET', '/rest/v1/community_clips?status=eq.rejected&video_path=not.is.null&select=id,video_path')

    def referenced_paths(self):
        rows = self._req('GET', '/rest/v1/community_clips?video_path=not.is.null&select=video_path') or []
        return {r['video_path'] for r in rows}

    def download_original(self, path):
        return self._req('GET', f'/storage/v1/object/{UPLOADS}/{urllib.parse.quote(path)}', raw=True)

    def delete_uploads(self, paths):
        if paths:
            self._req('DELETE', f'/storage/v1/object/{UPLOADS}', {'prefixes': list(paths)})

    def list_uploads(self):
        """(path, created_at) of every file in the upload bucket."""
        out = []
        folders = self._req('POST', f'/storage/v1/object/list/{UPLOADS}', {'prefix': '', 'limit': 1000}) or []
        for folder in folders:
            if folder.get('id'):  # a file at the root; there should be none
                continue
            files = self._req('POST', f'/storage/v1/object/list/{UPLOADS}',
                              {'prefix': folder['name'] + '/', 'limit': 1000}) or []
            for f in files:
                out.append((f'{folder["name"]}/{f["name"]}', f.get('created_at')))
        return out

    def public_manifest(self):
        raw = self._req('GET', f'/storage/v1/object/public/{PUBLIC}/manifest.json', raw=True)
        return json.loads(raw) if raw else None

    def upload_public(self, name, data, content_type, cache_seconds, upsert):
        self._req('POST', f'/storage/v1/object/{PUBLIC}/{urllib.parse.quote(name)}', data, {
            'Content-Type': content_type,
            'cache-control': f'max-age={cache_seconds}',
            'x-upsert': 'true' if upsert else 'false',
        })

    def delete_public(self, names):
        if names:
            self._req('DELETE', f'/storage/v1/object/{PUBLIC}', {'prefixes': list(names)})

    def update_row(self, row_id, fields):
        self._req('PATCH', f'/rest/v1/community_clips?id=eq.{urllib.parse.quote(row_id)}', fields,
                  {'Prefer': 'return=minimal'})

    def log_event(self, clip_id, kind, reason_code=None):
        self._req('POST', '/rest/v1/community_clip_events',
                  {'clip_id': clip_id, 'kind': kind, 'reason_code': reason_code}, {'Prefer': 'return=minimal'})


def check_video(path):
    """None if the original is acceptable, else a reason code."""
    try:
        info = probe_info(path)
    except Exception:
        return 'unreadable'
    if not any(f in info['format'] for f in ('mov', 'mp4')):
        return 'wrong_format'
    if info['codec'] not in CODECS:
        return 'wrong_codec'
    if not info['duration'] or info['duration'] * 1000 > MAX_MS:
        return 'too_long'
    if min(info['width'], info['height']) < MIN_SHORT_SIDE:
        return 'low_resolution'
    return None


class Publisher:
    def __init__(self, api, work, dry_run=False, log=print, now=None):
        self.api = api
        self.work = work
        self.dry = dry_run
        self.log = log
        self.now = now or datetime.now(timezone.utc)
        with open(SEED, encoding='utf-8') as f:
            self.exercises = {e['id']: e for e in json.load(f)['exercises']}

    def _refuse(self, row, code):
        self.log(f'  refused ({code})')
        if self.dry:
            return
        self.api.update_row(row['id'], {'status': 'rejected', 'review_reason': NEUTRAL_REASON, 'video_path': None})
        self.api.log_event(row['id'], 'publish_failed', code)
        if row.get('video_path'):
            self.api.delete_uploads([row['video_path']])

    def run(self):
        rows = self.api.approved_rows() or []
        self.log(f'{len(rows)} approved clip(s)')
        staging = os.path.join(self.work, 'staging')
        published = os.path.join(self.work, 'published')
        originals = os.path.join(self.work, 'originals')
        for d in (staging, published, originals):
            os.makedirs(d, exist_ok=True)
        previous = self.api.public_manifest()
        if previous:
            with open(os.path.join(published, 'manifest.json'), 'w', encoding='utf-8') as f:
                json.dump(previous, f)
        before = {e[k]['url'] for e in (previous or {}).get('clips', []) for k in ('clip', 'poster')}

        ready = []
        for row in rows:
            self.log(f'- {row["id"]} {row.get("exercise_id")}')
            if row.get('exercise_id') not in self.exercises:
                self._refuse(row, 'unknown_exercise')
                continue
            name, url = row.get('credit_name'), row.get('credit_url')
            if not valid_name(name) or (url and not valid_url(url)):
                self._refuse(row, 'invalid_credit')
                continue
            data = self.api.download_original(row['video_path']) if row.get('video_path') else None
            if not data:
                self._refuse(row, 'missing_original')
                continue
            original = os.path.join(originals, f'{row["id"]}.mp4')
            with open(original, 'wb') as f:
                f.write(data)
            problem = check_video(original)
            if problem:
                self._refuse(row, problem)
                continue
            cmd = [sys.executable, os.path.join(TOOL, 'make_clip.py'), original, row['exercise_id'],
                   '--out-dir', staging, '--size-kb', '250', '--credit-name', name]
            if url:
                cmd += ['--credit-url', url]
            r = subprocess.run(cmd, capture_output=True, text=True)
            if r.returncode != 0:
                self._refuse(row, 'convert_failed')
                continue
            ready.append(row)

        if ready:
            # One clip per exercise per run: the latest approved one wins.
            r = subprocess.run([sys.executable, os.path.join(TOOL, 'build_manifest.py'), staging,
                                '--publish-dir', published], capture_output=True, text=True)
            if r.returncode != 0:
                raise RuntimeError('build_manifest failed: ' + r.stderr[-500:])
            with open(os.path.join(published, 'manifest.json'), encoding='utf-8') as f:
                manifest = json.load(f)
            after = {e[k]['url'] for e in manifest['clips'] for k in ('clip', 'poster')}
            versions = {e['exerciseId']: e['version'] for e in manifest['clips']}
            new_files = sorted(after - before)
            self.log(f'uploading {len(new_files)} file(s), then manifest.json')
            if not self.dry:
                for name in new_files:  # versioned names never change: cache for a year
                    with open(os.path.join(published, name), 'rb') as f:
                        self.api.upload_public(name, f.read(), 'image/webp', 31536000, upsert=False)
                with open(os.path.join(published, 'manifest.json'), 'rb') as f:
                    self.api.upload_public('manifest.json', f.read(), 'application/json', 60, upsert=True)
                self.api.delete_public(sorted(before - after))
                for row in ready:
                    self.api.update_row(row['id'], {
                        'status': 'published',
                        'published_version': versions.get(row['exercise_id']),
                        'video_path': None,
                    })
                    self.api.log_event(row['id'], 'published')
                    self.api.delete_uploads([row['video_path']])

        self._cleanup()
        self.log('done' + (' (dry run: nothing changed)' if self.dry else ''))

    def _cleanup(self):
        stale = self.api.rejected_with_video() or []
        orphans = []
        referenced = self.api.referenced_paths()
        for path, created in self.api.list_uploads():
            if path in referenced or not created:
                continue
            try:
                when = datetime.fromisoformat(created.replace('Z', '+00:00'))
            except ValueError:
                continue
            if self.now - when > ORPHAN_AGE:
                orphans.append(path)
        if stale or orphans:
            self.log(f'cleanup: {len(stale)} rejected original(s), {len(orphans)} orphan upload(s)')
        if self.dry:
            return
        for row in stale:
            self.api.delete_uploads([row['video_path']])
            self.api.update_row(row['id'], {'video_path': None})
        self.api.delete_uploads(orphans)


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument('--dry-run', action='store_true', help='check and convert, but change nothing')
    a = ap.parse_args()
    url, key = os.environ.get('SUPABASE_URL'), os.environ.get('SUPABASE_SERVICE_ROLE_KEY')
    if not url or not key:
        print('error: set SUPABASE_URL and SUPABASE_SERVICE_ROLE_KEY', file=sys.stderr)
        sys.exit(1)
    if not url.startswith('https://'):
        print('error: SUPABASE_URL must start with https://', file=sys.stderr)
        sys.exit(1)
    for tool in ('ffmpeg', 'ffprobe'):
        if not shutil.which(tool):
            print(f'error: {tool} not found', file=sys.stderr)
            sys.exit(1)
    with tempfile.TemporaryDirectory() as work:
        try:
            Publisher(SupabaseApi(url, key), work, dry_run=a.dry_run).run()
        except RuntimeError as e:
            # No response bodies or keys in the log.
            print(f'error: {e}', file=sys.stderr)
            sys.exit(1)


if __name__ == '__main__':
    main()
