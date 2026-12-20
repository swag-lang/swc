"""Check selection and verification of Scope's bundled Shaderc archive."""

import hashlib
import json
from pathlib import Path
import sys
import tempfile
import unittest
from unittest.mock import patch
import zipfile

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import scope_shaderc


class ScopeShadercTests(unittest.TestCase):
    def test_extracts_and_verifies_the_selected_archive(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            vendor = root / 'apps/modules/swagscope/datas/shaderc'
            vendor.mkdir(parents=True)
            contents = b'static archive'
            sha = hashlib.sha256(contents).hexdigest()
            manifest = {'linux-x64': {'file': 'scope_shaderc.a', 'sha256': sha}}
            (vendor / 'archives.json').write_text(json.dumps(manifest), encoding='utf-8')
            with zipfile.ZipFile(vendor / 'linux-x64.zip', 'w') as archive:
                archive.writestr('scope_shaderc.a', contents)
            runtime = {name: root / name for name in ('libstdc++.a', 'libgcc.a', 'libgcc_eh.a')}
            for archive in runtime.values():
                archive.touch()

            def runtime_filename(command, *, text):
                self.assertEqual(command[0], '/usr/bin/g++-14')
                self.assertTrue(text)
                return str(runtime[command[1].removeprefix('-print-file-name=')]) + '\n'

            with patch.object(scope_shaderc.shutil, 'which', return_value='/usr/bin/g++-14'), \
                    patch.object(scope_shaderc.subprocess, 'check_output', side_effect=runtime_filename):
                options = scope_shaderc.link_options(root, False)
                library = root / 'apps/.output/shaderc/linux-x64' / sha / 'scope_shaderc.a'
                self.assertEqual(library.read_bytes(), contents)
                self.assertEqual(options, [
                    '--tag', f'Scope.ShadercAdapter: string = {library.resolve().as_posix()}',
                    '--tag', f'Scope.ShadercCxxRuntime: string = {runtime["libstdc++.a"].resolve().as_posix()}',
                    '--tag', f'Scope.ShadercGccRuntime: string = {runtime["libgcc.a"].resolve().as_posix()}',
                    '--tag', f'Scope.ShadercUnwindRuntime: string = {runtime["libgcc_eh.a"].resolve().as_posix()}',
                ])
                library.write_bytes(b'corrupted cache')
                scope_shaderc.link_options(root, False)
                self.assertEqual(library.read_bytes(), contents)

    def test_verifies_windows_archive_and_selects_static_runtime(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            vendor = root / 'apps/modules/swagscope/datas/shaderc'
            vendor.mkdir(parents=True)
            manifest = {'windows-x64': {'file': 'scope_shaderc.lib', 'sha256': 'wrong'}}
            (vendor / 'archives.json').write_text(json.dumps(manifest), encoding='utf-8')
            with zipfile.ZipFile(vendor / 'windows-x64.zip', 'w') as archive:
                archive.writestr('scope_shaderc.lib', b'bad archive')
            with self.assertRaisesRegex(ValueError, 'Invalid bundled Shaderc'):
                scope_shaderc.link_options(root, True)

            valid = hashlib.sha256(b'bad archive').hexdigest()
            manifest['windows-x64']['sha256'] = valid
            (vendor / 'archives.json').write_text(json.dumps(manifest), encoding='utf-8')
            library = root / 'apps/.output/shaderc/windows-x64' / valid / 'scope_shaderc.lib'
            self.assertEqual(scope_shaderc.link_options(root, True), [
                '--tag', f'Scope.ShadercAdapter: string = {library.resolve().as_posix()}',
                '--tag', 'Swag.StaticWindowsRuntime: string = swagscope',
            ])
