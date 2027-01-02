"""Checks provenance and isolation of incremental code-generation measurements."""

import copy
import json
import sys
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

import update_results as update
import sample_trace


def trace(program='nbody', revision='a' * 40, date='2027-01-02T00:00:00+00:00'):
    tools = {name: {'sha256': name, 'version': {'returncode': 0, 'stdout': name + ' version\n'}}
             for name in update.TOOL_NAMES}
    events = []
    for tag in update.TAGS:
        events.append({'kind': 'build', 'kernel': program, 'tag': tag, 'success': True,
                       'source_sha256': 'source-' + tag, 'executable_sha256': 'binary-' + tag})
    for tag in update.TAGS:
        events.append({'kind': 'warmup', 'kernel': program, 'tag': tag, 'run': -1,
                       'returncode': 0, 'elapsed_seconds': 0.1, 'stdout': '42\n', 'stderr': ''})
    for turn in range(2):
        for tag in update.TAGS if turn % 2 == 0 else update.TAGS[::-1]:
            events.append({'kind': 'execution', 'kernel': program, 'tag': tag, 'run': turn,
                           'returncode': 0, 'elapsed_seconds': 1 + turn, 'stdout': '42\n', 'stderr': ''})
    return {'format': 1, 'status': 'complete', 'mode': 'code', 'revision': {'returncode': 0, 'stdout': revision},
            'working_tree': {'returncode': 0, 'stdout': ''}, 'missing_tools': [], 'all_references_available': True,
            'started_utc': date, 'platform': 'Linux test', 'cpu_model': 'test CPU', 'requested_cpu': 2,
            'thread_settings': {name: None for name in sample_trace.THREAD_SETTINGS},
            'compiler_overrides': {name: False for name in sample_trace.COMPILER_OVERRIDES},
            'affinity': [2], 'taskset': '/usr/bin/taskset', 'runs': 2, 'tools': tools, 'runner_files': {'run.py': 'hash'},
            'build_options': {tag: ['options'] for tag in update.TAGS}, 'kernels': [program], 'events': events}


class RecordsTests(unittest.TestCase):
    def test_retains_paired_samples_warmup_and_provenance(self):
        record, = update.records_from_trace(trace())
        self.assertEqual((record['revision'], record['cpu'], record['runs']), ('a' * 40, 2, 2))
        self.assertEqual(record['builds']['safe']['executable_sha256'], 'binary-safe')
        self.assertEqual(record['warmups']['swag']['stdout'], '42\n')
        self.assertEqual([s['seconds'] for s in record['samples']['swag']], [1, 2])
        self.assertEqual(update.cells(record)[1:3], ('1000.000', '1000.000'))

    def test_rejects_missing_reference_failed_or_dirty_runs(self):
        for mutation in ('missing', 'failed', 'dirty', 'config', 'host', 'unpinned', 'override'):
            source = trace()
            if mutation == 'missing':
                source['missing_tools'] = ['rustc']
            elif mutation == 'failed':
                source['status'] = 'failed'
            elif mutation == 'dirty':
                source['working_tree']['stdout'] = ' M source.swg\n'
            elif mutation == 'config':
                del source['build_options']['safe']
            elif mutation == 'host':
                source['cpu_model'] = None
            elif mutation == 'unpinned':
                source['taskset'] = None
            else:
                source['compiler_overrides']['GOFLAGS'] = True
            with self.subTest(mutation=mutation), self.assertRaises(ValueError):
                update.records_from_trace(source)

    def test_rejects_missing_warmup_partial_and_changed_output(self):
        for mutation in ('warmup', 'partial', 'output', 'order', 'build'):
            source = trace()
            if mutation == 'warmup':
                source['events'] = [e for e in source['events'] if not (e['kind'] == 'warmup' and e['tag'] == 'safe')]
            elif mutation == 'partial':
                source['events'].pop()
            elif mutation == 'output':
                source['events'][-1]['stdout'] = '43\n'
            elif mutation == 'order':
                source['events'][-1]['run'] = 7
            else:
                source['events'][0]['success'] = False
            with self.subTest(mutation=mutation), self.assertRaises(ValueError):
                update.records_from_trace(source)

    def test_history_is_append_only_and_latest_is_per_program(self):
        first, = update.records_from_trace(trace())
        later, = update.records_from_trace(trace(revision='b' * 40, date='2027-01-03T00:00:00+00:00'))
        other, = update.records_from_trace(trace(program='digits', revision='c' * 40))
        database = {'format': 1, 'measurements': []}
        update.merge_records(database, [first, later, other, copy.deepcopy(first)])
        self.assertEqual(len(database['measurements']), 3)
        self.assertEqual([(r['program'], r['revision']) for r in update.latest_records(database)],
                         [('digits', 'c' * 40), ('nbody', 'b' * 40)])
        self.assertEqual(database['measurements'][0], first)

    def test_sections_keep_existing_report_and_escape_html(self):
        record, = update.records_from_trace(trace())
        record['cpu_model'] = 'CPU <test>'
        database = {'format': 1, 'measurements': [record]}
        section = update.markdown_section(database, 'updates.json')
        self.assertIn('**nbody**', section)
        self.assertIn('Release / reference:', section)
        self.assertIn('CPU <test>', section)
        self.assertNotIn('| Program |', section)
        old = 'historic complete run\n'
        rendered = update.replace_markdown_section(old, section)
        self.assertTrue(rendered.startswith(old))
        self.assertEqual(update.replace_markdown_section(rendered, section), rendered)
        later = rendered + '\n## Later section\n\nKept.\n'
        self.assertIn('## Later section\n\nKept.', update.replace_markdown_section(later, section))
        self.assertIn('CPU &lt;test&gt;', update.html_section(database))
        with self.assertRaises(ValueError):
            update.replace_section('bad ' + update.START, section)

    def test_import_updates_each_report_and_keeps_history(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            database, results, page, report = (root / name for name in ('updates.json', 'results.md', 'page.md', 'report.html'))
            results.write_text('historical results\n')
            page.write_text('historical page\n')
            report.write_text('<main>historical report</main>')
            source = root / 'trace.json'
            source.write_text(json.dumps(trace()))
            with patch.object(update, 'DATABASE', database), patch.object(update, 'RESULTS', results), \
                 patch.object(update, 'PAGE', page), patch.object(update, 'HTML', report), \
                 patch.object(sys, 'argv', ['update_results.py', str(source)]):
                update.main()
                before = [p.read_text() for p in (database, results, page, report)]
                update.main()
                self.assertEqual(before, [p.read_text() for p in (database, results, page, report)])
            self.assertEqual(len(json.loads(database.read_text())['measurements']), 1)
            self.assertIn('historical results', results.read_text())
            self.assertIn('historical page', page.read_text())
            self.assertIn('historical report', report.read_text())
            self.assertIn('nbody', report.read_text())


if __name__ == '__main__':
    unittest.main()
