#!/usr/bin/env python3
"""Exercise the shipped CLI against a real Unix socket and controlling PTY."""
import json
import base64
import errno
import pty
import select
import signal
import sqlite3
import time
import os
from pathlib import Path
import socket
import subprocess
import sys
import tempfile
import threading
import unittest

BINARY = Path(sys.argv.pop(1) if len(sys.argv) > 1 else
              'build/Build/Products/Debug/Glint.app/Contents/Helpers/glint').resolve()
PANE = '12345678-1234-1234-1234-123456789abc:1'


class CLITests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory(prefix='glint-cli-', dir='/tmp')
        self.root = Path(self.temp.name)
        self.path = self.root / 'control.sock'
        self.token = 'test-only-token'
        self.path.with_suffix('.token').write_text(self.token)
        self.path.with_suffix('.token').chmod(0o600)
        self.addCleanup(self.temp.cleanup)

    def run_cli(self, *args):
        return subprocess.run([str(BINARY), '--socket', str(self.path), *args],
                              text=True, capture_output=True, timeout=8)

    def exchange(self, args, response):
        listener = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        listener.bind(str(self.path))
        self.path.chmod(0o600)
        listener.listen(1)
        listener.settimeout(5)
        captured = []
        errors = []

        def serve():
            try:
                conn, _ = listener.accept()
                with conn:
                    with conn.makefile('rb') as reader:
                        captured.append(json.loads(reader.readline()))
                    payload = (json.dumps(response, ensure_ascii=False) + '\n').encode()
                    for offset in range(0, len(payload), 2048):
                        conn.sendall(payload[offset:offset + 2048])
            except Exception as error:
                errors.append(error)
            finally:
                listener.close()

        worker = threading.Thread(target=serve, daemon=True)
        worker.start()
        result = self.run_cli(*args)
        worker.join(6)
        self.assertFalse(worker.is_alive())
        self.assertFalse(errors, errors)
        self.assertEqual(len(captured), 1)
        return result, captured[0]

    def test_list(self):
        result, request = self.exchange(['panes', 'list'], {'ok': True, 'panes': [{'pane': PANE}]})
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(request, {'cmd': 'list'})
        self.assertEqual(json.loads(result.stdout)['panes'][0]['pane'], PANE)

    def test_read_unicode_scrollback_and_large_partial_response(self):
        # Keep enough chunks to catch repeated scans of the accumulated response.
        text = ('你好😀\t  output\n' * 300000) + 'end'
        result, request = self.exchange(
            ['pane', 'read', PANE, '--scrollback', '--max-lines', '10000'],
            {'ok': True, 'pane': PANE, 'text': text})
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stdout, text + '\n')
        self.assertEqual(request, {'cmd': 'read-text', 'pane': PANE, 'scrollback': True,
                                   'maxLines': 10000, 'token': self.token})
        self.assertNotIn(self.token, result.stdout + result.stderr)

    def test_read_json(self):
        response = {'ok': True, 'text': 'hello\nworld'}
        result, _ = self.exchange(['pane', 'read', PANE, '--json'], response)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(json.loads(result.stdout), response)

    def test_send_quoted_unicode_and_newlines(self):
        text = "literal '$HOME' `whoami`\n你好😀"
        result, request = self.exchange(['pane', 'send', PANE, '--text', text, '--enter'], {'ok': True})
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(request['text'], text)
        self.assertIs(request['enter'], True)
        self.assertEqual(request['token'], self.token)

    def test_help_text_can_be_sent_as_input(self):
        result, request = self.exchange(['pane', 'send', PANE, '--text', '--help'], {'ok': True})
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(request['text'], '--help')

    def test_help_after_socket_options_without_control(self):
        for prefix in [[], ['--debug'], ['--socket', str(self.path)]]:
            for command in [[], ['panes'], ['pane'], ['pane', 'read'],
                            ['pane', 'send'], ['pane', 'key'], ['pane', 'focus']]:
                with self.subTest(prefix=prefix, command=command):
                    result = subprocess.run([str(BINARY), *prefix, *command, '--help'],
                                            capture_output=True, text=True, timeout=5)
                    self.assertEqual(result.returncode, 0, result.stderr)
                    self.assertIn('Usage / 用法:', result.stdout)
                    self.assertEqual(result.stderr, '')
        self.assertFalse(self.path.exists())

    def test_help_does_not_hide_invalid_socket_options(self):
        for options in [['--debug', '--debug'], ['--socket', str(self.path), '--debug'],
                        ['--debug', '--socket', str(self.path)], ['--unknown']]:
            with self.subTest(options=options):
                result = subprocess.run([str(BINARY), *options, '--help'],
                                        capture_output=True, text=True, timeout=5)
                self.assertEqual(result.returncode, 2)
                self.assertEqual(result.stdout, '')

    def test_keys(self):
        result, request = self.exchange(['pane', 'key', PANE, 'down', 'A', 'enter'], {'ok': True})
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(request['keys'], ['down', 'A', 'enter'])
        self.assertEqual(request['token'], self.token)

    def test_focus_is_explicit(self):
        result, request = self.exchange(['pane', 'focus', PANE], {'ok': True})
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(request, {'cmd': 'focus', 'pane': PANE})

    def test_server_rejection_has_failure_exit_and_no_token_leak(self):
        result, _ = self.exchange(['pane', 'read', PANE], {'ok': False, 'error': 'disabled'})
        self.assertEqual(result.returncode, 1)
        self.assertIn('disabled', result.stderr)
        self.assertEqual(result.stdout, '')
        self.assertNotIn(self.token, result.stderr)

    def test_offline_does_not_start_glint_or_create_socket(self):
        self.path.with_suffix('.token').unlink()
        for args in [['panes', 'list'], ['pane', 'read', PANE],
                     ['pane', 'send', PANE, '--text', 'hello'], ['pane', 'focus', PANE]]:
            result = self.run_cli(*args)
            self.assertEqual(result.returncode, 1)
            self.assertIn('External control', result.stderr)
            self.assertFalse(self.path.exists())
            self.assertFalse(self.path.with_suffix('.token').exists())

    def test_invalid_arguments_are_rejected_before_connecting(self):
        for args in [['unknown'], ['pane', 'read', 'bad'], ['pane', 'read', PANE, '--max-lines', '0'],
                     ['pane', 'read', PANE, '--max-lines', '10001'],
                     ['pane', 'read', PANE, '--max-lines', '2.5'],
                     ['pane', 'send', PANE, '--enter'], ['pane', 'key', PANE, 'ctrl-c'],
                     ['pane', 'focus', PANE, 'extra']]:
            result = self.run_cli(*args)
            self.assertEqual(result.returncode, 2, (args, result.stderr))

    def test_install_link_and_help_without_control(self):
        directory = self.root / 'bin'
        args = [str(BINARY), 'install', '--directory', str(directory)]
        result = subprocess.run(args, capture_output=True, text=True, timeout=5)
        self.assertEqual(result.returncode, 0, result.stderr)
        inode = (directory / 'glint').lstat().st_ino
        result = subprocess.run(args, capture_output=True, text=True, timeout=5)
        self.assertEqual(result.returncode, 1)
        self.assertEqual((directory / 'glint').lstat().st_ino, inode)
        link = directory / 'glint'
        self.assertTrue(link.is_symlink())
        self.assertEqual(link.resolve(), BINARY)
        result = subprocess.run(['glint', '--help'], env={**os.environ, 'PATH': str(directory)},
                                capture_output=True, text=True, timeout=5)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn('External control', result.stdout)
        self.assertFalse(self.path.exists())
        # Uninstalling through PATH resolves this CLI, not cwd/glint or the GUI.
        result = subprocess.run(['glint', 'uninstall', '--directory', str(directory)],
                                env={**os.environ, 'PATH': str(directory)},
                                capture_output=True, text=True, timeout=5)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertFalse(link.exists())
        self.assertTrue(BINARY.is_file())
        result = subprocess.run(args, capture_output=True, text=True, timeout=5)
        self.assertEqual(result.returncode, 0, result.stderr)

    def test_install_repairs_only_links_to_other_glint_bundles(self):
        directory = self.root / 'bin'
        directory.mkdir()
        link = directory / 'glint'
        old = self.root / 'Moved/Glint.app/Contents/Helpers/glint'
        link.symlink_to(old)
        result = subprocess.run([str(BINARY), 'install', '--directory', str(directory)],
                                capture_output=True, text=True, timeout=5)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(link.resolve(), BINARY)
        link.unlink()
        link.symlink_to(old)
        result = subprocess.run([str(BINARY), 'uninstall', '--directory', str(directory)],
                                capture_output=True, text=True, timeout=5)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertFalse(link.is_symlink())

    def test_install_and_uninstall_preserve_another_existing_glint(self):
        directory = self.root / 'bin'
        directory.mkdir()
        other = self.root / 'Other/Glint.app/Contents/Helpers/glint'
        other.parent.mkdir(parents=True)
        other.write_text('#!/bin/sh\nexit 0\n')
        other.chmod(0o755)
        link = directory / 'glint'
        link.symlink_to(other)
        inode = link.lstat().st_ino
        for command in ['install', 'uninstall']:
            result = subprocess.run([str(BINARY), command, '--directory', str(directory)],
                                    capture_output=True, text=True, timeout=5)
            self.assertEqual(result.returncode, 1, result.stderr)
            self.assertEqual(link.resolve(), other.resolve())
            self.assertEqual(link.lstat().st_ino, inode)
            self.assertIn('another', result.stderr)
        self.assertTrue(other.is_file())

    def test_custom_socket_rejects_unsafe_permissions_without_sending_token(self):
        for target in ['directory', 'socket', 'token', 'token-symlink']:
            with self.subTest(target=target):
                listener = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
                listener.bind(str(self.path))
                listener.listen(1)
                listener.settimeout(0.3)
                self.path.chmod(0o600)
                token = self.path.with_suffix('.token')
                if target == 'directory': self.root.chmod(0o755)
                if target == 'socket': self.path.chmod(0o666)
                if target == 'token': token.chmod(0o644)
                if target == 'token-symlink':
                    original = self.root / 'original-token'
                    token.rename(original)
                    token.symlink_to(original)
                requests = []
                def serve():
                    try:
                        conn, _ = listener.accept()
                        with conn:
                            requests.append(conn.recv(4096))
                            conn.sendall(b'{"ok":true,"text":"unsafe"}\n')
                    except (TimeoutError, BrokenPipeError): pass
                    finally: listener.close()
                worker = threading.Thread(target=serve, daemon=True)
                worker.start()
                result = self.run_cli('pane', 'read', PANE)
                worker.join(1)
                self.root.chmod(0o700)
                token.unlink()
                token.write_text(self.token)
                token.chmod(0o600)
                self.path.unlink()
                self.assertEqual(result.returncode, 1, result.stderr)
                self.assertIn('unsafe', result.stderr.lower())
                self.assertEqual(requests, [])

    def test_oversized_encoded_request_is_rejected_before_connecting(self):
        listener = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        self.addCleanup(listener.close)
        listener.bind(str(self.path))
        self.path.chmod(0o600)
        listener.listen(1)
        listener.settimeout(0.1)
        # JSON escaping expands this under-argv-limit input beyond the protocol limit.
        result = self.run_cli('pane', 'send', PANE, '--text', '\x01' * 180000)
        self.assertEqual(result.returncode, 2, result.stderr)
        self.assertIn('request-too-large', result.stderr)
        self.assertNotIn(self.token, result.stderr)
        with self.assertRaises(TimeoutError): listener.accept()

    def test_uninstall_preserves_other_files_and_links(self):
        directory = self.root / 'bin'
        directory.mkdir()
        link = directory / 'glint'
        link.write_text('another tool')
        args = [str(BINARY), 'uninstall', '--directory', str(directory)]
        result = subprocess.run(args, capture_output=True, text=True, timeout=5)
        self.assertEqual(result.returncode, 1)
        self.assertEqual(link.read_text(), 'another tool')
        link.unlink()
        link.symlink_to('/missing/another-tool')
        result = subprocess.run(args, capture_output=True, text=True, timeout=5)
        self.assertEqual(result.returncode, 1)
        self.assertEqual(os.readlink(link), '/missing/another-tool')

    def test_uninstall_absent_reports_not_installed(self):
        result = subprocess.run([str(BINARY), 'uninstall', '--directory', str(self.root / 'absent')],
                                capture_output=True, text=True, timeout=5)
        self.assertEqual(result.returncode, 1)
        self.assertFalse((self.root / 'absent').exists())

    def test_install_preserves_other_files_and_links(self):
        directory = self.root / 'bin'
        directory.mkdir()
        link = directory / 'glint'
        link.write_text('other command')
        result = subprocess.run([str(BINARY), 'install', '--directory', str(directory)],
                                capture_output=True, text=True, timeout=5)
        self.assertEqual(result.returncode, 1)
        self.assertEqual(link.read_text(), 'other command')
        link.unlink()
        link.symlink_to('/missing/other-command')
        result = subprocess.run([str(BINARY), 'install', '--directory', str(directory)],
                                capture_output=True, text=True, timeout=5)
        self.assertEqual(result.returncode, 1)
        self.assertEqual(os.readlink(link), '/missing/other-command')



class ProviderPTYTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory(prefix='glint-provider-pty-', dir='/tmp')
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)
        self.bin = self.root / 'bin'
        self.bin.mkdir()
        for app in ('claude', 'codex'):
            executable = self.bin / app
            executable.write_text('#!/bin/sh\nexit 99\n')
            executable.chmod(0o700)
        self.rc = self.root / '.zshrc'
        self.rc.write_text("""
export PATH="$HOME/bin:/usr/bin:/bin:/usr/sbin:/sbin"
alias cx='command codex --dangerously-bypass-approvals-and-sandbox'
alias codex='codex --dangerously-bypass-approvals-and-sandbox'
cc () { claude --dangerously-skip-permissions "$@" }
""")
        database = self.root / '.cc-switch' / 'cc-switch.db'
        database.parent.mkdir()
        with sqlite3.connect(database) as db:
            db.execute('CREATE TABLE providers(id TEXT,app_type TEXT,name TEXT,settings_config TEXT,sort_index INTEGER)')
            for app in ('claude', 'codex'):
                settings = {'env': {'ANTHROPIC_AUTH_TOKEN': 'fake-pty-key', 'ANTHROPIC_BASE_URL': 'https://relay.example.test'}} if app == 'claude' else {
                    'auth': {'OPENAI_API_KEY': 'fake-pty-key'},
                    'config': 'model_provider="fixture"\n[model_providers.fixture]\nbase_url="https://relay.example.test/v1"\nwire_api="responses"\n'}
                db.execute('INSERT INTO providers VALUES(?,?,?,?,0)', ('fixture', app, 'PTY fixture', json.dumps(settings)))
        self.env = {'HOME': str(self.root), 'CFFIXED_USER_HOME': str(self.root), 'ZDOTDIR': str(self.root),
                    'PATH': str(self.bin) + ':/usr/bin:/bin:/usr/sbin:/sbin', 'TERM': 'xterm-256color',
                    'LLVM_PROFILE_FILE': str(self.root / 'cli-%p.profraw')}

    def run_pty(self, args, timeout=10, send_input=False, environment=None):
        # forkpty gives the CLI a *controlling* terminal and foreground process
        # group; merely attaching subprocess stdio to openpty misses this bug.
        start = time.monotonic()
        pid, master = pty.fork()
        if pid == 0:
            os.chdir(self.root)
            os.execve(str(BINARY), [str(BINARY), *args], environment or self.env)
        output = bytearray()
        status = None
        sent = False
        try:
            while time.monotonic() - start < timeout:
                if select.select([master], [], [], 0.05)[0]:
                    try:
                        chunk = os.read(master, 65536)
                    except OSError as error:
                        if error.errno != errno.EIO: raise
                        chunk = b''
                    output.extend(chunk)
                if send_input and not sent and b'AGENT_READY' in output:
                    os.write(master, b'tty-input\n')
                    sent = True
                if status is None:
                    waited, value = os.waitpid(pid, os.WNOHANG)
                    if waited == pid: status = value
                if status is not None:
                    # Drain the final writes even when the child already exited.
                    while select.select([master], [], [], 0)[0]:
                        try: chunk = os.read(master, 65536)
                        except OSError as error:
                            if error.errno != errno.EIO: raise
                            break
                        if not chunk: break
                        output.extend(chunk)
                    return os.waitstatus_to_exitcode(status), output.decode(), time.monotonic() - start, pid
            self.fail('PTY child did not finish within %ss: %s' % (timeout, output.decode()))
        finally:
            if status is None:
                os.killpg(pid, signal.SIGKILL)
                os.waitpid(pid, 0)
            os.close(master)

    def dry_run(self, app, command, **kwargs):
        return self.run_pty(['provider', 'dry-run', app, 'fixture', '--command', command, '--', 'hi'], **kwargs)

    def test_cx_nested_and_self_aliases_with_controlling_tty(self):
        code, output, elapsed, _ = self.dry_run('codex', 'cx --no-daemon --model gpt-6.3-astra')
        self.assertEqual(code, 0, output)
        self.assertLess(elapsed, 10)
        report = json.loads(output)
        self.assertEqual(report['executable'], str(self.bin / 'codex'))
        args = report['arguments']
        self.assertEqual(args.count('--dangerously-bypass-approvals-and-sandbox'), 1)
        self.assertIn('--no-daemon', args)
        self.assertEqual(args[args.index('--model') + 1], 'gpt-6.3-astra')
        self.assertIn('hi', args)
        self.assertNotIn('fake-pty-key', output)
        self.assertNotIn('command', args)

    def test_cc_forwarding_function_with_controlling_tty(self):
        code, output, elapsed, _ = self.dry_run('claude', 'cc --model opus')
        self.assertEqual(code, 0, output)
        self.assertLess(elapsed, 10)
        report = json.loads(output)
        self.assertEqual(report['executable'], str(self.bin / 'claude'))
        self.assertEqual(report['arguments'][:4], ['--dangerously-skip-permissions', '--model', 'opus', 'hi'])
        self.assertNotIn('fake-pty-key', output)

    def test_prefixes_alias_chain_and_quoted_function_argument(self):
        with self.rc.open('a') as rc:
            rc.write("""
alias wrapped='nocorrect noglob builtin command cx --extra-flag'
quoted () { command claude --append-system-prompt 'two words' "$@" }
""")
        code, output, _, _ = self.dry_run('codex', 'wrapped --model example')
        self.assertEqual(code, 0, output)
        args = json.loads(output)['arguments']
        self.assertIn('--extra-flag', args)
        self.assertEqual(args.count('--dangerously-bypass-approvals-and-sandbox'), 1)
        for prefix in ('nocorrect', 'noglob', 'builtin', 'command', 'cx'):
            self.assertNotIn(prefix, args)
        code, output, _, _ = self.dry_run('claude', 'quoted --model opus')
        self.assertEqual(code, 0, output)
        self.assertIn('two words', json.loads(output)['arguments'])
        # Bare executable names must also respect their configured aliases.
        code, output, _, _ = self.dry_run('codex', 'codex --model example')
        self.assertEqual(code, 0, output)
        self.assertEqual(json.loads(output)['arguments'].count('--dangerously-bypass-approvals-and-sandbox'), 1)

    def test_complex_functions_and_alias_cycles_fail_without_execution(self):
        with self.rc.open('a') as rc:
            rc.write("""
bad () { touch "$HOME/function-executed"; claude "$@" }
substitution () { claude "$(touch "$HOME/function-executed")" "$@" }
alias cyclea='cycleb'
alias cycleb='cyclea'
""")
        for command in ('bad', 'substitution', 'cyclea', 'cc | cat', 'cc; echo unsafe'):
            with self.subTest(command=command):
                code, output, _, _ = self.dry_run('claude', command)
                self.assertNotEqual(code, 0, output)
                self.assertIn('Cannot isolate', output)
                self.assertIn('无法隔离', output)
        self.assertFalse((self.root / 'function-executed').exists())

    def test_resolver_has_no_tty_and_timeout_kills_startup_jobs(self):
        self.rc.write_text("""
print -r -- $$ > "$HOME/resolver.pid"
[[ ! -t 0 && ! -t 1 && ! -t 2 ]] && print -r -- no-stdio-tty > "$HOME/stdio-check"
if ( : < /dev/tty ) 2>/dev/null; then
  print -r -- has-controlling-tty > "$HOME/control-check"
else
  print -r -- no-controlling-tty > "$HOME/control-check"
fi
sleep 30 &
print -r -- $! > "$HOME/sleeper.pid"
wait
""")
        code, output, elapsed, _ = self.dry_run('codex', 'cx', timeout=13)
        self.assertNotEqual(code, 0, output)
        self.assertGreaterEqual(elapsed, 9.5)
        self.assertLess(elapsed, 12)
        self.assertIn('timed out after 10 seconds', output)
        self.assertIn('超过 10 秒', output)
        self.assertEqual((self.root / 'stdio-check').read_text().strip(), 'no-stdio-tty')
        self.assertEqual((self.root / 'control-check').read_text().strip(), 'no-controlling-tty')
        for name in ('resolver.pid', 'sleeper.pid'):
            pid = int((self.root / name).read_text())
            for _ in range(40):
                try: os.kill(pid, 0)
                except ProcessLookupError: break
                time.sleep(0.05)
            else: self.fail('%s survived resolver timeout' % name)

    def test_stopped_resolver_is_killed_after_timeout(self):
        self.rc.write_text('print -r -- $$ > "$HOME/resolver.pid"\nkill -STOP $$\n')
        code, output, elapsed, _ = self.dry_run('codex', 'cx', timeout=13)
        self.assertNotEqual(code, 0, output)
        self.assertGreaterEqual(elapsed, 9.5)
        self.assertLess(elapsed, 12)
        self.assertIn('timed out after 10 seconds', output)
        self.assertIn('超过 10 秒', output)
        with self.assertRaises(ProcessLookupError):
            os.kill(int((self.root / 'resolver.pid').read_text()), 0)

    def test_execve_preserves_agent_controlling_tty_foreground_group_and_input(self):
        fake = """import json, os, sys, termios, tty
before = termios.tcgetattr(0)
tty.setcbreak(0)
try:
    print('AGENT_READY', flush=True)
    line = sys.stdin.readline().strip()
finally:
    termios.tcsetattr(0, termios.TCSANOW, before)
print('AGENT_RESULT ' + json.dumps({'stdin_tty': os.isatty(0), 'stdout_tty': os.isatty(1),
      'stderr_tty': os.isatty(2), 'foreground': os.tcgetpgrp(0) == os.getpgrp(),
      'pid': os.getpid(), 'pgid': os.getpgrp(), 'sid': os.getsid(0), 'input': line}), flush=True)
"""
        for app, command in (('codex', 'cx --no-daemon'), ('claude', 'cc')):
            with self.subTest(app=app):
                (self.bin / app).write_text('#!' + sys.executable + '\n' + fake)
                described = subprocess.run([str(BINARY), 'provider', 'describe', app, 'fixture'],
                                           env=self.env, cwd=self.root, capture_output=True, check=True, timeout=5)
                env = {**self.env, 'GLINT_TASK_PROVIDER_BINDING': base64.b64encode(described.stdout).decode()}
                code, output, _, pid = self.run_pty(['provider', 'launch', app, 'fixture', '--command', command, '--'],
                                                  environment=env, send_input=True)
                self.assertEqual(code, 0, output)
                report = json.loads(output.split('AGENT_RESULT ', 1)[1])
                for key in ('stdin_tty', 'stdout_tty', 'stderr_tty', 'foreground'):
                    self.assertTrue(report[key], report)
                for key in ('pid', 'pgid', 'sid'):
                    self.assertEqual(report[key], pid)
                self.assertEqual(report['input'], 'tty-input')
                self.assertNotIn('fake-pty-key', output)


