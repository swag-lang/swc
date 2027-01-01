"""Tests for the benchmark runner."""

import subprocess
import unittest
from types import SimpleNamespace
from unittest.mock import patch

import run


class AvailableToolsTests(unittest.TestCase):
    @patch.object(run.shutil, 'which', side_effect=lambda name: '/tools/' + name)
    @patch.object(run.subprocess, 'run')
    def test_selects_go_compiler(self, invoke, _which):
        invoke.return_value = subprocess.CompletedProcess([], 0, 'go version go1.24.0 linux/amd64\n', '')
        self.assertIn('go', run.available_tools())
        invoke.assert_called_once_with(['/tools/go', 'version'], capture_output=True, text=True, check=False)

    @patch.object(run.shutil, 'which', side_effect=lambda name: '/tools/' + name)
    @patch.object(run.subprocess, 'run')
    def test_skips_unrelated_go(self, invoke, _which):
        invoke.return_value = subprocess.CompletedProcess([], 1, '', 'Go: Unknown option: version\n')
        self.assertNotIn('go', run.available_tools())
        invoke.return_value = subprocess.CompletedProcess([], 0, 'another program\n', '')
        self.assertNotIn('go', run.available_tools())


class MeasureTests(unittest.TestCase):
    @patch.object(run.subprocess, 'run')
    def test_rejects_failed_run(self, invoke):
        invoke.return_value = subprocess.CompletedProcess(['a'], 1, '42\n', 'crashed')
        with self.assertRaisesRegex(RuntimeError, 'swag.*exit 1'):
            run.measure({'swag': 'a'}, 1, None)

    @patch.object(run.subprocess, 'run')
    def test_rejects_inconsistent_output(self, invoke):
        invoke.side_effect = [subprocess.CompletedProcess(['a'], 0, '42\n', ''),
                              subprocess.CompletedProcess(['b'], 0, '43\n', '')]
        with self.assertRaisesRegex(RuntimeError, 'gcc-O2.*output'):
            run.measure({'swag': 'a', 'gcc-O2': 'b'}, 1, None)

    @patch.object(run.subprocess, 'run')
    def test_rejects_output_that_changes_between_runs(self, invoke):
        invoke.side_effect = [subprocess.CompletedProcess(['a'], 0, '42\n', ''),
                              subprocess.CompletedProcess(['a'], 0, '43\n', '')]
        with self.assertRaisesRegex(RuntimeError, 'swag.*output'):
            run.measure({'swag': 'a'}, 2, None)

    @patch.object(run.subprocess, 'run')
    def test_accepts_matching_output(self, invoke):
        invoke.side_effect = [subprocess.CompletedProcess(['a'], 0, '42\n', ''),
                              subprocess.CompletedProcess(['b'], 0, '42\n', '')]
        timings, outputs = run.measure({'swag': 'a', 'gcc-O2': 'b'}, 1, None)
        self.assertEqual(set(timings), {'swag', 'gcc-O2'})
        self.assertEqual(outputs, {'swag': '42', 'gcc-O2': '42'})

    @patch.object(run.subprocess, 'run')
    def test_rejects_empty_output(self, invoke):
        invoke.return_value = subprocess.CompletedProcess(['a'], 0, '', '')
        with self.assertRaisesRegex(RuntimeError, 'swag.*no output'):
            run.measure({'swag': 'a'}, 1, None)

    @patch.object(run, 'available_tools', return_value=[])
    @patch.object(run, 'build', side_effect=['a', None])
    def test_rejects_missing_build(self, _build, _available):
        args = SimpleNamespace(kernels='one', runs=1, cpu=None)
        with self.assertRaisesRegex(RuntimeError, 'one.*release-safe'):
            run.run_kernels(args, 'swc', {})


if __name__ == '__main__':
    unittest.main()
