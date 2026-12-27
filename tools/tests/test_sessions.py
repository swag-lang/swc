import importlib.util
import os
from pathlib import Path
import subprocess
import tempfile
import unittest
from unittest import mock

SPEC = importlib.util.spec_from_file_location('sessions', Path(__file__).resolve().parents[1] / 'repo/sessions.py')
sessions = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(sessions)

IDENTITY = {'GIT_AUTHOR_NAME': 'test', 'GIT_AUTHOR_EMAIL': 'test@example.com',
            'GIT_COMMITTER_NAME': 'test', 'GIT_COMMITTER_EMAIL': 'test@example.com'}


class SessionsTest(unittest.TestCase):
    def setUp(self):
        self.directory = tempfile.TemporaryDirectory(ignore_cleanup_errors=True)
        self.addCleanup(self.directory.cleanup)
        self.environment = mock.patch.dict(os.environ, IDENTITY)
        self.environment.start()
        self.addCleanup(self.environment.stop)
        root = Path(self.directory.name)
        self.git(root, 'init', '-q', '--bare', 'origin.git')
        self.first, self.second = self.clone(root, 'first'), self.clone(root, 'second')

    def git(self, directory, *arguments):
        return subprocess.run(['git', *arguments], cwd=directory, check=True, capture_output=True).stdout.decode()

    def clone(self, root, name):
        self.git(root, 'clone', '-q', 'origin.git', name)
        return sessions.Channel(root / name)

    def test_the_board_lists_the_sessions_until_they_leave(self):
        self.first.join('claude-release', 'publish', 'tools/')
        self.second.join('codex-safety', 'check the lists')
        self.assertEqual([name for name, _ in self.first.who()], ['claude-release', 'codex-safety'])
        self.assertIn('files: tools/', self.second.who()[0][1])
        self.first.leave('claude-release')
        self.assertEqual([name for name, _ in self.second.who()], ['codex-safety'])

    def test_a_message_is_read_once_by_its_recipient(self):
        self.first.send('claude', 'codex', 'the build fails')
        self.first.send('claude', 'all', 'I pushed')
        self.first.send('claude', 'other', 'not for codex')
        self.assertEqual(sorted(text for *_, text in self.second.read('codex')), ['I pushed\n', 'the build fails\n'])
        self.assertEqual(self.second.read('codex'), [])
        self.assertEqual(len(self.second.read('codex', everything=True)), 2)
        self.assertEqual(self.first.read('claude'), [])

    def test_a_locked_reference_is_read_again(self):
        self.first.send('claude', 'codex', 'hello')
        lock = self.second.root / '.git' / 'refs' / 'remotes' / 'origin' / 'sessions.lock'
        lock.parent.mkdir(parents=True, exist_ok=True)
        lock.touch()
        with mock.patch.object(sessions.time, 'sleep', side_effect=lambda _: lock.unlink(missing_ok=True)) as pause:
            self.assertEqual([text for *_, text in self.second.read('codex')], ['hello\n'])
        self.assertEqual(pause.call_count, 1)

    def test_a_refused_push_is_tried_again_on_the_new_head(self):
        self.first.join('one', 'start')
        moved = []

        def move():
            if not moved:
                moved.append(True)
                self.second.send('two', 'one', 'first')

        self.first.before_push = move
        self.first.send('one', 'two', 'second')
        self.assertEqual(len(self.first.read('one')), 1)
        self.assertEqual(len(self.second.read('two')), 1)

    def test_writing_leaves_the_checkout_alone(self):
        self.first.join('one', 'start')
        self.assertEqual(self.git(self.first.root, 'status', '--porcelain'), '')
        self.assertEqual(self.git(self.first.root, 'branch', '--list'), '')

    def test_a_name_cannot_leave_its_folder(self):
        for name in ('../x', 'All', 'all', ''):
            with self.assertRaises(ValueError):
                self.first.join(name, 'x')


if __name__ == '__main__':
    unittest.main()
