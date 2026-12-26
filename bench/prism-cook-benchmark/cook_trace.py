"""Validate the required deferred-mesh execution proof from a Prism Release probe."""

import argparse
import json
import math
from pathlib import Path

COOK_STAGES = ('import', 'decode', 'partition', 'simplify', 'encode', 'writes')
FALLBACKS = {'direct_mesh_buffers', 'classic_lod_only'}


def require(condition, message):
    if not condition:
        raise ValueError(message)


def finite_time(value):
    return type(value) in (float, int) and math.isfinite(value) and value >= 0


def check_trace(trace, pass_name, cache_dir, source_digest, triangles, threads):
    require(trace.get('configuration') == 'Release', 'probe must run a Release build')
    require(trace.get('pass') == pass_name, f'expected {pass_name} pass')
    require(trace.get('geometry_sha256') == source_digest and trace.get('input_triangles') == triangles,
            'probe imported a different mesh')
    require(trace.get('threads') == threads, 'probe used a different thread count')
    require(trace.get('cache_dir') and Path(trace['cache_dir']).resolve() == cache_dir.resolve(),
            'probe used a cache outside its isolated run')
    events = trace['events']
    require(not FALLBACKS.intersection(events), 'probe reached a direct-buffer or classic-LOD-only fallback')
    require(events.count('hierarchy_published') == 1 and events.count('jobs_drained') == 1,
            'probe must observe job completion and publish a hierarchy exactly once')
    require(events[-1] == 'observation_complete', 'probe terminated before observing the hierarchy')
    require(trace['stages'].keys() >= {'import'}, 'missing import timing')
    for scope in [trace, *trace['stages'].values()]:
        require(all(finite_time(scope.get(key)) for key in ('wall_s', 'cpu_s')), 'invalid wall or CPU timing')
    require(type(trace.get('peak_rss_kib')) is int and trace['peak_rss_kib'] > 0, 'missing peak process RSS')
    hierarchy = trace['hierarchy']
    for key in ('clusters', 'groups', 'pages', 'depth'):
        require(type(hierarchy.get(key)) is int and hierarchy[key] > 0, f'invalid hierarchy {key}')
    cuts = hierarchy['cut_triangles']
    require(len(cuts) >= 2 and max(cuts) == triangles and len(set(cuts)) > 1 and min(cuts) > 0,
            'missing distinct hierarchy cuts including the source triangle count')
    digest = hierarchy['sha256']
    require(len(digest) == 64 and all(char in '0123456789abcdef' for char in digest),
            'missing hierarchy SHA-256')
    if pass_name == 'cold':
        ordered = ('ImportOptions.deferMeshBuffers=true', 'cache_miss', 'MeshPageCook.supports=true',
                   'MeshPageCook.build.begin', 'MeshPageCook.build.end', 'hierarchy_published')
        require(all(events.count(event) == 1 for event in ordered), 'cold pass did not prove the deferred cook path')
        order = [events.index(event) for event in ordered]
        require(order == sorted(order), 'invalid cold cook event order')
        require('cache_hit' not in events, 'cold pass reused an existing cache entry')
        require(trace['stages'].keys() >= set(COOK_STAGES), 'cold pass is missing cook stage timings')
    elif pass_name == 'warm':
        require(events.count('cache_hit') == 1 and 'cache_miss' not in events, 'warm pass did not observe a cache hit')
        require(events.index('cache_hit') < events.index('hierarchy_published'), 'warm cache hit followed publication')
        require(not any(event.startswith('MeshPageCook.build.') for event in events), 'warm pass rebuilt the hierarchy')
    else:
        raise ValueError(f'unknown pass {pass_name}')
    return hierarchy


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('trace', type=Path)
    parser.add_argument('cache', type=Path)
    parser.add_argument('source_stats', type=Path)
    parser.add_argument('--pass', dest='pass_name', required=True, choices=('cold', 'warm'))
    parser.add_argument('--threads', required=True, type=int)
    args = parser.parse_args()
    source = json.loads(args.source_stats.read_text(encoding='utf-8'))
    trace = json.loads(args.trace.read_text(encoding='utf-8'))
    hierarchy = check_trace(trace, args.pass_name, args.cache, source['geometry_sha256'], source['triangles'], args.threads)
    print(json.dumps(hierarchy))


if __name__ == '__main__':
    main()
