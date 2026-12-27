#!/usr/bin/env python3
"""Build the Release Prism benchmark test in an external Linux test tree."""

import argparse
import os
import json
from pathlib import Path
import shutil
import subprocess
import sys

HERE = Path(__file__).resolve().parent

CLOCK = '''#global internal

using Core, Linux

struct CookBenchClock
{
    wall: s64
    cpu:  s64
}

impl CookBenchClock
{
    func read()->CookBenchClock
    {
        var wall, cpu: Linux.timespec
        Swag.require(Linux.clock_gettime(Linux.CLOCK_MONOTONIC, ref wall) == 0)
        Swag.require(Linux.clock_gettime(Linux.CLOCK_PROCESS_CPUTIME_ID, ref cpu) == 0)
        return {wall.tv_sec * 1_000_000_000 + wall.tv_nsec, cpu.tv_sec * 1_000_000_000 + cpu.tv_nsec}
    }

    mtd const report(name: string)
    {
        let now = read()
        Console.println(Format.toString("PRISM_BENCH stage % % %", name, now.wall - .wall, now.cpu - .cpu))
    }
}

func cookBenchEvent(name: string) => Console.println(Format.toString("PRISM_BENCH event %", name))
'''


def replace_once(path, replacements):
    text = path.read_text(encoding='utf-8')
    for before, after in replacements:
        if text.count(before) != 1:
            raise ValueError(f'expected one instrumentation point in {path}: {before.strip()}')
        text = text.replace(before, after)
    path.write_text(text, encoding='utf-8')


