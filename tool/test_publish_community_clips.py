#!/usr/bin/env python3
"""Tests for publish_community_clips.py with a fake Supabase and real ffmpeg.

    python3 -m unittest tool/test_publish_community_clips.py
"""
import json
import os
import shutil
import subprocess
import sys
import tempfile
import unittest
from datetime import datetime, timedelta, timezone

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import publish_community_clips as pub  # noqa: E402

HAVE_FFMPEG = shutil.which('ffmpeg') and shutil.which('ffprobe')
NOW = datetime(2026, 12, 15, 12, tzinfo=timezone.utc)


def make_video(path, w=1280, h=720, seconds=2, codec='libx264'):
    subprocess.run(['ffmpeg', '-v', 'error', '-y', '-f', 'lavfi', '-i', f'testsrc=size={w}x{h}:rate=15:duration={seconds}',
                    '-c:v', codec, '-pix_fmt', 'yuv420p', path], check=True)
    with open(path, 'rb') as f:
        return f.read()


class FakeApi:
    def __init__(self):
        self.rows = {}
        self.uploads = {}       # path -> (bytes, created_at)
        self.public = {}        # name -> bytes
        self.events = []
        self.public_cache = {}

    def add(self, row_id, exercise, data, name='Samer', url=None, status='approved'):
        path = f'11111111-1111-4111-8111-111111111111/{1765000000000 + len(self.rows)}.mp4'
        self.uploads[path] = (data, (NOW - timedelta(hours=1)).isoformat())
        self.rows[row_id] = {'id': row_id, 'exercise_id': exercise, 'credit_name': name, 'credit_url': url,
                             'video_path': path, 'status': status}
        return path

    def approved_rows(self):
        return [dict(r) for r in self.rows.values() if r['status'] == 'approved']

    def rejected_with_video(self):
        return [dict(r) for r in self.rows.values() if r['status'] == 'rejected' and r['video_path']]

    def referenced_paths(self):
        return {r['video_path'] for r in self.rows.values() if r['video_path']}

    def download_original(self, path):
        return self.uploads.get(path, (None,))[0]

    def delete_uploads(self, paths):
        for p in paths:
            self.uploads.pop(p, None)

    def list_uploads(self):
        return [(p, c) for p, (_, c) in self.uploads.items()]

    def public_manifest(self):
        raw = self.public.get('manifest.json')
        return json.loads(raw) if raw else None

    def upload_public(self, name, data, content_type, cache_seconds, upsert):
        if name in self.public and not upsert:
            raise RuntimeError('exists')
        self.public[name] = data
        self.public_cache[name] = cache_seconds

    def delete_public(self, names):
        for n in names:
            self.public.pop(n, None)

    def update_row(self, row_id, fields):
        self.rows[row_id].update(fields)

    def log_event(self, clip_id, kind, reason_code=None):
        self.events.append((clip_id, kind, reason_code))


@unittest.skipUnless(HAVE_FFMPEG, 'needs ffmpeg')
class PublishTest(unittest.TestCase):
    def setUp(self):
        self.dir = tempfile.mkdtemp()
        self.api = FakeApi()

    def tearDown(self):
        shutil.rmtree(self.dir)

    def video(self, name, **kw):
        return make_video(os.path.join(self.dir, name), **kw)

    def run_job(self, dry=False):
        work = tempfile.mkdtemp(dir=self.dir)
        pub.Publisher(self.api, work, dry_run=dry, log=lambda *_: None, now=NOW).run()

    def test_publishes_an_approved_clip_with_its_credit(self):
        self.api.add('a', 'push_up', self.video('ok.mp4'), name='سامر منذر', url='https://www.instagram.com/samer')
        self.run_job()
        row = self.api.rows['a']
        self.assertEqual(row['status'], 'published')
        self.assertEqual(row['published_version'], 1)
        self.assertIsNone(row['video_path'])
        self.assertEqual(self.api.uploads, {}, 'original deleted')
        manifest = json.loads(self.api.public['manifest.json'])
        entry = manifest['clips'][0]
        self.assertEqual(entry['exerciseId'], 'push_up')
        self.assertEqual(entry['creditName'], 'سامر منذر')
        self.assertIn('push_up_v1.webp', self.api.public)
        self.assertEqual(self.api.public['push_up_v1.webp'][:4], b'RIFF', 're-encoded WebP, not the upload')
        self.assertEqual(self.api.public_cache['manifest.json'], 60)
        self.assertIn(('a', 'published', None), self.api.events)

    def test_refuses_videos_that_fail_the_checks(self):
        self.api.add('long', 'push_up', self.video('long.mp4', seconds=8))
        self.api.add('low', 'pull_up', self.video('low.mp4', w=640, h=360))
        self.api.add('junk', 'plank', b'MZ this is not a video')
        self.api.add('credit', 'dip', self.video('c.mp4'), name='<script>')
        self.api.add('unknown', 'not_an_exercise', self.video('u.mp4'))
        self.run_job()
        codes = {e[0]: e[2] for e in self.api.events if e[1] == 'publish_failed'}
        self.assertEqual(codes, {'long': 'too_long', 'low': 'low_resolution', 'junk': 'unreadable',
                                 'credit': 'invalid_credit', 'unknown': 'unknown_exercise'})
        for r in self.api.rows.values():
            self.assertEqual(r['status'], 'rejected')
            self.assertEqual(r['review_reason'], pub.NEUTRAL_REASON)
        self.assertEqual(self.api.public, {}, 'nothing published')
        self.assertEqual(self.api.uploads, {}, 'originals deleted')

    def test_dry_run_changes_nothing(self):
        self.api.add('a', 'push_up', self.video('ok.mp4'))
        before = json.dumps(self.api.rows)
        self.run_job(dry=True)
        self.assertEqual(json.dumps(self.api.rows), before)
        self.assertEqual(self.api.public, {})
        self.assertEqual(len(self.api.uploads), 1)

    def test_a_newer_clip_replaces_the_old_version_files(self):
        self.api.add('a', 'push_up', self.video('one.mp4'))
        self.run_job()
        self.api.add('b', 'push_up', self.video('two.mp4', w=1920, h=1080, seconds=1))
        self.run_job()
        self.assertEqual(self.api.rows['b']['published_version'], 2)
        self.assertIn('push_up_v2.webp', self.api.public)
        self.assertNotIn('push_up_v1.webp', self.api.public, 'old version removed from the bucket')
        self.assertEqual(json.loads(self.api.public['manifest.json'])['clips'][0]['version'], 2)

    def test_cleans_rejected_originals_and_old_orphan_uploads(self):
        self.api.add('r', 'push_up', self.video('r.mp4'), status='rejected')
        self.api.uploads['22222222-2222-4222-8222-222222222222/1765000000999.mp4'] = (
            b'x', (NOW - timedelta(days=3)).isoformat())
        self.api.uploads['22222222-2222-4222-8222-222222222222/1765000001000.mp4'] = (
            b'x', (NOW - timedelta(hours=2)).isoformat())
        self.run_job()
        self.assertIsNone(self.api.rows['r']['video_path'])
        self.assertEqual(list(self.api.uploads), ['22222222-2222-4222-8222-222222222222/1765000001000.mp4'],
                         'only the recent orphan is kept (it may still become a submission)')


if __name__ == '__main__':
    unittest.main()
