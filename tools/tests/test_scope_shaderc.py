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
            (vendor / 'linux-link.rsp').touch()
            with patch.object(scope_shaderc.shutil, 'which', return_value='/usr/bin/c++'):
                options = scope_shaderc.link_options(root, False)
                library = root / 'apps/.output/shaderc/linux-x64' / sha / 'scope_shaderc.a'
                self.assertEqual(library.read_bytes(), contents)
                self.assertIn(library.resolve().as_posix(), options[3])
                library.write_bytes(b'corrupted cache')
                scope_shaderc.link_options(root, False)
                self.assertEqual(library.read_bytes(), contents)

    def test_rejects_an_archive_with_the_wrong_hash(self):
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
