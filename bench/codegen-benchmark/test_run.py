"""Tests for the benchmark runner's tool selection."""

import subprocess
import unittest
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


if __name__ == '__main__':
    unittest.main()
