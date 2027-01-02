#!/usr/bin/env python3
"""Import complete per-program traces and refresh the separate incremental report sections."""

import argparse
import hashlib
import html
import json
from datetime import datetime, timezone
from pathlib import Path

import run
import sample_trace

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[1]
DATABASE = HERE / 'reports/updates.json'
RESULTS = HERE / 'reports/results.md'
HTML = HERE / 'reports/swag-75.html'
PAGE = ROOT / 'reference/modules/web/src/performance.md'
START = '<!-- incremental-codegen:start -->'
END = '<!-- incremental-codegen:end -->'
PUBLIC_DATABASE = 'https://github.com/swag-lang/swc/blob/master/bench/codegen-benchmark/reports/updates.json'
TAGS = ('swag', 'safe', *run.TOOLS)
TOOL_NAMES = ('swc', 'gcc', 'clang', 'rustc', 'go')


def _required_command(value, name):
    if not isinstance(value, dict) or value.get('returncode') != 0 or not value.get('stdout', '').strip():
        raise ValueError(f'missing {name}')
    return value['stdout'].strip()


def records_from_trace(trace):
    """Accept only complete, clean runs with every configured reference and verified output."""
    if trace.get('format') != 1 or trace.get('status') != 'complete' or trace.get('mode') != 'code':
        raise ValueError('expected a completed code-only trace')
    if trace.get('missing_tools') != [] or trace.get('all_references_available') is not True:
        raise ValueError('a reference compiler is missing')
    revision = _required_command(trace.get('revision'), 'revision')
    if len(revision) != 40 or any(c not in '0123456789abcdef' for c in revision):
        raise ValueError('invalid revision')
    tree = trace.get('working_tree', {})
    if tree.get('returncode') != 0 or tree.get('stdout', '').strip():
        raise ValueError('the measured checkout was not clean')
    timestamp = trace.get('started_utc')
    try:
        parsed = datetime.fromisoformat(timestamp)
        if parsed.tzinfo is None:
            raise ValueError('timezone required')
    except (TypeError, ValueError):
        raise ValueError('invalid measurement date') from None
    timestamp = parsed.astimezone(timezone.utc).isoformat()
    if not trace.get('platform') or not trace.get('cpu_model') or trace.get('requested_cpu') is None:
        raise ValueError('missing host or CPU provenance')
    if not trace.get('taskset') or trace['requested_cpu'] not in (trace.get('affinity') or []):
        raise ValueError('the requested CPU could not be pinned')
    overrides = trace.get('compiler_overrides')
    if not isinstance(overrides, dict) or set(overrides) != set(sample_trace.COMPILER_OVERRIDES) or any(overrides.values()):
        raise ValueError('compiler environment overrides are present or unrecorded')
    threads = trace.get('thread_settings')
    if not isinstance(threads, dict) or set(threads) != set(sample_trace.THREAD_SETTINGS) or any(
        value is not None and (not isinstance(value, str) or not value.isdecimal()) for value in threads.values()
    ):
        raise ValueError('thread settings are missing or invalid')
    if not isinstance(trace.get('runs'), int) or trace['runs'] < 1:
        raise ValueError('missing execution count')
    if not isinstance(trace.get('build_options'), dict) or any(t not in trace['build_options'] for t in TAGS):
        raise ValueError('missing build configuration')
    if not isinstance(trace.get('runner_files'), dict) or not all(trace['runner_files'].values()):
        raise ValueError('missing runner hashes')
    tools = {}
    for name in TOOL_NAMES:
        tool = trace.get('tools', {}).get(name, {})
        if not tool.get('sha256'):
            raise ValueError(f'missing {name} executable hash')
        tools[name] = {'version': _required_command(tool.get('version'), f'{name} version'), 'sha256': tool['sha256']}
    kernels = trace.get('kernels')
    if not isinstance(kernels, list) or not kernels or len(kernels) != len(set(kernels)) or any(k not in run.KERNELS for k in kernels):
        raise ValueError('invalid program list')
    events = trace.get('events')
    if not isinstance(events, list):
        raise ValueError('missing observations')
    result = []
    for kernel in kernels:
        builds = {}
        warmups = {}
        samples = {tag: [] for tag in TAGS}
        expected = None
        for event in events:
            if event.get('kernel') != kernel:
                continue
            tag = event.get('tag')
            kind = event.get('kind')
            if tag not in TAGS:
                continue
            if kind == 'build':
                if tag in builds or event.get('success') is not True or not event.get('source_sha256') or not event.get('executable_sha256'):
                    raise ValueError(f'{kernel}: invalid {tag} build')
                builds[tag] = {key: event[key] for key in ('source_sha256', 'executable_sha256')}
            elif kind in ('warmup', 'execution'):
                seconds = event.get('elapsed_seconds')
                output = event.get('stdout', '').split()
                if event.get('returncode') != 0 or event.get('error') or not output or not isinstance(seconds, (int, float)) or not 0 < seconds < float('inf'):
                    raise ValueError(f'{kernel}: invalid {tag} {kind}')
                if expected is None:
                    expected = output
                elif output != expected:
                    raise ValueError(f'{kernel}: outputs differ')
                sample = {'seconds': seconds, 'stdout': event['stdout'], 'stderr': event.get('stderr', '')}
                if kind == 'warmup':
                    if tag in warmups or event.get('run') != -1:
                        raise ValueError(f'{kernel}: invalid {tag} warmup')
                    warmups[tag] = sample
                else:
                    if event.get('run') != len(samples[tag]):
                        raise ValueError(f'{kernel}: invalid {tag} sample order')
                    samples[tag].append(sample)
        if set(builds) != set(TAGS) or set(warmups) != set(TAGS) or any(len(samples[tag]) != trace['runs'] for tag in TAGS):
            raise ValueError(f'{kernel}: incomplete builds or samples')
        record = {
            'program': kernel, 'revision': revision, 'measured_utc': timestamp,
            'platform': trace['platform'], 'cpu_model': trace['cpu_model'],
            'cpu_quota': trace.get('cpu_quota'), 'memory_limit': trace.get('memory_limit'),
            'thread_settings': threads, 'compiler_overrides': overrides,
            'affinity': trace.get('affinity'), 'cpu': trace['requested_cpu'], 'runs': trace['runs'],
            'tools': tools, 'build_options': trace['build_options'], 'runner_files': trace['runner_files'],
            'builds': builds, 'warmups': warmups, 'samples': samples,
        }
        encoded = json.dumps(record, sort_keys=True, separators=(',', ':'), ensure_ascii=True).encode()
        record['id'] = hashlib.sha256(encoded).hexdigest()
        result.append(record)
    return result


