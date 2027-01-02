"""Tests for the benchmark runner."""

import subprocess
import json
import tempfile
import sys
import unittest
from pathlib import Path
from types import SimpleNamespace
from unittest.mock import patch

import compile_time
import run
import sample_trace


class AvailableToolsTests(unittest.TestCase):
    @patch.object(compile_time.shutil, 'which', return_value='/tools/go')
    @patch.object(compile_time.subprocess, 'run')
    def test_compile_benchmark_skips_unrelated_go(self, invoke, _which):
        invoke.return_value = subprocess.CompletedProcess([], 0, 'not a Go compiler\n', '')
        self.assertFalse(compile_time.is_go_compiler())
        invoke.return_value = subprocess.CompletedProcess([], 0, 'go version go1.24 linux/amd64\n', '')
        self.assertTrue(compile_time.is_go_compiler())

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
    @patch.object(run.time, 'perf_counter', side_effect=range(12))
    @patch.object(run.subprocess, 'run')
    def test_trace_keeps_each_sample_in_execution_order(self, invoke, _clock):
        invoke.return_value = subprocess.CompletedProcess([], 0, '42\n', '')
        events = []
        trace = SimpleNamespace(record=lambda **event: events.append(event) or event)
        timings, _ = run.measure({'swag': 'a', 'gcc-O2': 'b'}, 2, None, trace, 'case')
        self.assertEqual([(e['kind'], e['tag'], e['run']) for e in events],
                         [('warmup', 'swag', -1), ('warmup', 'gcc-O2', -1),
                          ('execution', 'swag', 0), ('execution', 'gcc-O2', 0),
                          ('execution', 'gcc-O2', 1), ('execution', 'swag', 1)])
        self.assertTrue(all(e['kernel'] == 'case' and e['elapsed_seconds'] == 1 for e in events))
        self.assertEqual(timings, {'swag': 1000, 'gcc-O2': 1000})

    @patch.object(run.time, 'perf_counter', side_effect=[0, 0.1, 0.1, 2.1])
    @patch.object(run.subprocess, 'run')
    def test_warmup_does_not_count_toward_minimum(self, invoke, _clock):
        invoke.return_value = subprocess.CompletedProcess([], 0, '42\n', '')
        timings, _ = run.measure({'swag': 'a'}, 1, None)
        self.assertAlmostEqual(timings['swag'], 2000)

    @patch.object(run.subprocess, 'run')
    def test_trace_keeps_failed_execution(self, invoke):
        invoke.side_effect = [subprocess.CompletedProcess([], 0, '42\n', ''),
                              subprocess.CompletedProcess([], 2, '', 'failed')]
        events = []
        trace = SimpleNamespace(record=lambda **event: events.append(event) or event)
        with self.assertRaises(RuntimeError):
            run.measure({'swag': 'a'}, 1, None, trace, 'case')
        self.assertEqual(events[0]['kind'], 'warmup')
        self.assertEqual(events[1]['kind'], 'execution')
        self.assertEqual(events[1]['returncode'], 2)
        self.assertEqual(events[1]['stderr'], 'failed')

    @patch.object(run.subprocess, 'run')
    def test_trace_keeps_and_rejects_failed_warmup(self, invoke):
        invoke.return_value = subprocess.CompletedProcess([], 1, '', 'warmup failed')
        events = []
        trace = SimpleNamespace(record=lambda **event: events.append(event) or event)
        with self.assertRaises(RuntimeError):
            run.measure({'swag': 'a'}, 1, None, trace, 'case')
        self.assertEqual((events[0]['kind'], events[0]['stderr']), ('warmup', 'warmup failed'))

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
                              subprocess.CompletedProcess(['b'], 0, '42\n', ''),
                              subprocess.CompletedProcess(['a'], 0, '42\n', ''),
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
        with self.assertRaisesRegex(RuntimeError, 'one.*safe'):
            run.run_kernels(args, 'swc', {})

    @patch.object(run, 'available_tools', return_value=[])
    @patch.object(run, 'build', side_effect=['a', OSError('cannot start')])
    def test_trace_keeps_successful_build_before_later_failure(self, _build, _available):
        args = SimpleNamespace(kernels='one', runs=1, cpu=None)
        events = []
        trace = SimpleNamespace(record=lambda **event: events.append(event), hash_file=lambda _: 'hash')
        with self.assertRaises(OSError):
            run.run_kernels(args, 'swc', {}, trace)
        self.assertEqual([(e['kind'], e.get('tag')) for e in events],
                         [('available', None), ('build', 'swag'), ('build_error', 'safe')])


class TraceTests(unittest.TestCase):
    @patch.object(run, 'run_kernels', side_effect=RuntimeError('kernel failed'))
    def test_runner_writes_trace_when_a_kernel_fails(self, _kernels):
        with tempfile.TemporaryDirectory() as temp:
            path = Path(temp) / 'failure.json'
            with patch.object(sys, 'argv', ['run.py', '--only', 'code', '--samples', str(path)]):
                with self.assertRaisesRegex(RuntimeError, 'kernel failed'):
                    run.main()
            data = json.loads(path.read_text())
            self.assertEqual(data['status'], 'failed')
            self.assertEqual(data['error'], 'kernel failed')

    def test_input_hash_distinguishes_changed_sources(self):
        with tempfile.TemporaryDirectory() as temp:
            path = Path(temp) / 'gen.c'
            path.write_text('first')
            trace = object.__new__(sample_trace.SampleTrace)
            first = trace.inputs(temp, ['cc', 'gen.c'])
            path.write_text('second')
            second = trace.inputs(temp, ['cc', 'gen.c'])
            self.assertEqual(len(first), 1)
            self.assertNotEqual(first[0]['sha256'], second[0]['sha256'])

    def test_writes_a_failed_trace_without_overwriting(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp) / 'checkout'
            root.mkdir()
            path = Path(temp) / 'samples.json'
            trace = sample_trace.SampleTrace(path, root, '/missing/swc', (), ['one'], 2, None, 'code')
            trace.record(kind='execution', tag='swag')
            trace.close(RuntimeError('failure'))
            data = json.loads(path.read_text())
            self.assertEqual(data['status'], 'failed')
            self.assertEqual(data['events'][0]['sequence'], 0)
            self.assertEqual(data['error'], 'failure')
            with self.assertRaises(FileExistsError):
                sample_trace.SampleTrace(path, root, '/missing/swc', (), [], 1, None, 'code')
            with self.assertRaises(ValueError):
                sample_trace.SampleTrace(root / 'samples.json', root, '/missing/swc', (), [], 1, None, 'code')

    @patch.object(compile_time.time, 'perf_counter', side_effect=[2, 5])
    @patch.object(compile_time.subprocess, 'run')
    def test_compilation_trace_records_failure(self, invoke, _clock):
        invoke.return_value = subprocess.CompletedProcess([], 1, '', 'bad compiler')
        events = []
        trace = SimpleNamespace(record=lambda **event: events.append(event), inputs=lambda *_: [])
        with self.assertRaises(SystemExit):
            compile_time.run(['cc'], '/tmp', {}, trace, 'case', 2)
        self.assertEqual((events[0]['label'], events[0]['run'], events[0]['elapsed_seconds']), ('case', 2, 3))
        self.assertEqual(events[0]['stderr'], 'bad compiler')


if __name__ == '__main__':
    unittest.main()
