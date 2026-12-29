#!/usr/bin/env python3
"""DISPLAY-FREE fixtures in copied checkouts; never runs the native display worker."""
import importlib.util
from contextlib import contextmanager
import json
import os
from pathlib import Path
import shutil
import shlex
import signal
import subprocess
import sys
import tempfile
import time
import unittest
from unittest.mock import MagicMock, patch

BASE_ENV = {k: v for k, v in os.environ.items() if not k.startswith('JARVIS_TEST_')}
ROOT = Path(__file__).resolve().parent.parent
SOURCE = ROOT / 'scripts/test-display/supervisor.py'


class SupervisorTests(unittest.TestCase):
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory(prefix='jd-', dir='/private/tmp' if sys.platform == 'darwin' else '/tmp')
        self.addCleanup(self.temporary.cleanup)
        self.root = Path(self.temporary.name).resolve()
        self.repo = self.root / 'A'
        shutil.copytree(ROOT / 'scripts/test-display', self.repo / 'scripts/test-display')
        (self.repo / 'scripts/lib').mkdir()
        shutil.copy2(ROOT / 'scripts/lib/test-command-ownership.py', self.repo / 'scripts/lib')
        self.source = self.repo / 'scripts/test-display/supervisor.py'
        # The fake backend and fixture namespace exist only in this copied checkout.
        text = self.source.read_text().replace("Path('/Users/Shared/JarvisTestDisplay')", repr(self.root / 'lease'))
        text = text.replace("PosixPath(", "Path(")
        text = text.replace('parent.st_uid != 0 or not parent.st_mode & stat.S_ISVTX', 'parent.st_uid != os.getuid()')
        text = text.replace('WAIT_SECONDS = 120', 'WAIT_SECONDS = 0.4')
        text = text.replace('WORKER_SECONDS = 20', 'WORKER_SECONDS = 1')
        text = text.replace('EXIT_SECONDS = 15', 'EXIT_SECONDS = 0.4')
        text = text.replace('COMMAND_SECONDS = 7200', 'COMMAND_SECONDS = 15')
        a, b = text.index('def worker_command():'), text.index('\n\nclass Supervisor:')
        text = text[:a] + "def worker_command():\n    return [sys.executable, str(HERE / 'fake-worker.py')]\n" + text[b:]
        text = text.replace("str(bundle / 'Contents/MacOS/JarvisApp')", 'executable(os.getpid())')
        text = text.replace('            protect_apps()', '            pass  # fixture checkout: no desktop preflight')
        self.source.write_text(text)
        (self.source.parent / 'fake-worker.py').write_text('''import json, sys
print(json.dumps({'display': 77, 'uuid': 'fixture-uuid', 'expected_profile': 'fixture.icc', 'retained': False}), flush=True)
if sys.stdin.readline() == 'finish\\n': print('{"finished": true}', flush=True)
''')
        catalog = self.repo / 'Tests/JarvisLiveTests/Scenarios'
        catalog.mkdir(parents=True)
        shutil.copyfile(ROOT / 'Tests/JarvisLiveTests/Scenarios/evaluation-suites.json', catalog / 'evaluation-suites.json')
        spec = importlib.util.spec_from_file_location('fixture_supervisor', self.source)
        self.module = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(self.module)
        self.script('python3 "$JARVIS_TEST_SUPERVISOR" admit\n')
        self.processes = []
        self.addCleanup(self.reap)

    def test_replay_is_headless_but_app_suite_retains_display(self):
        requires = self.module.requires_test_display
        self.assertFalse(requires('run-live-tests.sh', ['--suite', 'coaching/intervention']))
        self.assertFalse(requires('run-live-tests.sh', ['--suite=coaching/intervention', '--repeat', '3']))
        self.assertTrue(requires('run-live-tests.sh', ['--suite', 'app/coaching']))
        self.assertTrue(requires('run-live-tests.sh', ['A']))
        self.assertTrue(requires('run-live-tests.sh', ['--suite', 'coaching/intervention', '--suite', 'app/coaching']))
        self.assertTrue(requires('run-tests.sh', ['--suite', 'coaching/intervention']))
        manifest = self.repo / 'Tests/JarvisLiveTests/Scenarios/evaluation-suites.json'
        catalog = json.loads(manifest.read_text())
        catalog['suites'].append({'id': 'coaching/another', 'executor': 'coachingReplay'})
        manifest.write_text(json.dumps(catalog))
        self.assertFalse(requires('run-live-tests.sh', ['--suite', 'coaching/another']))
        manifest.write_text('{}')
        self.assertTrue(requires('run-live-tests.sh', ['--suite', 'coaching/intervention']))

    def reap(self):
        for process in self.processes:
            if process.poll() is None:
                try: os.killpg(process.pid, signal.SIGKILL)
                except ProcessLookupError: pass
            process.communicate(timeout=3)

    def script(self, text, name='run-tests.sh'):
        path = self.repo / 'scripts' / name
        path.write_text('#!/bin/bash\nset -eu\n' + text)
        return path

    def prepare(self, **values):
        lease = self.module.Lease()
        try:
            self.module.durable(lease.path, {**lease.state, **values})
        finally:
            os.close(lease.fd)

    def start(self, *args, environment=None):
        process = subprocess.Popen([sys.executable, str(self.source), *(args or ('run', 'run-tests.sh'))],
            cwd=self.repo, env={**BASE_ENV, **(environment or {})}, stdout=subprocess.PIPE,
            stderr=subprocess.PIPE, text=True, start_new_session=True)
        self.processes.append(process)
        return process

    def result(self, process):
        output, error = process.communicate(timeout=8)
        return process.returncode, output + error

    def state(self):
        return json.loads((self.root / 'lease/journal.json').read_text())

    def test_build_root_reentry_allows_manual_run_but_nested_run_is_refused(self):
        shutil.copy2(ROOT / 'scripts/lib/test-display.sh', self.repo / 'scripts/lib')
        # Real parsing/admission prelude; stop before signing, compiling, or any real open.
        prelude = (ROOT / 'scripts/build-app.sh').read_text().split('APP_NAME="Jarvis Dev"')[0]
        (self.repo / 'scripts/build-app.sh').write_text(prelude + '''
printf 'built:%s launch:%s\\n' "$CONFIG" "$LAUNCH"
''')
        result = self.result(self.start('run', 'build-app.sh', '--run'))
        self.assertEqual(result[0], 0, result)
        self.assertIn('built:release launch:run', result[1])
        self.assertEqual(self.state()['phase'], 'completed')
        self.prepare()
        self.script('''python3 "$JARVIS_TEST_SUPERVISOR" admit
bash scripts/build-app.sh debug
if bash scripts/build-app.sh --run; then exit 1; fi
''')
        result = self.result(self.start())
        self.assertEqual(result[0], 0, result)
        self.assertIn('built:debug launch:', result[1])
        self.assertIn('Nested build-app.sh --run is unsupported', result[1])
        self.assertNotIn('launch:run', result[1])
        self.assertEqual(self.state()['phase'], 'completed')

    def test_closed_refusal_reply_does_not_poison_but_lifecycle_reply_loss_does(self):
        self.prepare()
        lease = self.module.Lease()
        supervisor = self.module.Supervisor(lease)
        self.addCleanup(supervisor.socket.close)
        self.addCleanup(lambda: os.close(lease.fd))
        lease.write('intent')
        lease.write('command-running')
        supervisor.root = self.module.birth(os.getppid())
        connection = MagicMock()
        connection.__enter__.return_value = connection
        connection.sendall.side_effect = BrokenPipeError('fixture disconnected client')
        listener = MagicMock()
        listener.accept.return_value = (connection, None)
        with patch.object(supervisor, 'socket', listener), \
             patch.object(self.module, 'peer_pid', return_value=os.getpid()):
            connection.recv.return_value = json.dumps({'token': 'forged', 'operation': 'admit'}).encode() + b'\n'
            supervisor.handle()
            self.assertIsNone(supervisor.failure)
            self.assertEqual(supervisor.pending_children, {})
            connection.recv.return_value = json.dumps({'token': supervisor.token,
                'operation': 'prepare-child'}).encode() + b'\n'
            supervisor.handle()
        self.assertIn('Lifecycle reply lost', supervisor.failure)
        self.assertEqual(len(supervisor.pending_children), 1)
        with self.assertRaises(self.module.Refused): supervisor.wait_clients(False)
        self.assertNotEqual(self.state()['phase'], 'completed')

    def test_complete_and_nonzero_test_status(self):
        self.prepare()
        self.assertEqual(self.result(self.start())[0], 0)
        self.assertEqual(self.state()['phase'], 'completed')
        self.script('python3 "$JARVIS_TEST_SUPERVISOR" admit\nexit 23\n')
        self.assertEqual(self.result(self.start())[0], 23)
        self.assertEqual(self.state()['test_status'], 23)
        self.assertEqual(self.state()['lifecycle_status'], 'passed')

    def test_unfinished_missing_malformed_and_descriptor_mismatch(self):
        self.prepare()
        state = self.state()
        for replacement in ('{', json.dumps({**state, 'phase': 'intent'}),
                            json.dumps({**state, 'descriptor': {}})):
            (self.root / 'lease/journal.json').write_text(replacement)
            result = self.result(self.start())
            self.assertEqual(result[0], 70, result)
        (self.root / 'lease/journal.json').unlink()
        self.assertEqual(self.result(self.start())[0], 70)

    def test_intent_precedes_preflight_and_supervisor_death_blocks(self):
        self.prepare()
        (self.source.parent / 'fake-worker.py').write_text('import time; time.sleep(20)')
        owner = self.start()
        deadline = time.monotonic() + 3
        while self.state()['phase'] == 'completed' and time.monotonic() < deadline: time.sleep(.01)
        self.assertIn(self.state()['phase'], ('intent', 'preflight'))
        while not self.state().get('worker_owner') and time.monotonic() < deadline: time.sleep(.01)
        worker = self.state().get('worker_owner')
        os.killpg(owner.pid, signal.SIGKILL)
        if worker and self.module.same(worker): os.kill(worker['pid'], signal.SIGKILL)
        self.result(owner)
        self.assertEqual(self.result(self.start())[0], 70)

    def test_timeout_is_terminal_even_after_late_reply(self):
        self.prepare()
        (self.source.parent / 'fake-worker.py').write_text('import time; time.sleep(2); print("{}", flush=True)')
        self.assertEqual(self.result(self.start())[0], 70)
        self.assertIn(self.state()['phase'], ('intent', 'preflight'))
        self.assertEqual(self.result(self.start())[0], 70)

    def test_cross_checkout_contention_and_cancelled_waiter(self):
        self.prepare()
        self.script('python3 "$JARVIS_TEST_SUPERVISOR" admit\nsleep 0.8\n')
        owner = self.start()
        deadline = time.monotonic() + 3
        while self.state()['phase'] != 'command-running' and time.monotonic() < deadline: time.sleep(.01)
        second = self.root / 'B'
        shutil.copytree(self.repo, second)
        waiter = subprocess.Popen([sys.executable, str(second / 'scripts/test-display/supervisor.py'), 'run', 'run-tests.sh'],
            stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True, start_new_session=True, env=BASE_ENV)
        self.processes.append(waiter)
        time.sleep(.1)
        waiter.terminate()
        self.assertNotEqual(self.result(waiter)[0], 0)
        self.assertEqual(self.result(owner)[0], 0)
        self.assertEqual(self.state()['phase'], 'completed')

    def test_inherited_display_ci_flags_and_local_ci_entry_cannot_bypass(self):
        self.prepare()
        (self.source.parent / 'fake-worker.py').write_text('raise RuntimeError("fake preflight failed")')
        result = self.result(self.start(environment={'JARVIS_TEST_DISPLAY_ID': '9', 'GITHUB_ACTIONS': 'true'}))
        self.assertEqual(result[0], 70)
        self.assertIn(self.state()['phase'], ('intent', 'preflight'))
        self.assertEqual(self.result(self.start('hosted-ci', 'run-tests.sh'))[0], 70)

    def test_forged_stale_and_sibling_admission_do_not_poison_owner(self):
        self.prepare()
        self.script('''python3 "$JARVIS_TEST_SUPERVISOR" admit
if python3 "$JARVIS_TEST_SUPERVISOR" admit; then exit 99; fi
if bash -c 'python3 "$JARVIS_TEST_SUPERVISOR" admit'; then exit 98; fi
if JARVIS_TEST_RUN_TOKEN=forged python3 "$JARVIS_TEST_SUPERVISOR" admit; then exit 97; fi
''')
        self.assertEqual(self.result(self.start())[0], 0)
        self.assertEqual(self.state()['phase'], 'completed')

    def test_durable_intent_and_completion_write_failure(self):
        self.prepare()
        lease = self.module.Lease()
        self.addCleanup(os.close, lease.fd)
        with patch.object(self.module, 'flush', side_effect=OSError('injected fsync failure')):
            with self.assertRaises(OSError): lease.write('intent')
        self.assertEqual(self.state()['phase'], 'completed')
        self.assertTrue((self.root / 'lease/unfinished.json').exists())
        # Explicit fixture reset: no worker was started. Production offers no automatic reset.
        (self.root / 'lease/unfinished.json').unlink()
        lease.write('intent')
        with patch.object(self.module, 'durable', side_effect=OSError('injected completion failure')):
            with self.assertRaises(OSError): lease.write('completed')
        self.assertIn(self.state()['phase'], ('intent', 'preflight'))

    def test_directory_flush_failure_after_completion_replace_blocks_next_run(self):
        self.prepare()
        lease = self.module.Lease()
        lease.write('intent')
        real_fsync = os.fsync
        def failed_directory(fd):
            import stat
            if stat.S_ISDIR(os.fstat(fd).st_mode):
                raise OSError('injected post-replace directory fsync failure')
            return real_fsync(fd)
        try:
            with patch.object(self.module.os, 'fsync', side_effect=failed_directory):
                with self.assertRaises(OSError): lease.write('completed')
            self.assertEqual(self.state()['phase'], 'completed')
            self.assertTrue((self.root / 'lease/unfinished.json').exists())
        finally:
            os.close(lease.fd)
        self.assertEqual(self.result(self.start())[0], 70)

    def test_recorded_profile_mismatch_stops_before_command(self):
        self.prepare(persistent_uuid='fixture-uuid', profile='previous.icc')
        marker = self.root / 'command-started'
        self.script(f'touch "{marker}"\n')
        result = self.result(self.start())
        self.assertEqual(result[0], 70, result)
        self.assertIn('profile path differs', result[1])
        self.assertFalse(marker.exists())
        self.assertEqual(self.state()['profile'], 'previous.icc')
        self.assertNotEqual(self.state()['phase'], 'completed')
        self.assertEqual(self.result(self.start())[0], 70)

    def test_first_run_bootstraps_and_reuses_identity_without_approval(self):
        self.assertFalse((self.root / 'lease').exists())
        worker = self.source.parent / 'fake-worker.py'
        marker = self.root / 'worker-starts'
        worker.write_text(f"with open({str(marker)!r}, 'a') as stream: stream.write('start\\n')\n" + worker.read_text())
        result = self.result(self.start())
        self.assertEqual(result[0], 0, result)
        self.assertEqual(self.state()['persistent_uuid'], 'fixture-uuid')
        self.assertIsNone(self.state()['profile'])
        self.assertEqual(self.state()['expected_profile'], 'fixture.icc')
        self.assertEqual(self.state()['phase'], 'completed')
        result = self.result(self.start())
        self.assertEqual(result[0], 0, result)
        self.assertEqual(self.state()['persistent_uuid'], 'fixture-uuid')
        self.assertEqual(self.state()['expected_profile'], 'fixture.icc')
        self.assertEqual(marker.read_text(), 'start\nstart\n')
        self.assertFalse((self.root / 'lease/approval.json').exists())

    def test_expected_profile_mismatch_preserves_first_run_identity(self):
        self.assertEqual(self.result(self.start())[0], 0)
        worker = self.source.parent / 'fake-worker.py'
        worker.write_text(worker.read_text().replace('fixture.icc', 'changed.icc'))
        result = self.result(self.start())
        self.assertEqual(result[0], 70, result)
        self.assertIn('profile path differs', result[1])
        self.assertEqual(self.state()['expected_profile'], 'fixture.icc')
        self.assertNotEqual(self.state()['phase'], 'completed')
        self.assertEqual(self.result(self.start())[0], 70)

    def missing_display_worker(self):
        (self.source.parent / 'fake-worker.py').write_text(f'''import json, sys
from pathlib import Path
root = Path({str(self.root)!r})
state = json.loads((root / 'lease/journal.json').read_text())
assert state['display_boot'] == state['boot'], 'creation decision was not durable before worker startup'
if '--allow-create' not in sys.argv:
    print(json.dumps({{'error': 'fixture display absent; creation refused', 'retained': False}}), flush=True)
    sys.exit(70)
with (root / 'creations').open('a') as stream: stream.write('create\\n')
print(json.dumps({{'display': 77, 'uuid': 'fixture-uuid', 'expected_profile': 'fixture.icc', 'retained': False}}), flush=True)
if sys.stdin.readline() == 'finish\\n': print('{{"finished": true}}', flush=True)
''')

    def test_false_absence_cannot_repeat_creation_across_worktrees(self):
        self.missing_display_worker()
        self.assertEqual(self.result(self.start())[0], 0)
        second = self.root / 'B'
        shutil.copytree(self.repo, second)
        runner = subprocess.Popen([sys.executable, str(second / 'scripts/test-display/supervisor.py'), 'run', 'run-tests.sh'],
            env=BASE_ENV, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True, start_new_session=True)
        self.processes.append(runner)
        result = self.result(runner)
        self.assertEqual(result[0], 70, result)
        self.assertIn('creation refused', result[1])
        self.assertEqual((self.root / 'creations').read_text(), 'create\n')
        self.assertEqual(self.result(self.start())[0], 70)
        self.assertEqual((self.root / 'creations').read_text(), 'create\n')

    def test_reused_display_disappearance_does_not_allow_creation(self):
        self.assertEqual(self.result(self.start())[0], 0)
        self.missing_display_worker()
        result = self.result(self.start())
        self.assertEqual(result[0], 70, result)
        self.assertIn('creation refused', result[1])
        self.assertFalse((self.root / 'creations').exists())

    def test_recorded_identity_without_display_boot_cannot_recreate_in_same_boot(self):
        self.prepare(boot=self.module.boot_id(), persistent_uuid='fixture-uuid')
        self.missing_display_worker()
        result = self.result(self.start())
        self.assertEqual(result[0], 70, result)
        self.assertIn('creation refused', result[1])
        self.assertFalse((self.root / 'creations').exists())

    def test_new_boot_permits_one_creation_even_after_artifact_build(self):
        self.source.write_text(self.source.read_text().replace('current_boot = boot_id()', "current_boot = 'fixture-boot-A'"))
        self.missing_display_worker()
        self.assertEqual(self.result(self.start())[0], 0)
        self.source.write_text(self.source.read_text().replace('fixture-boot-A', 'fixture-boot-B'))
        self.script('python3 "$JARVIS_TEST_SUPERVISOR" build-guard\n', name='build-app.sh')
        self.assertEqual(self.result(self.start('run', 'build-app.sh'))[0], 0)
        self.assertEqual(self.state()['display_boot'], 'fixture-boot-A')
        self.assertEqual(self.result(self.start())[0], 0)
        self.assertEqual(self.state()['display_boot'], 'fixture-boot-B')
        self.assertEqual(self.result(self.start())[0], 70)
        self.assertEqual((self.root / 'creations').read_text(), 'create\ncreate\n')

    def test_invalid_display_boot_record_cannot_authorize_creation(self):
        self.prepare()
        state = self.state()
        for invalid in ('', False, 123, []):
            with self.subTest(invalid=invalid):
                self.module.durable(self.root / 'lease/journal.json', {**state, 'display_boot': invalid})
                result = self.result(self.start())
                self.assertEqual(result[0], 70, result)
                self.assertIn('Invalid display boot record', result[1])
                self.assertNotIn('worker_owner', self.state())

    def stop_fake_worker(self, identity):
        if self.module.same(identity):
            os.killpg(identity['pid'], signal.SIGKILL)

    def test_shared_creator_survives_failed_test_and_is_reused(self):
        worker = self.source.parent / 'fake-worker.py'
        worker.write_text('''import json, sys, time
from pathlib import Path
marker = Path(__file__).with_name('shared-display')
retained = not marker.exists()
marker.touch()
print(json.dumps({'display': 77, 'uuid': 'fixture-uuid', 'expected_profile': 'fixture.icc', 'retained': retained}), flush=True)
if sys.stdin.readline() == 'finish\\n': print('{"finished": true}', flush=True)
if retained:
    while True: time.sleep(1)
''')
        self.script('python3 "$JARVIS_TEST_SUPERVISOR" admit\nexit 23\n')
        result = self.result(self.start())
        self.assertEqual(result[0], 23, result)
        creator = self.state()['display_owner']
        self.addCleanup(self.stop_fake_worker, creator)
        self.assertTrue(self.module.same(creator))
        self.assertEqual(self.state()['phase'], 'completed')
        self.script('python3 "$JARVIS_TEST_SUPERVISOR" admit\n')
        result = self.result(self.start())
        self.assertEqual(result[0], 0, result)
        self.assertEqual(self.state()['display_owner'], creator)
        self.assertTrue(self.module.same(creator))
        self.assertFalse(self.module.same(self.state()['worker_owner']))

    def test_failed_display_setup_preserves_creator_and_blocks_commands(self):
        (self.source.parent / 'fake-worker.py').write_text('''import json, time
print(json.dumps({'error': 'fixture display configuration failed', 'retained': True}), flush=True)
while True: time.sleep(1)
''')
        result = self.result(self.start())
        creator = self.state()['display_owner']
        self.addCleanup(self.stop_fake_worker, creator)
        self.assertEqual(result[0], 70, result)
        self.assertTrue(self.module.same(creator))
        self.assertNotEqual(self.state()['phase'], 'completed')
        self.assertEqual(self.result(self.start())[0], 70)

    def test_unknown_display_setup_timeout_does_not_kill_creator(self):
        (self.source.parent / 'fake-worker.py').write_text('import time\nwhile True: time.sleep(1)\n')
        result = self.result(self.start())
        creator = self.state()['worker_owner']
        self.addCleanup(self.stop_fake_worker, creator)
        self.assertEqual(result[0], 70, result)
        self.assertIn('Display worker deadline', result[1])
        self.assertTrue(self.module.same(creator))
        self.assertEqual(self.result(self.start())[0], 70)

    def test_exact_process_identity_and_inspection_error(self):
        identity = self.module.birth(os.getpid())
        self.assertEqual(identity['parent'], os.getppid())
        with patch.object(self.module, 'process', side_effect=self.module.Refused('permission denied')):
            with self.assertRaises(self.module.Refused): self.module.same(identity)
        if sys.platform == 'darwin':
            from unittest.mock import Mock
            import errno
            fake = Mock()
            fake.proc_pidinfo.return_value = 0
            with patch.object(self.module.ctypes, 'CDLL', return_value=fake), \
                 patch.object(self.module.ctypes, 'get_errno', return_value=errno.EACCES):
                with self.assertRaises(self.module.Refused): self.module.process(os.getpid())
        changed = {**identity, 'start': 'recycled'}
        self.assertFalse(self.module.same(changed))

    def test_child_result_does_not_certify_exit_and_uncertainty_is_sticky(self):
        self.prepare()
        (self.repo / 'scripts/slow-app.py').write_text("""import os, pathlib, subprocess, sys, time
subprocess.run([sys.executable, os.environ['JARVIS_TEST_SUPERVISOR'], 'register-app'], check=True)
pathlib.Path('result-written').touch()
time.sleep(10)
""")
        self.script('''python3 "$JARVIS_TEST_SUPERVISOR" admit
python3 - "$JARVIS_TEST_SUPERVISOR" <<'CHILD'
import importlib.util, os, pathlib, subprocess, sys, threading, time
spec=importlib.util.spec_from_file_location('client',sys.argv[1]);m=importlib.util.module_from_spec(spec);spec.loader.exec_module(m)
launch=m.client('prepare-app', bundle=os.path.abspath('Jarvis Dev.app'))['launch']
app=subprocess.Popen([sys.executable,'scripts/slow-app.py'],env={**os.environ,'JARVIS_TEST_APP_LAUNCH':launch},start_new_session=True)
reaper=threading.Thread(target=app.wait); reaper.start()
try:
    deadline=time.monotonic()+3
    while not pathlib.Path('result-written').exists():
        if time.monotonic()>deadline: raise RuntimeError('no result')
        time.sleep(.01)
    try: m.client('wait-app')
    except m.Refused: pass
    else: raise AssertionError('result file became exit proof')
    reaper.join(timeout=2)
    assert app.poll() is not None
finally:
    if app.poll() is None: app.kill()
    app.wait(); reaper.join(timeout=1)
CHILD
''')
        result=self.result(self.start())
        self.assertEqual(result[0],70,result)
        self.assertEqual(self.state()['test_status'],0)
        self.assertNotEqual(self.state()['phase'],'completed')

    def test_command_descendant_can_register_helper_without_command_admission(self):
        self.prepare()
        self.script('''python3 "$JARVIS_TEST_SUPERVISOR" admit
python3 - "$JARVIS_TEST_SUPERVISOR" <<'CHILD'
import subprocess, sys
receipt = subprocess.check_output([sys.executable, sys.argv[1], 'prepare-child'], text=True)
launch = __import__('json').loads(receipt)['launch']
worker = subprocess.Popen([sys.executable, '-c', 'import time; time.sleep(.3)'])
subprocess.run([sys.executable, sys.argv[1], 'register-child', str(worker.pid), launch], check=True)
worker.wait()
CHILD
''')
        self.assertEqual(self.result(self.start())[0], 0)

    def test_prior_persistent_uuid_is_not_overwritten(self):
        self.prepare(persistent_uuid='previous-uuid', profile='previous.icc')
        self.assertEqual(self.result(self.start())[0], 70)
        self.assertEqual(self.state()['persistent_uuid'], 'previous-uuid')
        self.assertEqual(self.state()['profile'], 'previous.icc')

    def test_detached_registered_app_and_helper_exit_preserve_unrelated_app(self):
        self.prepare()
        fake = self.repo / 'scripts/fake-app.py'
        fake.write_text("""import os, signal, subprocess, sys, time
from pathlib import Path
supervisor = os.environ['JARVIS_TEST_SUPERVISOR']
subprocess.run([sys.executable, supervisor, 'register-app'], check=True)
receipt = subprocess.check_output([sys.executable, supervisor, 'prepare-child'], text=True)
launch = __import__('json').loads(receipt)['launch']
helper = subprocess.Popen([sys.executable, '-c', 'import time; time.sleep(10)'])
subprocess.run([sys.executable, supervisor, 'register-child', str(helper.pid), launch], check=True)
def stop(*args):
    helper.terminate()
    helper.wait()
    sys.exit(0)
signal.signal(signal.SIGTERM, stop)
Path('registered').touch()
while True: time.sleep(.02)
""")
        self.script('''python3 "$JARVIS_TEST_SUPERVISOR" admit
python3 - "$JARVIS_TEST_SUPERVISOR" <<'CHILD'
import importlib.util, os, pathlib, subprocess, sys, threading, time
spec = importlib.util.spec_from_file_location('client', sys.argv[1])
m = importlib.util.module_from_spec(spec); spec.loader.exec_module(m)
prepared = m.client('prepare-app', bundle=str(pathlib.Path('Jarvis Dev.app').resolve()))
unrelated = subprocess.Popen([sys.executable, '-c', 'import time; time.sleep(10)'], start_new_session=True)
app = subprocess.Popen([sys.executable, 'scripts/fake-app.py'],
    env={**os.environ, 'JARVIS_TEST_APP_LAUNCH': prepared['launch']}, start_new_session=True)
reaper = threading.Thread(target=app.wait); reaper.start()
try:
    deadline = time.monotonic()+3
    while not pathlib.Path('registered').exists():
        if time.monotonic()>deadline: raise RuntimeError('app did not register')
        time.sleep(.01)
    m.client('stop-app')
    reaper.join(timeout=1)
    assert app.poll() is not None
    assert unrelated.poll() is None, 'unrelated app was signalled'
finally:
    if app.poll() is None: app.kill()
    app.wait(); reaper.join(timeout=1)
    unrelated.terminate(); unrelated.wait()
CHILD
''')
        result = self.result(self.start())
        self.assertEqual(result[0], 0, result)
        self.assertEqual(self.state()['phase'], 'completed')

    def test_app_crash_between_helper_spawn_and_registration_blocks_next_phase(self):
        self.prepare()
        (self.repo / 'scripts/crashing-app.py').write_text("""import json, os, signal, subprocess, sys
from pathlib import Path
supervisor = os.environ['JARVIS_TEST_SUPERVISOR']
subprocess.run([sys.executable, supervisor, 'register-app'], check=True)
subprocess.check_output([sys.executable, supervisor, 'prepare-child'])
helper = subprocess.Popen([sys.executable, '-c', 'import time; time.sleep(10)'], start_new_session=True)
Path('orphan.pid').write_text(str(helper.pid))
os.kill(os.getpid(), signal.SIGKILL)
""")
        self.script('''python3 "$JARVIS_TEST_SUPERVISOR" admit
python3 - "$JARVIS_TEST_SUPERVISOR" <<'CHILD'
import importlib.util, os, pathlib, signal, subprocess, sys
spec = importlib.util.spec_from_file_location('client', sys.argv[1]); m=importlib.util.module_from_spec(spec); spec.loader.exec_module(m)
bundle=str(pathlib.Path('Jarvis Dev.app').resolve())
prepared=m.client('prepare-app', bundle=bundle)
app=subprocess.Popen([sys.executable, 'scripts/crashing-app.py'], env={**os.environ, 'JARVIS_TEST_APP_LAUNCH':prepared['launch']}, start_new_session=True)
assert app.wait(timeout=3) == -signal.SIGKILL
try:
    try: m.client('prepare-app', bundle=bundle)
    except m.Refused: pass
    else: raise AssertionError('pending helper admitted another app')
    try: m.client('wait-app')
    except m.Refused: pass
    else: raise AssertionError('unknown helper launch became clean')
finally:
    os.kill(int(pathlib.Path('orphan.pid').read_text()), signal.SIGTERM)
CHILD
''')
        result = self.result(self.start())
        self.assertEqual(result[0], 70, result)
        self.assertEqual(self.state()['test_status'], 0)
        self.assertTrue(self.state()['pending_children'])
        self.assertNotEqual(self.state()['phase'], 'completed')
        self.assertEqual(self.result(self.start())[0], 70)

    def test_registration_error_remains_terminal_after_child_exit(self):
        self.prepare()
        self.script('''python3 "$JARVIS_TEST_SUPERVISOR" admit
python3 - "$JARVIS_TEST_SUPERVISOR" <<'CHILD'
import importlib.util, os, subprocess, sys
spec=importlib.util.spec_from_file_location('client',sys.argv[1]);m=importlib.util.module_from_spec(spec);spec.loader.exec_module(m)
launch=m.client('prepare-child')['launch']
worker=subprocess.Popen([sys.executable,'-c','import time; time.sleep(10)'])
try:
    try: m.client('register-child', pid=os.getppid(), launch=launch)
    except m.Refused: pass
    else: raise AssertionError('wrong parent accepted')
finally: worker.terminate(); worker.wait()
try: m.client('prepare-app', bundle=os.path.abspath('Jarvis Dev.app'))
except m.Refused: pass
else: raise AssertionError('registration failure was cleared')
CHILD
''')
        result=self.result(self.start())
        self.assertEqual(result[0],70,result)
        self.assertEqual(self.state()['test_status'],0)
        self.assertNotEqual(self.state()['phase'],'completed')

    def check_outer_cancellation(self, ignore):
        self.prepare()
        for path in self.repo.glob('fixture-*'):
            path.unlink()
        shutil.copy2(ROOT / 'scripts/lib/test-display.sh', self.repo / 'scripts/lib')
        handler = (ROOT / 'scripts/lib/live-test-cancellation.sh').read_text()
        (self.repo / 'scripts/lib/live-test-cancellation.sh').write_text(
            handler.replace('sleep 10', 'sleep 3'))
        text = self.source.read_text().replace('CANCEL_GRACE_SECONDS = 10', 'CANCEL_GRACE_SECONDS = 4')
        text = text.replace("                    elif operation == 'wait-app':\n",
                            "                    elif operation == 'wait-app':\n"
                            "                        (HERE.parent.parent / 'fixture-wait-entered').touch()\n")
        self.source.write_text(text)
        (self.repo / 'scripts/drain-app.py').write_text("""import os, runpy, signal, subprocess, sys, time
from pathlib import Path
ignore = sys.argv[1] == 'ignore'
def terminated(number, frame):
    Path('fixture-term').touch()
    if not ignore: raise SystemExit(128 + number)
signal.signal(signal.SIGTERM, terminated)
subprocess.run([sys.executable, os.environ['JARVIS_TEST_SUPERVISOR'], 'register-app'], check=True)
Path('fixture-app-pid').write_text(str(os.getpid()))
deadline = time.monotonic() + 10
while not Path('run/A/abort').exists():
    if time.monotonic() >= deadline: raise RuntimeError('fixture abort was not forwarded')
    time.sleep(.01)
launch_owned = runpy.run_path('scripts/lib/test-command-ownership.py')['launch_owned']
worker = launch_owned([sys.executable, '-c', 'import time; time.sleep(.1)'], start_new_session=True)
assert worker.wait(timeout=3) == 0
try: launch_owned(['/does-not-exist/jarvis-fixture'])
except FileNotFoundError: pass
else: raise AssertionError('missing fixture executable launched')
Path('fixture-receipts-complete').touch()
while ignore or not Path('fixture-allow-seal').exists():
    if time.monotonic() >= deadline: raise RuntimeError('fixture seal was not released')
    time.sleep(.01)
Path('fixture-sealed').touch()
""")
        (self.repo / 'scripts/drain-controller.py').write_text("""import importlib.util, os, signal, subprocess, sys
from pathlib import Path
signal.signal(signal.SIGTERM, lambda *_: None)
spec=importlib.util.spec_from_file_location('owner',os.environ['JARVIS_TEST_SUPERVISOR'])
m=importlib.util.module_from_spec(spec); spec.loader.exec_module(m)
prepared=m.client('prepare-app', bundle=str(Path('Jarvis Dev.app').resolve()))
app=subprocess.Popen([sys.executable, 'scripts/drain-app.py', sys.argv[1]],
    env={**os.environ, 'JARVIS_TEST_APP_LAUNCH':prepared['launch']}, start_new_session=True)
try: m.client('wait-app')
finally: app.wait(timeout=8)
""")
        self.script('''source scripts/lib/test-display.sh
isolate_test_display
RUN_DIR="$PWD/run"
mkdir -p "$RUN_DIR/A"
rm -f "$RUN_DIR/A/abort"
echo '{}' > "$RUN_DIR/A/scenario.json"
source scripts/lib/live-test-cancellation.sh
python3 scripts/drain-controller.py "$1" &
wait $!
''')
        owner = self.start('run', 'run-tests.sh', 'ignore' if ignore else 'drain')
        try:
            deadline = time.monotonic() + 4
            while not (self.repo / 'fixture-wait-entered').exists():
                self.assertIsNone(owner.poll(), 'owner exited before app wait')
                self.assertLess(time.monotonic(), deadline, 'app wait did not begin')
                time.sleep(.01)
            owner.send_signal(signal.SIGTERM)
            while not (self.repo / 'fixture-receipts-complete').exists():
                self.assertIsNone(owner.poll(), 'owner exited before drain receipts')
                self.assertFalse((self.repo / 'fixture-term').exists(), 'app was signalled before drain')
                self.assertLess(time.monotonic(), deadline, 'drain receipts were starved')
                time.sleep(.01)
            self.assertTrue(self.module.same(self.state()['worker_owner']), 'worker died during drain')
            self.assertFalse((self.repo / 'fixture-term').exists(), 'app was signalled before seal')
            (self.repo / 'fixture-allow-seal').touch()
            output, error = owner.communicate(timeout=9)
            self.assertEqual(owner.returncode, 128 + signal.SIGTERM, output + error)
            self.assertEqual((self.repo / 'fixture-sealed').exists(), not ignore, output + error)
            self.assertEqual((self.repo / 'fixture-term').exists(), ignore, output + error)
            pid = int((self.repo / 'fixture-app-pid').read_text())
            with self.assertRaises(ProcessLookupError): os.kill(pid, 0)
            self.assertNotEqual(self.state()['phase'], 'completed')
            self.assertFalse(self.state()['pending_children'])
            self.assertEqual(self.result(self.start())[0], 70)
        finally:
            if (self.repo / 'fixture-app-pid').exists():
                pid = int((self.repo / 'fixture-app-pid').read_text())
                try: os.kill(pid, signal.SIGKILL)
                except ProcessLookupError: pass

    def test_outer_cancellation_serves_drain_receipts_before_teardown(self):
        self.check_outer_cancellation(False)

    def test_outer_cancellation_forces_term_ignoring_app_after_grace(self):
        self.check_outer_cancellation(True)

    def compile_test_host(self):
        binary = self.repo / 'fixture-test-host-binary'
        subprocess.run(['cc', '-Wall', '-Wextra', '-Werror',
                        '-I', str(ROOT / 'Tests/Support/TestHost/include'),
                        str(ROOT / 'Tests/Support/TestHost/TestHost.c'),
                        str(ROOT / 'scripts/test-command-ownership/TestHostFixture.c'),
                        '-o', str(binary)], check=True, env=BASE_ENV, timeout=30)
        return binary

    def test_native_test_host_refuses_missing_or_refused_ownership_before_main(self):
        binary = self.compile_test_host()
        marker = self.repo / 'fixture-main-entered'
        for environment in (BASE_ENV, {**BASE_ENV, 'JARVIS_TEST_RUN_SOCKET': '/nonexistent.sock',
                                       'JARVIS_TEST_RUN_TOKEN': 'fixture',
                                       'JARVIS_TEST_PYTHON': sys.executable,
                                       'JARVIS_TEST_SUPERVISOR': str(self.source)}):
            result = subprocess.run([str(binary), str(marker)], env=environment,
                                    capture_output=True, text=True, timeout=5)
            self.assertEqual(result.returncode, 70, result.stderr)
            self.assertFalse(marker.exists(), 'unowned host entered the test body')

    def test_native_test_host_cannot_start_before_command_admission(self):
        binary = self.compile_test_host()
        marker = self.repo / 'fixture-main-entered'
        self.prepare()
        self.script(shlex.join([str(binary), str(marker)]) + '\n')
        result = self.result(self.start())
        self.assertEqual(result[0], 70, result)
        self.assertIn('Test host cannot start outside an active admitted command', result[1])
        self.assertFalse(marker.exists())
        self.assertNotEqual(self.state()['phase'], 'completed')

    @contextmanager
    def detached_test_host(self):
        self.prepare()
        self.compile_test_host()
        self.source.write_text(self.source.read_text().replace('CANCEL_GRACE_SECONDS = 10', 'CANCEL_GRACE_SECONDS = 0.1'))
        shutil.copy2(ROOT / 'scripts/lib/swift-test-flags.sh', self.repo / 'scripts/lib')
        tools = self.repo / 'fixture-bin'
        tools.mkdir()
        (tools / 'xcode-select').write_text('#!/bin/sh\necho /fixture/Xcode\n')
        (tools / 'xcode-select').chmod(0o700)
        (tools / 'swift').write_text('#!' + sys.executable + '\n' + '''import pathlib, subprocess, sys
host = subprocess.Popen([str(pathlib.Path('fixture-test-host-binary').resolve()), 'fixture-test-host'],
                        start_new_session=True, stdin=subprocess.DEVNULL,
                        stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
host.wait()
''')
        (tools / 'swift').chmod(0o700)
        self.script('''python3 "$JARVIS_TEST_SUPERVISOR" admit
export PATH="$PWD/fixture-bin:$PATH"
source scripts/lib/swift-test-flags.sh
run_swift_tests "$PWD/test.log"
''')
        owner = self.start()
        try:
            yield owner, self.repo / 'fixture-test-host'
        finally:
            try:
                if owner.poll() is None:
                    owner.send_signal(signal.SIGTERM)
                owner.communicate(timeout=8)
            finally:
                hosts = [x for x in self.state()['owned_processes'] if x.get('role') == 'test-host']
                for host in hosts:
                    self.module.signal_owned(host, signal.SIGKILL)
                deadline = time.monotonic() + 2
                while any(self.module.same(host) for host in hosts) and time.monotonic() < deadline:
                    time.sleep(.01)
                self.assertFalse(any(self.module.same(host) for host in hosts),
                                 'fixture cleanup left an exact registered test host alive')

    def wait_for_test_host(self, owner, marker, timeout=3):
        deadline = time.monotonic() + timeout
        while not marker.exists():
            if owner.poll() is not None:
                self.fail(f'command exited before the test host started: {self.result(owner)}')
            self.assertLess(time.monotonic(), deadline)
            time.sleep(.01)
        return self.module.birth(int(marker.read_text()))

    def test_swift_test_cancellation_reaps_detached_test_host(self):
        with self.detached_test_host() as (owner, marker):
            host = self.wait_for_test_host(owner, marker)
            unrelated = subprocess.Popen(['/bin/sleep', '30'])
            try:
                owner.send_signal(signal.SIGTERM)
                result = self.result(owner)
                self.assertEqual(result[0], 128 + signal.SIGTERM, result)
                deadline = time.monotonic() + 2
                while self.module.same(host) and time.monotonic() < deadline:
                    time.sleep(.01)
                self.assertFalse(self.module.same(host), 'detached SwiftPM test host survived command cancellation')
                self.assertNotEqual(self.state()['phase'], 'completed')
                registered = self.state()['owned_processes']
                self.assertEqual([(x['pid'], x['start'], x.get('role')) for x in registered],
                                 [(host['pid'], host['start'], 'test-host')])
                self.assertIsNone(unrelated.poll(), 'cancellation signalled an unrelated process')
            finally:
                unrelated.terminate()
                unrelated.wait(timeout=3)

    def test_detached_test_host_cleanup_survives_malformed_marker(self):
        with self.assertRaises(ValueError):
            with self.detached_test_host() as (owner, marker):
                host = self.wait_for_test_host(owner, marker)
                marker.write_text('not-a-pid')
                self.wait_for_test_host(owner, marker)
        self.assertFalse(self.module.same(host))
        self.assertIsNotNone(owner.poll())

    def test_detached_test_host_cleanup_survives_missing_marker(self):
        with self.assertRaises(AssertionError):
            with self.detached_test_host() as (owner, marker):
                host = self.wait_for_test_host(owner, marker)
                marker.unlink()
                self.wait_for_test_host(owner, marker, timeout=.1)
        self.assertFalse(self.module.same(host))
        self.assertIsNotNone(owner.poll())

    def test_signal_during_teardown_never_completes(self):
        self.prepare()
        text = self.source.read_text().replace(
            '    def request_cancel(self, number, frame):\n',
            "    def request_cancel(self, number, frame):\n"
            "        (HERE.parent.parent / 'fixture-signal-observed').touch()\n")
        text = text.replace('    def cancelled(number, frame):\n',
                            "    def cancelled(number, frame):\n"
                            "        (HERE.parent.parent / 'fixture-signal-observed').touch()\n")
        self.source.write_text(text)
        (self.source.parent / 'fake-worker.py').write_text("""import json, sys, time
from pathlib import Path
print(json.dumps({'display': 77, 'uuid': 'fixture-uuid', 'expected_profile': 'fixture.icc', 'retained': False}), flush=True)
assert sys.stdin.readline() == 'finish\\n'
Path('fixture-teardown-entered').touch()
deadline = time.monotonic() + 5
while not Path('fixture-release-teardown').exists():
    if time.monotonic() >= deadline: raise RuntimeError('fixture teardown was not released')
    time.sleep(.01)
print('{"finished": true}', flush=True)
""")
        owner = self.start()
        deadline = time.monotonic() + 4
        while not (self.repo / 'fixture-teardown-entered').exists():
            self.assertIsNone(owner.poll(), 'owner exited before teardown')
            self.assertLess(time.monotonic(), deadline, 'teardown did not begin')
            time.sleep(.01)
        owner.send_signal(signal.SIGTERM)
        while not (self.repo / 'fixture-signal-observed').exists():
            self.assertLess(time.monotonic(), deadline, 'signal was not observed')
            time.sleep(.01)
        (self.repo / 'fixture-release-teardown').touch()
        result = self.result(owner)
        self.assertEqual(result[0], 128 + signal.SIGTERM, result)
        self.assertEqual(self.state()['test_status'], 0)
        self.assertNotEqual(self.state()['phase'], 'completed')
        self.assertFalse(self.module.same(self.state()['worker_owner']))
        self.assertEqual(self.result(self.start())[0], 70)

    def test_observed_command_group_absence_prevents_recycled_group_signals(self):
        self.prepare()
        lease = self.module.Lease()
        supervisor = self.module.Supervisor(lease)
        self.addCleanup(supervisor.socket.close)
        self.addCleanup(lambda: os.close(lease.fd))
        supervisor.root = {'pid': 12345}
        with patch.object(self.module.os, 'killpg', side_effect=[ProcessLookupError(), None]) as killpg:
            self.assertFalse(supervisor.command_group_exists())
            supervisor.signal_command_group(signal.SIGTERM)
            supervisor.signal_command_group(signal.SIGKILL)
            killpg.assert_called_once_with(12345, 0)

    def test_disappearing_client_does_not_poison_wait_or_skip_other_cleanup(self):
        self.prepare()
        lease = self.module.Lease()
        supervisor = self.module.Supervisor(lease)
        self.addCleanup(supervisor.socket.close)
        self.addCleanup(lambda: os.close(lease.fd))
        clients = [{'pid': pid, 'start': [1, pid], 'scope': 'app'} for pid in (111, 222)]
        alive = {111: True, 222: True}

        def disappeared(pid, number):
            alive[pid] = False
            if pid == 111:
                raise ProcessLookupError()

        supervisor.clients = clients[:1]
        supervisor.app_waiters = [MagicMock()]
        supervisor.app_stop = True
        supervisor.app_wait_deadline = time.monotonic() + 5
        with patch.object(self.module, 'same', side_effect=lambda x: alive[x['pid']]), \
             patch.object(self.module.os, 'kill', side_effect=disappeared) as kill:
            supervisor.poll_app_wait()
            supervisor.poll_app_wait()
            self.assertIsNone(supervisor.failure)
            self.assertFalse(supervisor.app_waiters)
            alive[111] = True
            supervisor.clients = clients
            supervisor.interruption = self.module.Interrupted(signal.SIGTERM)
            with patch.object(self.module, 'CANCEL_GRACE_SECONDS', 0), \
                 patch.object(supervisor, 'command_group_exists', return_value=False), \
                 patch.object(supervisor, 'service'):
                supervisor.cancel_command(MagicMock())
            self.assertFalse(any(alive.values()), 'one vanished child skipped another client')
            self.assertIsNone(supervisor.failure)
            self.assertIn(unittest.mock.call(222, signal.SIGTERM), kill.call_args_list)
        with patch.object(self.module, 'same', return_value=True), \
             patch.object(self.module.os, 'kill', side_effect=PermissionError('fixture denied')):
            with self.assertRaises(PermissionError):
                self.module.signal_owned(clients[0], signal.SIGTERM)

    def test_forced_cancel_rejects_prepare_but_kills_late_registered_child(self):
        self.prepare()
        lease = self.module.Lease()
        supervisor = self.module.Supervisor(lease)
        self.addCleanup(supervisor.socket.close)
        self.addCleanup(lambda: os.close(lease.fd))
        lease.write('intent')
        lease.write('command-running')
        supervisor.root = self.module.birth(os.getpid())
        supervisor.interruption = self.module.Interrupted(signal.SIGTERM)
        connection = MagicMock()
        connection.__enter__.return_value = connection
        listener = MagicMock()
        listener.accept.return_value = (connection, None)
        birth = self.module.birth
        reporter_pid = 2147483000

        def identity(pid):
            return {'pid': pid, 'parent': os.getpid(), 'start': [1, 1]} if pid == reporter_pid else birth(pid)

        def request(operation, **values):
            connection.recv.return_value = json.dumps({'token': supervisor.token,
                'operation': operation, **values}).encode() + b'\n'
            supervisor.handle()
            return json.loads(connection.sendall.call_args.args[0])

        with patch.object(supervisor, 'socket', listener), \
             patch.object(self.module, 'peer_pid', return_value=reporter_pid), \
             patch.object(self.module, 'birth', side_effect=identity):
            launched = request('prepare-child')['launch']
            absent = request('prepare-child')['launch']
            supervisor.cancel_forced = True
            self.assertIn('Forced cancellation', request('prepare-child')['error'])
            self.assertEqual(len(supervisor.pending_children), 2)
            self.assertIsNone(supervisor.failure)
            child = subprocess.Popen([sys.executable, '-I', '-c',
                'import signal,time; signal.signal(signal.SIGTERM,signal.SIG_IGN); '
                'print("ready",flush=True); time.sleep(10)'], env=BASE_ENV,
                stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True, start_new_session=True)
            self.processes.append(child)
            import select
            self.assertTrue(select.select([child.stdout], [], [], 3)[0], 'child did not become ready')
            self.assertEqual(child.stdout.readline().strip(), 'ready')
            supervisor.cancel_killed = True
            self.assertEqual(request('register-child', pid=child.pid, launch=launched), {})
            self.assertEqual(child.wait(timeout=3), -signal.SIGKILL)
            self.assertEqual(request('no-child', launch=absent), {})
        self.assertFalse(supervisor.pending_children)
        self.assertIsNone(supervisor.failure)
        self.assertNotEqual(self.state()['phase'], 'completed')

    def test_admitted_command_sigkill_remains_unfinished(self):
        self.prepare()
        self.script('python3 "$JARVIS_TEST_SUPERVISOR" admit\nkill -KILL $$\n')
        self.assertEqual(self.result(self.start())[0],70)
        self.assertEqual(self.state()['test_status'],-signal.SIGKILL)
        self.assertNotEqual(self.state()['phase'],'completed')
        self.assertEqual(self.result(self.start())[0],70)

    def test_registered_controller_can_wait_for_detached_app_without_waiting_for_itself(self):
        self.prepare()
        (self.repo / 'scripts/phase-app.py').write_text("""import os, subprocess, sys, time
subprocess.run([sys.executable, os.environ['JARVIS_TEST_SUPERVISOR'], 'register-app'],check=True)
time.sleep(.1)
""")
        (self.repo / 'scripts/controller.py').write_text("""import importlib.util, os, pathlib, subprocess, sys, threading
spec=importlib.util.spec_from_file_location('client',sys.argv[1]);m=importlib.util.module_from_spec(spec);spec.loader.exec_module(m)
launch=m.client('prepare-app',bundle=os.path.abspath('Jarvis Dev.app'))['launch']
app=subprocess.Popen([sys.executable,'scripts/phase-app.py'],env={**os.environ,'JARVIS_TEST_APP_LAUNCH':launch},start_new_session=True)
reaper=threading.Thread(target=app.wait);reaper.start()
reaper.join(timeout=3)
assert app.poll() == 0
m.client('wait-app')
""")
        self.script('''python3 "$JARVIS_TEST_SUPERVISOR" admit
python3 - "$JARVIS_TEST_SUPERVISOR" <<'CHILD'
import json, subprocess, sys
launch=json.loads(subprocess.check_output([sys.executable,sys.argv[1],'prepare-child'],text=True))['launch']
controller=subprocess.Popen([sys.executable,'scripts/controller.py',sys.argv[1]])
subprocess.run([sys.executable,sys.argv[1],'register-child',str(controller.pid),launch],check=True)
assert controller.wait(timeout=4) == 0
CHILD
''')
        result=self.result(self.start())
        self.assertEqual(result[0],0,result)
        self.assertEqual(self.state()['phase'],'completed')
        self.assertTrue(any(x['scope']=='command' for x in self.state()['owned_processes']))

    def test_second_worktree_runs_after_A_completes(self):
        self.prepare()
        self.script('python3 "$JARVIS_TEST_SUPERVISOR" admit\nexit 23\n')
        self.assertEqual(self.result(self.start())[0], 23)
        self.assertEqual(self.state()['phase'], 'completed')
        self.assertEqual(self.state()['lifecycle_status'], 'passed')
        first_token = self.state()['token']
        self.script('python3 "$JARVIS_TEST_SUPERVISOR" admit\n')
        second = self.root / 'B'
        shutil.copytree(self.repo, second)
        runner = subprocess.Popen([sys.executable, str(second / 'scripts/test-display/supervisor.py'), 'run', 'run-tests.sh'],
            env=BASE_ENV, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True, start_new_session=True)
        self.processes.append(runner)
        self.assertEqual(self.result(runner)[0], 0)
        self.assertNotEqual(first_token, self.state()['token'])
        self.assertEqual(self.state()['worktree'], str(second))
        self.assertEqual(self.state()['phase'], 'completed')

    def test_artifact_command_preserves_identity_for_subsequent_tests(self):
        self.assertEqual(self.result(self.start())[0], 0)
        self.script('python3 "$JARVIS_TEST_SUPERVISOR" build-guard\n', name='build-app.sh')
        self.assertEqual(self.result(self.start('run', 'build-app.sh'))[0], 0)
        self.assertEqual(self.state()['persistent_uuid'], 'fixture-uuid')
        self.assertEqual(self.state()['expected_profile'], 'fixture.icc')
        self.assertEqual(self.result(self.start())[0], 0)
        self.assertEqual(self.state()['persistent_uuid'], 'fixture-uuid')
        self.assertEqual(self.state()['phase'], 'completed')

    def test_ownership_reporter_uses_isolated_absolute_interpreter(self):
        pollution = self.root / 'pollution'
        pollution.mkdir()
        (pollution / 'sitecustomize.py').write_text('raise RuntimeError("hostile site")')
        (pollution / 'json.py').write_text('raise RuntimeError("hostile json")')
        report = subprocess.run([sys.executable, '-I', str(self.source), 'admit'],
            env={**BASE_ENV, 'PYTHONPATH': str(pollution), 'PYTHONHOME': str(pollution), 'PATH': str(pollution)},
            text=True, capture_output=True, timeout=3)
        self.assertEqual(report.returncode, 70, report.stderr)
        self.assertIn('admitted test entrypoint', report.stderr)
        swift = (ROOT / 'server/Tests/Support/ProcessOwnership/TestCommandOwnership.swift').read_text()
        self.assertIn('reporter.arguments = ["-I", script]', swift)

    def test_host_helper_launch_preserves_restricted_environment_and_tracks_descendants(self):
        self.prepare()
        (self.repo / 'scripts/nested-helper.py').write_text("""import os, runpy, subprocess, sys
assert os.environ['PYTHONPATH'] == '/deliberate/pollution'
assert 'OPENAI_API_KEY' not in os.environ
launch_owned=runpy.run_path(sys.argv[1])['launch_owned']
worker=launch_owned([sys.executable,'-c','import time; time.sleep(.1)'], env={'PATH':'/usr/bin:/bin'})
assert worker.wait(timeout=3) == 0
""")
        self.script('''python3 "$JARVIS_TEST_SUPERVISOR" admit
python3 - <<'CHILD'
import os, runpy, sys
launch_owned=runpy.run_path('scripts/lib/test-command-ownership.py')['launch_owned']
child=launch_owned([sys.executable,'-I','scripts/nested-helper.py',os.path.abspath('scripts/lib/test-command-ownership.py')],
    env={'PATH':'/usr/bin:/bin', 'PYTHONPATH':'/deliberate/pollution'})
assert child.wait(timeout=4) == 0
CHILD
''')
        result=self.result(self.start(environment={'OPENAI_API_KEY':'synthetic-secret-canary'}))
        self.assertEqual(result[0],0,result)
        self.assertEqual(len(self.state()['owned_processes']),2)
        self.assertFalse(self.state()['pending_children'])

    def test_host_registration_failure_kills_and_reaps_term_ignoring_child(self):
        self.prepare()
        text = self.source.read_text().replace(
            "                        if operation == 'register-child':\n",
            """                        if operation == 'register-child':
                            deadline = time.monotonic() + 3
                            while not (HERE.parent.parent / 'helper-ready').exists():
                                if time.monotonic() >= deadline:
                                    raise Refused('fixture child did not become ready')
                                time.sleep(.01)
                            raise Refused('fixture registration failure')
""")
        self.source.write_text(text)
        (self.repo / 'scripts/late-helper.py').write_text("""import os, signal, time
from pathlib import Path
signal.signal(signal.SIGTERM, signal.SIG_IGN)
Path('helper-pid').write_text(str(os.getpid()))
Path('helper-ready').touch()
deadline = time.monotonic() + 5
while not Path('allow-late-write').exists():
    if time.monotonic() >= deadline: raise RuntimeError('fixture write was not released')
    time.sleep(.01)
Path('late-write').touch()
""")
        self.script('''python3 "$JARVIS_TEST_SUPERVISOR" admit
python3 - <<'CHILD'
import os, pathlib, runpy, signal, subprocess, sys, time
launch_owned=runpy.run_path('scripts/lib/test-command-ownership.py')['launch_owned']
try:
    try: launch_owned([sys.executable, '-I', 'scripts/late-helper.py'])
    except subprocess.CalledProcessError: pass
    else: raise AssertionError('registration failure did not propagate')
    pid=int(pathlib.Path('helper-pid').read_text())
    try: os.kill(pid, 0)
    except ProcessLookupError: pass
    else: raise AssertionError('failed launch returned with a surviving or unreaped child')
    pathlib.Path('allow-late-write').touch()
    time.sleep(.1)
    assert not pathlib.Path('late-write').exists(), 'child wrote after launch returned'
finally:
    if pathlib.Path('helper-pid').exists():
        pid=int(pathlib.Path('helper-pid').read_text())
        try: os.kill(pid, signal.SIGKILL)
        except ProcessLookupError: pass
        try: os.waitpid(pid, 0)
        except ChildProcessError: pass
CHILD
''')
        result = self.result(self.start())
        self.assertEqual(result[0], 70, result)
        self.assertEqual(self.state().get('test_status'), 0, result)
        self.assertTrue(self.state()['pending_children'])
        self.assertNotEqual(self.state()['phase'], 'completed')
        self.assertEqual(self.result(self.start())[0], 70)

    def test_process_arguments_are_not_app_identity_and_real_conflict_is_retryable(self):
        self.prepare()
        text=self.source.read_text().replace('pass  # fixture checkout: no desktop preflight', 'protect_apps()')
        text=text.replace("subprocess.check_output(['/bin/ps', '-U', str(os.getuid()), '-o', 'pid='], text=True, timeout=2)",
                          "(HERE / 'fixture-pids').read_text()")
        self.source.write_text(text)
        app_path=self.repo / 'Jarvis Dev.app/Contents/MacOS/JarvisApp'
        mentioned=subprocess.Popen([sys.executable,'-c','import time; time.sleep(10)',str(app_path)], start_new_session=True)
        self.processes.append(mentioned)
        pids=self.source.parent / 'fixture-pids'
        pids.write_text(str(mentioned.pid))
        result=self.result(self.start())
        self.assertEqual(result[0],0,result)
        app_path.parent.mkdir(parents=True)
        fixture_source=self.root / 'non-gui.c'
        fixture_source.write_text('#include <stdio.h>\n#include <unistd.h>\nint main(void) { puts("ready"); fflush(stdout); for (;;) pause(); }\n')
        subprocess.run(['/usr/bin/cc',str(fixture_source),'-o',str(app_path)],check=True,capture_output=True,timeout=30)
        conflict=subprocess.Popen([str(app_path)],stdout=subprocess.PIPE,text=True,start_new_session=True)
        self.processes.append(conflict)
        import select
        self.assertTrue(select.select([conflict.stdout],[],[],3)[0])
        self.assertEqual(conflict.stdout.readline().strip(),'ready')
        pids.write_text(f'{mentioned.pid}\n{conflict.pid}')
        result=self.result(self.start())
        self.assertEqual(result[0],70,result)
        self.assertIn('separately launched',result[1])
        self.assertEqual(self.state()['phase'],'completed')
        self.assertEqual(self.state()['lifecycle_status'],'not-started')
        self.assertIsNone(conflict.poll())
        conflict.terminate(); conflict.wait(timeout=3)
        pids.write_text(str(mentioned.pid))
        result=self.result(self.start())
        self.assertEqual(result[0],0,result)
        self.assertEqual(self.state()['phase'],'completed')
        self.assertIsNone(mentioned.poll())

    def test_preflight_ignores_unrelated_exec_basename_even_with_unlinked_path(self):
        with patch.object(self.module.sys, 'platform', 'darwin'), \
             patch.object(self.module.subprocess, 'check_output', return_value='42\n'), \
             patch.object(self.module.ctypes, 'CDLL') as library, \
             patch.object(self.module, 'process', side_effect=self.module.Refused('EPERM')) as full, \
             patch.object(self.module, 'executable', side_effect=self.module.Refused('ENOENT')) as path:
            for name, effective_uid in ((b'node_repl', 501), (b'login', 0)):
                def snapshot(pid, flavor, arg, pointer, size):
                    self.assertEqual((pid, flavor, arg, size), (42, 13, 0, 64))
                    info = pointer._obj
                    info.words[0] = pid
                    info.comm = name
                    info.credentials[1] = effective_uid
                    info.credentials[3] = 501
                    return size
                library.return_value.proc_pidinfo.side_effect = snapshot
                with self.subTest(name=name):
                    self.assertFalse(self.module.inspect_apps())
            full.assert_not_called()
            path.assert_not_called()

    def test_preflight_app_candidate_requires_known_path_and_stable_birth(self):
        identity = {'pid': 42, 'start': [123, 456], 'parent': 1}
        with patch.object(self.module.sys, 'platform', 'darwin'), \
             patch.object(self.module.subprocess, 'check_output', return_value='42\n'), \
             patch.object(self.module, 'executable_basename', return_value=b'JarvisApp'), \
             patch.object(self.module, 'process', return_value=identity) as current, \
             patch.object(self.module, 'executable') as path:
            path.return_value = '/worktree/Jarvis Dev.app/Contents/MacOS/JarvisApp'
            self.assertTrue(self.module.inspect_apps())
            path.return_value = '/Applications/Jarvis.app/Contents/MacOS/JarvisApp'
            self.assertFalse(self.module.inspect_apps())
            path.side_effect = self.module.Refused('Cannot inspect app executable for 42: errno 2')
            with self.assertRaisesRegex(self.module.Refused, 'errno 2'):
                self.module.inspect_apps()
            path.side_effect = None
            current.side_effect = [identity, {**identity, 'start': [999, 456]}]
            with self.assertRaisesRegex(self.module.Refused, 'identity changed'):
                self.module.inspect_apps()

    def test_preflight_refuses_missing_or_malformed_kernel_basename(self):
        with patch.object(self.module.sys, 'platform', 'darwin'), \
             patch.object(self.module.subprocess, 'check_output', return_value='42\n'), \
             patch.object(self.module.ctypes, 'CDLL') as library, \
             patch.object(self.module.ctypes, 'get_errno') as error, \
             patch.object(self.module, 'process') as full, \
             patch.object(self.module, 'executable') as path:
            for name, returned_pid, count in ((b'', 42, 64), (b'x' * 16, 42, 64),
                                              (b'path/JarvisApp', 42, 64), (b'node_repl', 43, 64),
                                              (b'node_repl', 42, 63)):
                def snapshot(pid, flavor, arg, pointer, size):
                    pointer._obj.words[0] = returned_pid
                    pointer._obj.comm = name
                    return count
                library.return_value.proc_pidinfo.side_effect = snapshot
                with self.subTest(name=name, pid=returned_pid, count=count), \
                     self.assertRaisesRegex(self.module.Refused, 'kernel executable basename'):
                    self.module.inspect_apps()
            library.return_value.proc_pidinfo.side_effect = None
            library.return_value.proc_pidinfo.return_value = 0
            error.return_value = self.module.errno.EPERM
            with self.assertRaisesRegex(self.module.Refused, 'errno 1'):
                self.module.inspect_apps()
            error.return_value = self.module.errno.ESRCH
            self.assertFalse(self.module.inspect_apps())
            full.assert_not_called()
            path.assert_not_called()

    def test_complete_command_deadline_is_enforced(self):
        self.source.write_text(self.source.read_text().replace('COMMAND_SECONDS = 15', 'COMMAND_SECONDS = 1'))
        self.script('python3 "$JARVIS_TEST_SUPERVISOR" admit\nsleep 3\n')
        result=self.result(self.start())
        self.assertEqual(result[0],70,result)
        self.assertIn('command deadline',result[1])
        self.assertNotEqual(self.state()['phase'],'completed')
        self.assertEqual(self.result(self.start())[0], 70)


if __name__ == '__main__':
    if len(sys.argv) > 1:
        sys.exit('Only display-free fixtures are supported; no --live or stress mode')
    unittest.main()