def instrument(tree):
    prism = tree / 'std/modules/prism'
    shutil.copyfile(HERE / 'prismcook.benchmark.swg', prism / 'tests/cases/functional/prismcook.benchmark.swg')
    shutil.copyfile(HERE / 'prismcook.compaction.swg', prism / 'tests/cases/functional/prismcook.compaction.swg')
    (prism / 'src/renderer/cook/cookbenchclock.swg').write_text(CLOCK, encoding='utf-8')
    time = tree / 'std/modules/linux/src/time.swg'
    replace_once(time, [('const TIMER_ABSTIME', 'const CLOCK_PROCESS_CPUTIME_ID = 2_s32\nconst TIMER_ABSTIME')])
    cook = prism / 'src/renderer/cook/meshcook.swg'
    replace_once(cook, [
        ('    let primitive = try file.decode(ranges.toSlice())',
         '    let benchDecode = CookBenchClock.read()\n    let primitive = try file.decode(ranges.toSlice())\n'
         '    benchDecode.report("decode")'),
        ('        return decodePagedMesh(context, ref primitive, cook, cache, publish)',
         '        cookBenchEvent("MeshPageCook.supports=true")\n'
         '        return decodePagedMesh(context, ref primitive, cook, cache, publish)'),
        ('    let cooked = MeshCook.cook(ref primitive, context)',
         '    cookBenchEvent("classic_lod_only")\n    let cooked = MeshCook.cook(ref primitive, context)'),
        ('    let dag     = MeshPageCook.build(primitive, head, view, context)',
         '    cookBenchEvent("MeshPageCook.build.begin")\n'
         '    let dag     = MeshPageCook.build(primitive, head, view, context)\n'
         '    cookBenchEvent("MeshPageCook.build.end")'),
    ])
    page = prism / 'src/renderer/cook/meshpagecook.swg'
    canonical = '        var canonical = canonicalPositions(primitive)'
    if canonical not in page.read_text(encoding='utf-8'):
        canonical = '        let canonical = canonicalPositions(primitive)'
    replace_once(page, [
        (canonical, '        let benchLeaves = CookBenchClock.read()\n' + canonical),
        ('        // Each pass groups the frontier',
         '        benchLeaves.report("partition")\n\n        // Each pass groups the frontier'),
        ('            let partition = groupClusters(',
         '            let benchPartition = CookBenchClock.read()\n            let partition = groupClusters('),
        ('            var results: Array!{GroupBuild}',
         '            benchPartition.report("partition")\n            let benchSimplify = CookBenchClock.read()\n'
         '            var results: Array!{GroupBuild}'),
        ('            frontier = #move next',
         '            benchSimplify.report("simplify")\n            frontier = #move next'),
        ('        return publish(clusterSlice, groups.toSlice(), members.toSlice(), head, source)',
         '        let benchEncode = CookBenchClock.read()\n'
         '        let data = publish(clusterSlice, groups.toSlice(), members.toSlice(), head, source)\n'
         '        benchEncode.report("encode")\n        return data'),
    ])
    if 'let ranges    = vertexRanges(' in page.read_text(encoding='utf-8'):
        replace_once(page, [
            ('            let partition = groupClusters(',
             '            cookBenchEvent(Format.toString("partition_ranges_%", ranges.count).toString())\n'
             '            let partition = groupClusters('),
        ])
    persistence = prism / 'src/assets/cook/persistence.swg'
    replace_once(persistence, [
        ('        var bytes  = writer.finishReserved',
         '        let benchEncode = Prism.CookBenchClock.read()\n        var bytes  = writer.finishReserved'),
        ('        if bytes.isEmpty()',
         '        benchEncode.report("encode")\n        if bytes.isEmpty()'),
        ('            job.publication.complete(cache.putLocal(job.name.toString(), job.bytes.toSlice()))',
         '            let benchWrite = Prism.CookBenchClock.read()\n'
         '            job.publication.complete(cache.putLocal(job.name.toString(), job.bytes.toSlice()))'),
        ('            cache.putShared(job.name.toString(), job.bytes.toSlice(), true)',
         '            cache.putShared(job.name.toString(), job.bytes.toSlice(), true)\n'
         '            benchWrite.report("writes")'),
    ])
    replace_once(cook, [
        ('        var writer = .packWriter(cooked, dag)\n        if not context.isCancelled()',
         '        let benchPrepare = CookBenchClock.read()\n        var writer = .packWriter(cooked, dag)\n'
         '        benchPrepare.report("pack_prepare")\n        if not context.isCancelled()'),
    ])
    levels = prism / 'src/renderer/cook/clusterlevel.swg'
    replace_once(levels, [
        ('            // Validate generated pages even when no initial cut decodes them.',
         '            let benchValidate = CookBenchClock.read()\n'
         '            // Validate generated pages even when no initial cut decodes them.'),
        ('                layout = page.layout & Streams\n            }',
         '                layout = page.layout & Streams\n            }\n'
         '            benchValidate.report("page_validation")'),
    ])
    replace_once(page, [
        ('        let grid = ClusterGrid.of(deref source, finest)',
         '        let benchGrid = CookBenchClock.read()\n        let grid = ClusterGrid.of(deref source, finest)\n'
         '        benchGrid.report("position_grid")'),
    ])
    streaming = prism / 'src/renderer/streaming/meshstreaming.swg'
    replace_once(streaming, [
        ('        streamed.wholeCooking = cooking',
         '        if not cooking\n        {\n            cookBenchEvent("direct_mesh_buffers")\n        }\n\n'
         '        streamed.wholeCooking = cooking'),
        ('        if lookup.isHit()\n',
         '        if not streamed.reopen\n        {\n'
         '            cookBenchEvent(lookup.isHit() ? "cache_hit" : "cache_miss")\n'
         '        }\n\n        if lookup.isHit()\n'),
    ])


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('compiler', type=Path)
    parser.add_argument('output', type=Path)
    parser.add_argument('--repo', type=Path, default=HERE.parent.parent)
    parser.add_argument('--test-file', action='append', default=[], help='also validate a focused Prism test file')
    args = parser.parse_args()
    compiler, output, repo = (p.resolve() for p in (args.compiler, args.output, args.repo))
    env = dict(os.environ, PYTHONDONTWRITEBYTECODE='1')
    subprocess.run([sys.executable, str(repo / 'tools/tool.py'), 'linux-tests', 'std', '--build-cfg', 'release',
                    '--module', 'prism', '--test-file', 'prismcook.benchmark.swg', '--execution', 'native',
                    '--dry-run', '--compiler', str(compiler), '--output-dir', str(output)], cwd=repo, env=env, check=True)
    instrument(output / 'tree')
    env.update(TMPDIR=str(output / 'temp'), SWAG_PATH=str(output / 'tree'), PRISM_COOK_BENCH_SOURCE='', PRISM_ADAPTIVE_DIRECTORY='')
    stage, = json.loads((output / 'plan.json').read_text(encoding='utf-8'))
    tests = [argument for path in args.test_file for argument in ('--test-file', path)]
    subprocess.run([*stage['command'], '--test-file', 'prismcook.compaction.swg', *tests], cwd=output, env=env, check=True)


if __name__ == '__main__':
    main()
