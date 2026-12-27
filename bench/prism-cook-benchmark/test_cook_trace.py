from pathlib import Path
import unittest

from cook_trace import COOK_STAGES, check_trace

CACHE = Path('/isolated-cache').resolve()
DIGEST = '1' * 64


def trace_for(pass_name):
    timing = dict(wall_s=0.1, cpu_s=0.2)
    stages = COOK_STAGES if pass_name == 'cold' else ('import',)
    events = ['ImportOptions.deferMeshBuffers=true']
    if pass_name == 'cold':
        events.extend(('cache_miss', 'MeshPageCook.supports=true', 'MeshPageCook.build.begin', 'MeshPageCook.build.end'))
    else:
        events.append('cache_hit')
    events.extend(('hierarchy_published', 'jobs_drained', 'observation_complete'))
    return dict(configuration='Release', **{'pass': pass_name}, geometry_sha256=DIGEST,
                input_triangles=100_000, threads=2, cache_dir=str(CACHE), events=events, **timing,
                stages={stage: timing.copy() for stage in stages}, peak_rss_kib=8192,
                hierarchy=dict(clusters=800, groups=300, pages=120, depth=6,
                               cut_triangles=[100_000, 30_000], sha256='3' * 64))


class ExecutionProof(unittest.TestCase):
    def test_published_cold_and_reloaded_warm(self):
        for name in ('cold', 'warm'):
            trace = trace_for(name)
            self.assertEqual(check_trace(trace, name, CACHE, DIGEST, 100_000, 2), trace['hierarchy'])

    def test_rejects_direct_buffers_classic_lod_and_cold_cache_hit(self):
        for signal in ('direct_mesh_buffers', 'classic_lod_only', 'cache_hit'):
            with self.subTest(signal=signal), self.assertRaises(ValueError):
                trace = trace_for('cold')
                trace['events'].insert(-1, signal)
                check_trace(trace, 'cold', CACHE, DIGEST, 100_000, 2)

    def test_rejects_first_frame_without_job_completion(self):
        for signal in ('MeshPageCook.build.end', 'jobs_drained', 'hierarchy_published'):
            with self.subTest(signal=signal), self.assertRaises(ValueError):
                trace = trace_for('cold')
                trace['events'].remove(signal)
                check_trace(trace, 'cold', CACHE, DIGEST, 100_000, 2)

    def test_rejects_warm_rebuild(self):
        trace = trace_for('warm')
        trace['events'].insert(3, 'MeshPageCook.build.begin')
        with self.assertRaisesRegex(ValueError, 'rebuilt'):
            check_trace(trace, 'warm', CACHE, DIGEST, 100_000, 2)


if __name__ == '__main__':
    unittest.main()
