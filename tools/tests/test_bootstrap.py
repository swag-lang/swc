"""Check the cycle that builds swcs from its predecessor, without a compiler."""

from contextlib import redirect_stdout
import io
import json
import os
from pathlib import Path
import sys
import tempfile
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / 'compiler'))
import bootstrap


class BootstrapTests(unittest.TestCase):
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory(prefix='swcs bootstrap ')
        self.addCleanup(self.temporary.cleanup)
        self.root = Path(self.temporary.name)
        self.output = self.root / 'output'
        self.base = self.root / 'swcs'
        self.base.write_bytes(b'base')

    def generations(self, contents):
        """Run the cycle with builds that give `contents` in turn, and return the compilers that built."""
        contents = iter(contents)
        builders = []

        def build(compiler, is_swc, directory, configuration='release', system=None):
            builders.append((compiler.read_bytes(), configuration))
            directory.mkdir(parents=True, exist_ok=True)
            target = bootstrap.program(directory)
            target.write_bytes(next(contents))
            return target
        with patch.object(bootstrap, 'build', build), redirect_stdout(io.StringIO()):
            result = bootstrap.build_generations(self.base, False, self.output)
        return result, builders

    def test_a_result_that_builds_itself_is_installed(self):
        release, builders = self.generations([b'new', b'new', b'debug'])
        self.assertEqual(release.read_bytes(), b'new')
        self.assertEqual(bootstrap.program(self.output / 'devmode').read_bytes(), b'debug')
        self.assertEqual(builders, [(b'base', 'release'), (b'new', 'release'), (b'new', 'devmode')])

    def test_a_base_with_another_code_generator_needs_a_third_generation(self):
        release, builders = self.generations([b'old code', b'new', b'new', b'debug'])
        self.assertEqual(release.read_bytes(), b'new')
        self.assertEqual(len(builders), 4)

    def test_generations_that_never_agree_install_nothing(self):
        self.generations([b'kept', b'kept', b'debug'])
        with self.assertRaisesRegex(ValueError, 'no two identical'):
            self.generations([b'a', b'b', b'c'])
        self.assertEqual(bootstrap.program(self.output / 'release').read_bytes(), b'kept')

    def test_pinned_base_is_downloaded_once_and_verified(self):
        asset = {'url': self.base.as_uri(), 'sha256': bootstrap.digest(self.base)}
        pin = self.root / 'pin.json'
        pin.write_text(json.dumps({'tag': 'swcs-1', 'assets': {bootstrap.host(): asset}}))
        with patch.dict(os.environ), redirect_stdout(io.StringIO()):
            os.environ.pop('SWCS_BASE', None)
            base, is_swc = bootstrap.find_base(None, self.output, pin)
            self.assertEqual((base.read_bytes(), is_swc), (b'base', False))
            self.base.write_bytes(b'changed')
            self.assertEqual(bootstrap.find_base(None, self.output, pin)[0].read_bytes(), b'base')
            base.write_bytes(b'damaged')
            with self.assertRaisesRegex(ValueError, 'not the one'):
                bootstrap.find_base(None, self.output, pin)

    def test_a_requested_base_wins_and_the_cpp_one_is_recognized(self):
        cpp = self.root / 'swc.exe'
        cpp.touch()
        self.assertEqual(bootstrap.find_base(str(self.base), self.output), (self.base, False))
        with patch.dict(os.environ, {'SWCS_BASE': str(cpp)}):
            self.assertEqual(bootstrap.find_base(None, self.output), (cpp, True))
        with self.assertRaisesRegex(ValueError, 'base compiler not found'):
            bootstrap.find_base(str(self.root / 'absent'), self.output)


if __name__ == '__main__':
    unittest.main()