def merge_records(database, incoming):
    if database.get('format') != 1 or not isinstance(database.get('measurements'), list):
        raise ValueError('unsupported measurements database')
    existing = {item['id'] for item in database['measurements']}
    for record in incoming:
        if record['id'] not in existing:
            database['measurements'].append(record)
            existing.add(record['id'])
    return database


def latest_records(database):
    latest = {}
    for record in database['measurements']:
        old = latest.get(record['program'])
        if old is None or (record['measured_utc'], record['id']) > (old['measured_utc'], old['id']):
            latest[record['program']] = record
    return [latest[name] for name in sorted(latest)]


def cells(record):
    times = {tag: min(s['seconds'] for s in samples) * 1000 for tag, samples in record['samples'].items()}
    fastest = min((tag for tag in record['samples'] if tag not in ('swag', 'safe')), key=times.get)
    versions = '; '.join(f"{name}: {record['tools'][name]['version'].splitlines()[0]}" for name in TOOL_NAMES)
    return (record['program'], f"{times['swag']:.3f}", f"{times['safe']:.3f}",
            fastest, f'{times[fastest]:.3f}', f"{times['swag'] / times[fastest]:.3f}",
            f"{times['safe'] / times['swag']:.3f}", record['revision'][:12],
            record['measured_utc'], f"{record['platform']} / {record['cpu_model']} / CPU {record['cpu']}", versions,
            record['id'][:12])


HEADERS = ('Program', 'Release ms', 'Safe ms', 'Fastest reference', 'Reference ms',
           'Release / reference', 'Safe / release', 'Revision', 'UTC', 'Host / CPU', 'Tools', 'Record')
NOTE = ('Each program update is a separate, complete comparison, with its own revision, host and tools. '
        'It does not replace the historical complete run or its aggregates. Times are the best of the recorded runs '
        'after an excluded warmup; close ratios need repeated measurements. Full configuration, hashes, outputs '
        'and all warmup and timing samples are kept in the measurement database. Do not compare programs across runs.')