class CommitCommandTests(unittest.TestCase):
    """`glint commit` end to end with a fake claude that really commits."""

    FAKE_CLAUDE = r"""#!/bin/sh
cat > "$HOME/last-prompt.txt"
printf '%s\n' "$@" > "$HOME/last-args.txt"
printf 'started\n' >> "$HOME/attempts"
for proxy in "$HTTPS_PROXY" "$https_proxy" "$HTTP_PROXY" "$http_proxy" "$ALL_PROXY" "$all_proxy"; do
  [ "$proxy" = "http://cc:testPrivateProxy@127.0.0.1:$TEST_PORT" ] || exit 9
done
[ "$NO_PROXY" = 'localhost,127.0.0.1,::1' ] && [ "$no_proxy" = "$NO_PROXY" ] || exit 9
[ "$CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC" = 1 ] && [ -z "$UNRELATED_SETTING" ] || exit 9
printf 'routed\n' >> "$HOME/attempts"
if [ "$TEST_ERROR" = 1 ]; then printf 'Failed via %s\n' "$HTTPS_PROXY" >&2; exit 1; fi
case "$*" in
  *"claude 'primary'"*) printf '{"result":"API Error: 429","is_error":true}\n'; exit 1 ;;
esac
git add -A >/dev/null && git commit -qm "feat: ✨ fake" >/dev/null || { printf '{"result":"SKIP nothing","is_error":false}\n'; exit 0; }
printf '{"result":"OK %s feat: ✨ fake\\n\\n多写一段说明","is_error":false}\n' "$(git rev-parse --short HEAD)"
"""

    def setUp(self):
        self.temp = tempfile.TemporaryDirectory(prefix='glint-commit-', dir='/tmp')
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)
        bin_dir = self.root / 'bin'
        bin_dir.mkdir()
        claude = bin_dir / 'claude'
        claude.write_text(self.FAKE_CLAUDE)
        claude.chmod(0o700)
        (self.root / '.zshrc').write_text('export PATH="$HOME/bin:/usr/bin:/bin:/usr/sbin:/sbin"\n')
        self.listener = socket.socket()
        self.addCleanup(self.listener.close)
        self.listener.bind(('127.0.0.1', 0))
        self.listener.listen()
        port = self.listener.getsockname()[1]
        proxy = f'http://cc:testPrivateProxy@127.0.0.1:{port}'
        self.route = dict.fromkeys(('HTTPS_PROXY', 'https_proxy', 'HTTP_PROXY', 'http_proxy', 'ALL_PROXY', 'all_proxy'), proxy)
        self.route.update(NO_PROXY='localhost,127.0.0.1,::1', no_proxy='localhost,127.0.0.1,::1',
                          CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC='1', BROWSER='ccline-no-browser',
                          TZ='America/Los_Angeles', UNRELATED_SETTING='ignored')
        self.settings = self.root / '.claude' / 'settings.json'
        self.settings.parent.mkdir()
        self.settings.write_text(json.dumps({'env': self.route, 'hooks': {'ignored': []}}))
        database = self.root / '.cc-switch' / 'cc-switch.db'
        database.parent.mkdir()
        with sqlite3.connect(database) as db:
            db.execute('CREATE TABLE providers(id TEXT,app_type TEXT,name TEXT,settings_config TEXT,sort_index INTEGER)')
            for pid in ('primary', 'backup'):
                settings = {'env': {'ANTHROPIC_AUTH_TOKEN': 'fake-commit-key-' + pid,
                                    'ANTHROPIC_BASE_URL': 'https://relay.example.test'}}
                db.execute('INSERT INTO providers VALUES(?,?,?,?,0)', (pid, 'claude', pid.title(), json.dumps(settings)))
        self.repo = self.root / 'repo'
        self.repo.mkdir()
        self.env = {'HOME': str(self.root), 'CFFIXED_USER_HOME': str(self.root), 'ZDOTDIR': str(self.root),
                    'TEST_PORT': str(port), 'HTTPS_PROXY': 'http://wrong.invalid', 'no_proxy': '*',
                    'PATH': '/usr/bin:/bin:/usr/sbin:/sbin', 'GIT_CONFIG_GLOBAL': '/dev/null',
                    'GIT_AUTHOR_NAME': 't', 'GIT_AUTHOR_EMAIL': 't@example.test',
                    'GIT_COMMITTER_NAME': 't', 'GIT_COMMITTER_EMAIL': 't@example.test',
                    'LLVM_PROFILE_FILE': str(self.root / 'cli-%p.profraw')}
        git = lambda *a: subprocess.run(['git', *a], cwd=self.repo, env=self.env, check=True, capture_output=True)
        git('init', '-q')
        (self.repo / 'a.txt').write_text('one\n')
        git('add', 'a.txt')
        git('commit', '-qm', 'init')
        (self.repo / 'a.txt').write_text('two\n')
        (self.repo / '新文件.txt').write_text('new\n')

    def commit(self, *args):
        return subprocess.run([str(BINARY), 'commit', '--repo', str(self.repo), *args],
                              cwd=self.root, env=self.env, text=True, capture_output=True, timeout=30)

    def test_dry_run_reports_isolated_claude_invocation(self):
        result = self.commit('--mode', 'push', '--provider', 'primary', '--dry-run')
        self.assertEqual(result.returncode, 0, result.stderr)
        plan = json.loads(result.stdout)
        self.assertTrue(plan['executable'].endswith('/bin/claude'))
        args = plan['arguments']
        for flag in ('-p', '--setting-sources', '--strict-mcp-config', '--no-session-persistence'):
            self.assertIn(flag, args)
        self.assertEqual(args[args.index('--setting-sources') + 1], '')
        self.assertEqual(args[args.index('--permission-mode') + 1], 'bypassPermissions')
        self.assertEqual(args[args.index('--model') + 1], 'haiku')
        settings = json.loads(args[args.index('--settings') + 1])
        self.assertIn('Bash(git push --force:*)', settings['permissions']['deny'])
        self.assertIn('provider key claude', settings['apiKeyHelper'])
        self.assertNotIn('fake-commit-key', result.stdout)
        self.assertEqual(plan['environment']['HTTPS_PROXY'], '***')
        self.assertNotIn('testPrivateProxy', result.stdout + result.stderr)
        self.assertIn('然后推送到远程', plan['prompt'])
        self.assertIn('新文件.txt', plan['prompt'])

    def test_commits_and_falls_back_to_backup_provider(self):
        result = self.commit('--provider', 'primary', '--backup-provider', 'backup')
        self.assertEqual(result.returncode, 0, result.stderr + result.stdout)
        report = json.loads(result.stdout)
        self.assertEqual(report['status'], 'ok')
        self.assertEqual(report['provider'], 'Backup')
        self.assertEqual(report['title'], 'feat: ✨ fake')
        self.assertEqual((self.root / 'attempts').read_text().splitlines(), ['started', 'routed'] * 2)
        status = subprocess.run(['git', 'status', '--porcelain'], cwd=self.repo, env=self.env,
                                text=True, capture_output=True).stdout
        self.assertEqual(status, '')
        self.assertNotIn('fake-commit-key', result.stdout + result.stderr)

    def test_subscription_uses_line_without_modifying_settings(self):
        before = self.settings.read_bytes()
        result = self.commit()
        self.assertEqual(result.returncode, 0, result.stderr + result.stdout)
        self.assertEqual(json.loads(result.stdout)['provider'], 'subscription')
        self.assertEqual(self.settings.read_bytes(), before)
        self.assertNotIn('testPrivateProxy', (self.root / 'last-args.txt').read_text())

    def test_invalid_or_unavailable_line_never_starts_claude(self):
        for contents in (None, '{', '{}', json.dumps({'env': dict(self.route, NO_PROXY='*')}),
                         json.dumps({'env': dict(self.route, https_proxy='http://wrong.invalid')})):
            if contents is not None:
                self.settings.write_text(contents)
            else:
                self.settings.rename(self.root / 'original.json')
            result = self.commit('--backup-provider', 'backup')
            self.assertEqual(result.returncode, 1)
            self.assertIn('cc-line', json.loads(result.stdout)['detail'])
            self.assertFalse((self.root / 'attempts').exists())
        self.listener.close()
        self.settings.write_text(json.dumps({'env': self.route}))
        result = self.commit('--provider', 'backup')
        self.assertEqual(result.returncode, 1)
        self.assertFalse((self.root / 'attempts').exists())

    def test_proxy_credentials_redacted_from_errors(self):
        self.env['TEST_ERROR'] = '1'
        result = self.commit()
        self.assertEqual(result.returncode, 1)
        self.assertIn('Failed via', json.loads(result.stdout)['detail'])
        self.assertNotIn('testPrivateProxy', result.stdout + result.stderr)

    def test_failure_without_backup_exits_nonzero(self):
        result = self.commit('--provider', 'primary')
        self.assertEqual(result.returncode, 1)
        self.assertEqual(json.loads(result.stdout)['status'], 'failed')

    def test_rejects_unknown_arguments(self):
        result = self.commit('--bogus')
        self.assertEqual(result.returncode, 2)


if __name__ == '__main__':
    unittest.main()
