import copy
import hashlib
import io
import json
import os
from pathlib import Path
import sys
import subprocess
import tempfile
import unittest
from unittest.mock import patch
import zipfile

ROOT = Path(__file__).resolve().parents[3]
sys.path.insert(0, str(ROOT/'release'))
import model
import fetch_artifact
import github_api
import controller
import publish

A, B, C, D = (x * 40 for x in 'abcd')
CERT = 'f' * 64


def initial():
    return model.initialize(A, '0.19.2', 42, CERT)


class LedgerTest(unittest.TestCase):
    def test_multi_commit_push_and_lost_events_drain_in_source_order(self):
        state = initial()
        # One wake-up can recover arbitrarily many source commits; no push payload
        # or run queue entry is the source of truth. Each iteration is a fresh VM run.
        history = [A] + [f'{i:040x}' for i in range(1, 251)]
        codes = []
        for i, source in enumerate(history[1:], 1):
            state, item = model.reserve(state, history, 'reconcile', str(i), '1', D)
            self.assertEqual(source, item['source'])
            self.assertEqual(f'0.19.{2+i}', item['name'])
            state = model.complete(state, item, {'id': i})
            codes.append(item['code'])
        self.assertEqual(list(range(43, 293)), codes)
        state, no_work = model.reserve(state, history, 'reconcile', '999', '1', D)
        self.assertIsNone(no_work)

    def test_failed_commit_is_not_skipped_and_code_is_burned(self):
        state, first = model.reserve(initial(), [A, B, C], 'reconcile', '1', '1', D)
        state, retry = model.reserve(state, [A, B, C], 'reconcile', '2', '1', D)
        self.assertEqual(B, retry['source'])
        self.assertEqual(first['name'], retry['name'])
        self.assertGreater(retry['code'], first['code'])
        with self.assertRaises(ValueError): model.complete(state, first, {})
        state = model.complete(state, retry, {})
        state, next_item = model.reserve(state, [A, B, C], 'reconcile', '3', '1', D)
        self.assertEqual(C, next_item['source'])

    def test_historical_pr_allocation_stable_restore_keep_one_counter(self):
        state, stable = model.reserve(initial(), [A, B], 'reconcile', '1', '1', D)
        state = model.complete(state, stable, {})
        # Existing schema-1 ledgers may contain PR allocations. Never delete or reuse them.
        pr = dict(mode='pr', source=C, code=44, name='0.19.3-pr.17.44', pr=17,
                  run='2', attempt='1', controller=D, certificate=CERT)
        state['allocations'].append(pr)
        state['next_code'] = 45
        previous = copy.deepcopy(state)
        with self.assertRaises(ValueError):
            model.reserve(state, [A, B], 'pr', '3', '1', D)
        self.assertEqual(previous, state)
        state, restore = model.reserve(state, [A, B], 'restore-main', '3', '1', D)
        state, newer = model.reserve(state, [A, B, C], 'reconcile', '4', '1', D)
        self.assertEqual([43, 44, 45, 46], [x['code'] for x in (stable, pr, restore, newer)])
        self.assertEqual(B, restore['source'])
        self.assertEqual('0.19.3+main.45', restore['name'])
        self.assertEqual('0.19.4', newer['name'])
        self.assertIn(pr, state['allocations'])
        self.assertIsNone(restore['pr'])
        self.assertIsNone(newer['pr'])

    def test_force_push_unknown_anchor_restore_backlog_and_overflow_stop(self):
        state = initial()
        for history in ([B, C], [A, A, B]):
            with self.assertRaises(ValueError): model.backlog(state, history)
        with self.assertRaises(ValueError): model.reserve(state, [A, B], 'restore-main', '1', '1', D)
        state['next_code'] = model.MAX_CODE
        state, item = model.reserve(state, [A, B], 'reconcile', '1', '1', D)
        self.assertEqual(model.MAX_CODE, item['code'])
        with self.assertRaises(ValueError): model.reserve(state, [A, B], 'reconcile', '2', '1', D)

    def test_duplicate_attempt_and_partial_job_rerun_are_refused(self):
        state, item = model.reserve(initial(), [A, B], 'reconcile', '1', '1', D)
        with self.assertRaises(ValueError): model.reserve(state, [A, B], 'reconcile', '1', '1', D)
        with self.assertRaises(ValueError): model.check_attempt(item, '1', '2')
        model.check_attempt(item, '1', '1')

    def test_first_parent_scope_is_explicit_and_semver_is_canonical(self):
        # C is a merge on main. Side-branch commits aren't first-parent entries.
        state = initial()
        self.assertEqual([B, C], model.backlog(state, [A, B, C]))
        self.assertEqual('1.2.10', model.patch('1.2.9'))
        for value in ('01.2.3', 'v1.2.3', '1.2.3-pr.1', '1.2', '1;echo x'):
            with self.assertRaises(ValueError): model.version(value)


