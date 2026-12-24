"""Check the cycle that builds swc from its predecessor, without a compiler."""

from contextlib import redirect_stdout
import io
import json
import os
from pathlib import Path
import sys
import tarfile
import tempfile
import unittest
from unittest.mock import patch
import zipfile

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / 'compiler'))
import bootstrap


class BootstrapTests(unittest.TestCase):
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory(prefix='swc bootstrap ')
        self.addCleanup(self.temporary.cleanup)
        self.root = Path(self.temporary.name)
        self.output = self.root / 'output'
        self.base = self.root / 'swc'
        self.base.write_bytes(b'base')

    def generations(self, contents):
        """Run the cycle with builds that give `contents` in turn, and return the compilers that built."""
        contents = iter(contents)
        builders = []

        def build(compiler, is_cpp, directory, configuration='release', system=None, origin='-dev'):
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
        archive = self.root / 'swag.zip'
        with zipfile.ZipFile(archive, 'w') as files:
            files.write(self.base, 'swag/swc')
        asset = {'url': archive.as_uri(), 'program': 'swag/swc', 'sha256': bootstrap.digest(self.base)}
        pin = self.root / 'pin.json'
        pin.write_text(json.dumps({'tag': 'swc-1', 'assets': {bootstrap.host(): asset}}))
        with patch.dict(os.environ), redirect_stdout(io.StringIO()):
            os.environ.pop('SWC_BASE', None)
            base, is_cpp = bootstrap.find_base(None, self.output, pin)
            self.assertEqual((base.read_bytes(), is_cpp), (b'base', False))
            with zipfile.ZipFile(archive, 'w') as files:
                files.writestr('swag/swc', b'changed')
            self.assertEqual(bootstrap.find_base(None, self.output, pin)[0].read_bytes(), b'base')
            base.write_bytes(b'damaged')
            with self.assertRaisesRegex(ValueError, 'not the one'):
                bootstrap.find_base(None, self.output, pin)

    def test_a_published_release_is_pinned_and_gives_the_next_number(self):
        source, pin, packaged = (self.root / name for name in ('version.swg', 'pin.json', 'packaged.json'))
        source.write_text('const CompilerVersion  = 0\nconst CompilerRevision = 1\nconst CompilerBuildNum = 1198\n')
        pin.write_text('{"build": 1197}')
        with self.assertRaisesRegex(ValueError, 'no release to pin'):
            bootstrap.mark_published(packaged, source, pin)
        packaged.write_text('{"build": 1198}')
        for _ in range(2):  # Running it again changes nothing.
            self.assertEqual(bootstrap.mark_published(packaged, source, pin), '0.1.1199')
            self.assertEqual(pin.read_text(), '{"build": 1198}')
        packaged.write_text('{"build": 1190}')
        with self.assertRaisesRegex(ValueError, 'older'):
            bootstrap.mark_published(packaged, source, pin)

    def test_the_sources_have_the_number_after_the_published_one(self):
        published = json.loads(bootstrap.PIN.read_text())['build']
        self.assertEqual(int(bootstrap.version_in().rsplit('.', 1)[1]), published + 1)

    def test_the_stamp_names_the_commit_and_its_changes(self):
        answers = {'log': '652d12a275, 2026-12-24', 'status': ''}
        with patch.object(bootstrap, 'git', lambda *arguments: answers[arguments[0]]):
            self.assertEqual(bootstrap.stamp(), '-dev (652d12a275, 2026-12-24)')
            self.assertEqual(bootstrap.stamp(True), ' (652d12a275, 2026-12-24)')
            answers['status'] = ' M a'
            self.assertEqual(bootstrap.stamp(), '-dev (652d12a275, 2026-12-24, modified)')
        with patch.object(bootstrap, 'git', side_effect=OSError):
            self.assertEqual(bootstrap.stamp(), '-dev')

    def test_archives_hold_programs_and_licences(self):
        built = self.root / 'built'
        built.mkdir()
        for name in ('swc', 'swc.pdb', '.swc-artifacts', 'part.swgsrc'):
            (built / name).write_bytes(b'x')
        files = bootstrap.program_files(built)
        self.assertEqual([name for _, name in files], ['swc', 'swc.pdb'])
        for name in ('a.zip', 'a.tar.gz'):
            bootstrap.write_archive(self.root / name, 'a', files, {'swc'})
        expected = {'a/swc', 'a/swc.pdb', 'a/LICENCE', 'a/THIRDPARTY.md'}
        with zipfile.ZipFile(self.root / 'a.zip') as archive:
            self.assertEqual(set(archive.namelist()), expected)
        with tarfile.open(self.root / 'a.tar.gz') as archive:
            self.assertEqual(set(archive.getnames()), expected)
            self.assertEqual(archive.getmember('a/swc').mode, 0o755)
            self.assertEqual(archive.getmember('a/LICENCE').mode, 0o644)
            self.assertEqual({entry.uname for entry in archive}, {''})

    def test_a_requested_base_wins_and_the_cpp_one_is_recognized(self):
        cpp = self.root / 'swc-cpp.exe'
        cpp.touch()
        self.assertEqual(bootstrap.find_base(str(self.base), self.output), (self.base, False))
        with patch.dict(os.environ, {'SWC_BASE': str(cpp)}):
            self.assertEqual(bootstrap.find_base(None, self.output), (cpp, True))
        with self.assertRaisesRegex(ValueError, 'base compiler not found'):
            bootstrap.find_base(str(self.root / 'absent'), self.output)


if __name__ == '__main__':
    unittest.main()