def markdown_section(database, link):
    records = latest_records(database)
    rows = ['## Individual program updates', '', f'{NOTE} [Measurement database]({link}).', '']
    if not records:
        return '\n'.join(rows + ['No individual updates have been imported yet.'])
    for record in records:
        name, release, safe, fastest, reference, relative, safety, revision, date, host, tools, identity = cells(record)
        rows.extend([f'**{name}**', '',
                     f'Release: {release} ms; safe: {safe} ms; fastest reference: {fastest}, {reference} ms. '
                     f'Release / reference: {relative}; safe / release: {safety}.', '',
                     f'Revision `{revision}`; {date}; {host}; {tools}; record `{identity}`.', ''])
    rows.pop()
    return '\n'.join(rows)


def html_section(database):
    records = latest_records(database)
    rows = [START, '<details><summary>Individual program updates</summary>',
            '<p>' + html.escape(NOTE) + ' <a href="' + PUBLIC_DATABASE + '">Measurement database</a>.</p>']
    if not records:
        return '\n'.join(rows + ['<p>No individual updates have been imported yet.</p></details>', END])
    rows.append('<section><table><thead><tr>' + ''.join('<th>' + html.escape(h) + '</th>' for h in HEADERS[:7]) + '</tr></thead><tbody>')
    for record in records:
        rows.append('<tr>' + ''.join('<td>' + html.escape(str(x)) + '</td>' for x in cells(record)[:7]) + '</tr>')
    rows.extend(['</tbody></table></section>', '<p>Provenance for each row:</p>', '<ul>'])
    for record in records:
        name, _, _, _, _, _, _, revision, date, host, tools, identity = cells(record)
        details = f'{name}: revision {revision}; {date}; {host}; {tools}; record {identity}.'
        rows.append('<li>' + html.escape(details) + '</li>')
    rows.extend(['</ul></details>', END])
    return '\n'.join(rows)


def replace_section(original, section, before=None):
    start, end = original.find(START), original.find(END)
    if (start < 0) != (end < 0) or start >= 0 and end < start:
        raise ValueError('invalid incremental section markers')
    if start >= 0:
        return original[:start] + section + original[end + len(END):]
    if before:
        if original.count(before) != 1:
            raise ValueError('missing report insertion point')
        return original.replace(before, section + '\n' + before, 1)
    return original.rstrip() + '\n\n' + section + '\n'


def replace_markdown_section(original, section):
    """Replace this heading's section, preserving both the historical report and later headings."""
    heading = '## Individual program updates'
    lines = original.splitlines(keepends=True)
    matches = [i for i, line in enumerate(lines) if line.rstrip('\r\n') == heading]
    if len(matches) > 1:
        raise ValueError('duplicate individual update sections')
    if not matches:
        return original.rstrip() + '\n\n' + section + '\n'
    start = matches[0]
    end = next((i for i in range(start + 1, len(lines)) if lines[i].startswith('## ')), len(lines))
    return ''.join(lines[:start]) + section + ('\n' if end == len(lines) else '\n\n') + ''.join(lines[end:])


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('samples', nargs='+', type=Path, help='completed --only code --samples traces')
    args = parser.parse_args()
    incoming = []
    for path in args.samples:
        incoming.extend(records_from_trace(json.loads(path.read_text(encoding='utf-8'))))
    database = json.loads(DATABASE.read_text(encoding='utf-8')) if DATABASE.exists() else {'format': 1, 'measurements': []}
    merge_records(database, incoming)
    outputs = {
        DATABASE: json.dumps(database, indent=2, ensure_ascii=True) + '\n',
        RESULTS: replace_markdown_section(RESULTS.read_text(encoding='utf-8'), markdown_section(database, 'updates.json')),
        HTML: replace_section(HTML.read_text(encoding='utf-8'), html_section(database), '</main>'),
        PAGE: replace_markdown_section(PAGE.read_text(encoding='utf-8'), markdown_section(database, PUBLIC_DATABASE)),
    }
    for path, content in outputs.items():
        path.write_text(content, encoding='utf-8')
    print(f'Imported {len(incoming)} program records; {len(database["measurements"])} retained.')


if __name__ == '__main__':
    main()