class MonorepoTest(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.root = Path(directory.name)
        root = patch.object(controller, 'ROOT', self.root)
        root.start()
        self.addCleanup(root.stop)
        self.git('init', '-q', '--object-format=sha1')
        self.anchor = self.change('README.md')
        self.state = model.initialize(self.anchor, '0.19.26', 80, CERT)

    def git(self, *args):
        return subprocess.check_output(
            ['git', '-c', 'user.name=Fixture', '-c', 'user.email=test@example.invalid',
             '-c', 'commit.gpgSign=false', '-c', 'core.hooksPath=/dev/null', *args],
            cwd=self.root, text=True).strip()

    def change(self, *paths):
        for name in paths:
            path = self.root / name
            path.parent.mkdir(parents=True, exist_ok=True)
            with path.open('a') as f:
                f.write('fixture\n')
        self.git('add', '-A')
        self.git('commit', '-qm', 'synthetic change')
        return self.git('rev-parse', 'HEAD')

    def history(self):
        line = self.git('rev-list', '--first-parent', '--reverse', 'HEAD').splitlines()
        return controller.release_history(self.state, line)

    def test_assembly_exposes_real_detached_head_and_cleans_up_on_failure(self):
        helper = ROOT / 'release/assemble-android.sh'
        android = self.root/'android'
        android.mkdir()
        (android/'gradlew').write_text(
            'set -eu\n'
            'test "$(cat .git/HEAD)" = "$(cat ../.git/HEAD)"\n'
            'test "$2" = :app:assembleRelease\n'
            'exit "$3"\n')
        def assemble(status):
            return subprocess.run(['bash', str(helper), str(status)], cwd=self.root,
                                  capture_output=True).returncode
        self.assertNotEqual(0, assemble(0))  # Symbolic HEAD
        self.git('checkout', '-q', '--detach', self.anchor)
        for status in (0, 17):
            self.assertEqual(status, assemble(status))
            self.assertFalse(os.path.lexists(android/'.git'))
        (android/'.git').write_text('keep')
        self.assertNotEqual(0, assemble(0))
        self.assertEqual('keep', (android/'.git').read_text())

    def test_idle_wake_does_not_consume_a_version_or_write_ledger(self):
        self.change('macos/Package.swift')
        self.change('docs/new.md', 'android/README.md', '.github/workflows/macos.yml')
        self.change('README.md', 'release/notes.md')
        state, item = model.reserve(self.state, self.history(), 'reconcile', '1', '1', D)
        self.assertIsNone(item)
        self.assertEqual(self.state, state)
        with patch.object(controller, 'API') as api, patch.object(controller, 'guard', return_value=self.git('rev-parse', 'HEAD')), patch.object(sys, 'argv', ['controller', 'wake']):
            api.return_value.load.return_value = (A, self.state)
            controller.main()
            api.return_value.call.assert_not_called()
            api.return_value.save.assert_not_called()

    def test_mixed_queue_retry_restore_and_release_tools(self):
        self.change('macos/File.swift')
        first = self.change('android/app/File.kt', 'macos/File.swift')
        self.change('docs/a.md')
        second = self.change('.github/workflows/apk-release.yml')
        third = self.change('release/controller.py')
        self.change('macos/README.md')
        for run, source in enumerate([first, first, second, third], 1):
            self.state, item = model.reserve(self.state, self.history(), 'reconcile', str(run), '1', D)
            self.assertEqual((source, 80 + run), (item['source'], item['code']))
            if run != 1:  # First build was interrupted.
                self.state = model.complete(self.state, item, {})
        self.assertEqual('0.19.29', self.state['version'])
        _, item = model.reserve(self.state, self.history(), 'restore-main', '5', '1', D)
        self.assertEqual(third, item['source'])

    def test_first_parent_merge_and_move_out_of_android(self):
        self.git('checkout', '-qb', 'side')
        self.change('android/app/Source.kt')
        self.git('checkout', '-q', '-')
        self.change('macos/Package.swift')
        self.git('merge', '--no-ff', '-q', '-m', 'fixture merge', 'side')
        merge = self.git('rev-parse', 'HEAD')
        self.assertEqual([self.anchor, merge], self.history())
        self.state, item = model.reserve(self.state, self.history(), 'reconcile', '6', '1', D)
        self.state = model.complete(self.state, item, {})
        (self.root/'android/app/Source.kt').rename(self.root/'macos/Source.kt')
        moved = self.change('macos/README.md')
        self.assertEqual(moved, self.history()[-1])

    def test_skipped_paths_cannot_hide_a_lost_cursor(self):
        tip = self.change('macos/File.swift')
        with self.assertRaises(ValueError):
            controller.release_history(self.state, [tip])


class AuthorizationTest(unittest.TestCase):
    def env(self):
        return dict(GITHUB_REPOSITORY=model.REPOSITORY, VD_REPOSITORY_ID=model.REPOSITORY_ID,
                    VD_OWNER_ID=model.OWNER_ID, GITHUB_REF='refs/heads/main',
                    GITHUB_EVENT_NAME='workflow_dispatch', VD_ACTOR_ID=model.OWNER_ID,
                    GITHUB_TRIGGERING_ACTOR='IlyasYOY', GITHUB_ACTOR='IlyasYOY',
                    VD_RELEASES_ENABLED='true', VD_PR_ENABLED='true')

    def test_api_uses_active_name_only_for_the_same_repository(self):
        for name in ('IlyasYOY/android-voice-dictation', 'IlyasYOY/voice-dictation'):
            env = dict(self.env(), GITHUB_REPOSITORY=name)
            model.authorize(env, 'reconcile')
            with patch.dict(os.environ, env):
                self.assertEqual('https://api.github.com/repos/' + name, github_api.API().root)
            with self.assertRaises(ValueError):
                model.authorize(dict(env, VD_REPOSITORY_ID='999'), 'reconcile')

    def test_owner_only_and_no_untrusted_ref_or_event(self):
        env = self.env()
        for operation in ('restore-main', 'reconcile'):
            model.authorize(env, operation)
        with self.assertRaises(ValueError):
            model.authorize(env, 'pr')
        for field, value in [('GITHUB_REF', 'refs/pull/17/merge'), ('GITHUB_REPOSITORY', 'attacker/fork'),
                             ('VD_REPOSITORY_ID', '123'), ('VD_OWNER_ID', '123'),
                             ('VD_ACTOR_ID', '123'), ('GITHUB_TRIGGERING_ACTOR', 'other'),
                             ('GITHUB_EVENT_NAME', 'pull_request_target')]:
            changed = dict(env, **{field: value})
            with self.subTest(field=field):
                with self.assertRaises(ValueError): model.authorize(changed, 'restore-main')

    def test_flags_default_off_bot_cannot_request_restore_or_initialize(self):
        env = self.env()
        env.pop('VD_RELEASES_ENABLED'); env.pop('VD_PR_ENABLED')
        for operation in ('pr', 'restore-main', 'reconcile'):
            with self.assertRaises(ValueError): model.authorize(env, operation)
        model.authorize(env, 'initialize')
        env.update(GITHUB_ACTOR='github-actions[bot]', VD_ACTOR_ID='41898282', GITHUB_TRIGGERING_ACTOR='github-actions[bot]', VD_RELEASES_ENABLED='true')
        model.authorize(env, 'reconcile')
        for operation in ('pr', 'restore-main', 'initialize'):
            with self.assertRaises(ValueError): model.authorize(env, operation)

    def test_guard_rejects_source_removed_from_main_after_planning(self):
        state, item = model.reserve(initial(), [A, B, C], 'reconcile', '123', '1', D)
        class FakeAPI:
            def call(self, path): return dict(object=dict(sha=C))
            def load(self): return D, state
        env = dict(self.env(), GITHUB_EVENT_NAME='push', VD_CONTROLLER=D, VD_CERTIFICATE=CERT,
                   GITHUB_RUN_ID='123', GITHUB_RUN_ATTEMPT='1')
        def git(*args): return '\n'.join([A, B, C]) if args[0] == 'rev-list' else 'android/app/file'
        with patch.dict(os.environ, env), patch.object(controller, 'fingerprint', return_value='same'), patch.object(controller, 'git', side_effect=git):
            controller.guard(FakeAPI(), item)
            with patch.object(controller, 'git', return_value='\n'.join([A, C])):
                with self.assertRaises(ValueError): controller.guard(FakeAPI(), item)

    def test_restore_guard_rechecks_published_main_and_refuses_legacy_pr(self):
        state, stable = model.reserve(initial(), [A, B], 'reconcile', '1', '1', D)
        state = model.complete(state, stable, {})
        state, restore = model.reserve(state, [A, B], 'restore-main', '2', '1', D)
        class FakeAPI:
            def call(self, path): return dict(object=dict(sha=C))
            def load(self): return D, state
        env = dict(self.env(), VD_CONTROLLER=D, VD_CERTIFICATE=CERT,
                   GITHUB_RUN_ID='2', GITHUB_RUN_ATTEMPT='1')
        with patch.dict(os.environ, env), patch.object(controller, 'fingerprint', return_value='same'), patch.object(controller, 'git', return_value='\n'.join([A, B])):
            controller.guard(FakeAPI(), restore)
            with self.assertRaises(ValueError):
                controller.guard(FakeAPI(), dict(restore, mode='pr', pr=17))
            with patch.object(controller, 'git', return_value='\n'.join([A, C])):
                with self.assertRaises(ValueError):
                    controller.guard(FakeAPI(), restore)
            with patch.object(controller, 'git', return_value='\n'.join([A, B, C])):
                with self.assertRaises(ValueError):
                    controller.guard(FakeAPI(), restore)

    def test_guard_rejects_changed_controller_and_superseded_allocation(self):
        state, item = model.reserve(initial(), [A, B], 'reconcile', '123', '1', D)
        class FakeAPI:
            def call(self, path): return dict(object=dict(sha=C))
            def load(self): return D, state
        env = dict(self.env(), GITHUB_EVENT_NAME='push', VD_CONTROLLER=D, VD_CERTIFICATE=CERT,
                   GITHUB_RUN_ID='123', GITHUB_RUN_ATTEMPT='1')
        with patch.dict(os.environ, env), patch.object(controller, 'git', return_value=''):
            with patch.object(controller, 'fingerprint', side_effect=['old', 'new']):
                with self.assertRaises(ValueError): controller.guard(FakeAPI(), item)
            state['next_code'] += 1
            with patch.object(controller, 'fingerprint', return_value='same'):
                with self.assertRaises(ValueError): controller.guard(FakeAPI(), item)


class DistributionWorkflowTest(unittest.TestCase):
    def test_ordinary_checks_have_main_only_installable_uploads(self):
        gate = "if: github.ref == 'refs/heads/main' && (github.event_name == 'push' || github.event_name == 'workflow_dispatch')"
        for client, step in [('android', 'Upload debug APK'), ('macos', 'Upload ad hoc signed development build')]:
            workflow = (ROOT / f'.github/workflows/{client}.yml').read_text()
            self.assertIn('  pull_request:', workflow)
            self.assertIn('  workflow_dispatch:', workflow)
            self.assertIn(f'- name: {step}\n        {gate}', workflow)
        android = (ROOT / '.github/workflows/android.yml').read_text()
        self.assertIn('- name: Upload reports\n        if: always()', android)

    def test_preview_inputs_and_signing_paths_are_removed(self):
        mac = (ROOT / '.github/workflows/macos.yml').read_text()
        for obsolete in ('preview_pr', 'preview_sha', 'plan-preview', 'macos-preview-signing'):
            self.assertNotIn(obsolete, mac)
        self.assertIn("github.repository == 'IlyasYOY/voice-dictation' && github.ref == 'refs/heads/main' &&\n      github.event_name == 'push'", mac)
        self.assertIn("github.event_name == 'push' && github.ref == 'refs/heads/main' &&\n      needs.check.result == 'success' && needs.sign.result == 'success'", mac)
        self.assertIn('name: macos-main-signing', mac)
        self.assertIn('disk-image/Voice-Dictation-macOS-arm64.dmg macos/Info.plist', mac)
        apk = (ROOT / '.github/workflows/apk-release.yml').read_text()
        self.assertIn('options: [reconcile, restore-main, initialize]', apk)
        self.assertIn("github.ref == 'refs/heads/main' &&", apk)
        self.assertNotIn("inputs.operation == 'pr'", apk)
        self.assertNotIn('inputs.pr', apk)
        self.assertNotIn('VD_PR:', apk)


class ArchiveTest(unittest.TestCase):
    def raw(self, members):
        stream = io.BytesIO()
        with zipfile.ZipFile(stream, 'w', compression=zipfile.ZIP_DEFLATED) as archive:
            for name, body in members: archive.writestr(name, body)
        return stream.getvalue()

    def test_only_fixed_members_are_written(self):
        with tempfile.TemporaryDirectory() as root:
            dest = Path(root)/'output'
            fetch_artifact.extract(self.raw([('app.apk', b'fixture'), ('request.json', b'{}')]), dest, ('app.apk', 'request.json'))
            self.assertEqual(b'fixture', (dest/'app.apk').read_bytes())

    def test_traversal_extra_duplicate_symlink_and_bomb_refused(self):
        bad = [self.raw([('../app.apk', b'bad')]), self.raw([('/app.apk', b'bad')]),
               self.raw([('app.apk', b'good'), ('extra', b'bad')]),
               self.raw([('request.json', b'x'*16385)])]
        member = zipfile.ZipInfo('app.apk'); member.external_attr = (0o120777 << 16)
        bad.append(self.raw([(member, b'/etc/passwd')]))
        with self.assertWarns(UserWarning): bad.append(self.raw([('app.apk', b'a'), ('app.apk', b'b')]))
        for raw in bad:
            with tempfile.TemporaryDirectory() as root:
                with self.assertRaises(ValueError): fetch_artifact.extract(raw, Path(root)/'out', ('app.apk',))
                self.assertFalse((Path(root)/'out').exists())

    def test_native_apk_can_be_larger_than_transport_limit_without_disabling_member_bounds(self):
        with tempfile.TemporaryDirectory() as root, patch.object(fetch_artifact, 'MAX_ZIP', 2000), patch.object(fetch_artifact, 'MAX_APK_BYTES', 4000):
            raw = self.raw([('app.apk', b'x' * 3000)])
            dest = Path(root) / 'valid'
            fetch_artifact.extract(raw, dest, ('app.apk',))
            self.assertEqual(3000, (dest / 'app.apk').stat().st_size)
            oversized = self.raw([('app.apk', b'x' * 4001)])
            dest = Path(root) / 'invalid'
            with self.assertRaises(ValueError):
                fetch_artifact.extract(oversized, dest, ('app.apk',))
            self.assertFalse(dest.exists())

    def test_immutable_artifact_digest_and_run_are_checked_before_extraction(self):
        raw = self.raw([('app.apk', b'fixture'), ('request.json', b'{}')])
        class FakeAPI:
            def call(self, path):
                return dict(id=7, workflow_run=dict(id=123), expired=False, size_in_bytes=len(raw))
        with tempfile.TemporaryDirectory() as root, patch.object(fetch_artifact, 'API', FakeAPI), patch.object(fetch_artifact, 'download', return_value=raw):
            destination = str(Path(root)/'output')
            with patch.dict(os.environ, dict(GITHUB_RUN_ID='123', VD_ARTIFACT_DIGEST='0'*64)), patch.object(sys, 'argv', ['fetch', 'trusted', '7', destination]):
                with self.assertRaises(ValueError): fetch_artifact.main()
                self.assertFalse(Path(destination).exists())
                os.environ['VD_ARTIFACT_DIGEST'] = hashlib.sha256(raw).hexdigest()
                fetch_artifact.main()
                self.assertEqual(b'fixture', (Path(destination)/'app.apk').read_bytes())
            with patch.dict(os.environ, dict(GITHUB_RUN_ID='124', VD_ARTIFACT_DIGEST=hashlib.sha256(raw).hexdigest())), patch.object(sys, 'argv', ['fetch', 'trusted', '7', str(Path(root)/'wrong-run')]):
                with self.assertRaises(ValueError): fetch_artifact.main()


class RecoveryTest(unittest.TestCase):
    def test_publish_success_lost_ledger_response_is_recovered_once(self):
        state, item = model.reserve(initial(), [A, B], 'reconcile', '1', '1', D)
        release = dict(id=7, html_url='https://example.invalid/release', draft=False,
                       assets=[dict(name=x) for x in ('voice-dictation.apk', 'verification.json', 'SHA256SUMS')],
                       body='verified' + publish.MARKER + json.dumps(dict(item=item, ready=True, apk_sha256='a'*64)) + ' -->')
        class FakeAPI:
            def call(self, path, **kwargs):
                if path.startswith('/git/ref/tags/'): return dict(object=dict(type='commit', sha=B))
                if path.endswith('v0.19.4'): return None
                return release
        fixed = publish.recover(FakeAPI(), state)
        self.assertEqual(B, fixed['cursor'])
        self.assertEqual('0.19.3', fixed['version'])
        self.assertEqual(fixed, publish.recover(FakeAPI(), fixed))
        for change in (dict(draft=True),):
            release.update(change)
            self.assertEqual(state, publish.recover(FakeAPI(), state))

    def test_git_ref_update_is_non_forced_child_commit(self):
        class FakeAPI(github_api.API):
            def __init__(self): self.calls = []
            def call(self, path, method='GET', data=None, **kwargs):
                self.calls.append((path, method, data))
                return dict(sha=C)
        api = FakeAPI()
        api.save(B, initial())
        self.assertEqual([B], api.calls[-2][2]['parents'])
        self.assertEqual(('/git/refs/heads/release-ledger', 'PATCH', dict(sha=C, force=False)), api.calls[-1])

    def test_unknown_release_or_wrong_tag_never_advances_cursor(self):
        state, item = model.reserve(initial(), [A, B], 'reconcile', '1', '1', D)
        class FakeAPI:
            def call(self, path, **kwargs):
                if path.startswith('/git/ref/tags/'):
                    return dict(object=dict(type='commit', sha=C))
                return dict(id=7, draft=False, assets=[], body='unrelated')
        with self.assertRaises(ValueError): publish.recover(FakeAPI(), state)
        self.assertEqual(A, state['cursor'])


if __name__ == '__main__': unittest.main()
