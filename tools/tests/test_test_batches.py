"""Check batch selection, failure attribution and resumption without a compiled module."""

import importlib.util
from contextlib import redirect_stdout
import io
from pathlib import Path
import sys
import tempfile
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
SPEC = importlib.util.spec_from_file_location('test_batches', Path(__file__).resolve().parents[1] / 'repo/test-batches.py')
test_batches = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(test_batches)


def event(kind, name):
    return f'[swag.test] event={kind} executed=0 failed=0 name={name}\n'


TALLY = '[swag.test] executed=1 failed=1\n'


class BatchTests(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory(prefix='swag batches ')
        self.addCleanup(temporary.cleanup)
        self.root = Path(temporary.name)

    def write(self, path, text='#test\n{\n}\n'):
        path = self.root / path
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(text, encoding='utf-8')

    def test_only_headless_test_sources_of_the_host_are_selected(self):
        for path in ('src/a.swg', 'tests/cases/functional/b.swg', 'tests/cases/integration/c.swg',
                     'tests/cases/journeys/d.swg', 'tests/cases/desktop/e.swg', 'src/f.linux.swg', 'src/g.win32.swg'):
            self.write(path)
        self.write('src/plain.swg', 'func f() {}\n')
        self.assertEqual(test_batches.test_files(self.root, windows=True),
                         ['src/a.swg', 'src/g.win32.swg', 'tests/cases/functional/b.swg'])
        self.assertEqual(test_batches.test_files(self.root, windows=False),
                         ['src/a.swg', 'src/f.linux.swg', 'tests/cases/functional/b.swg'])

    def test_a_file_guarded_for_the_other_host_is_left_out(self):
        self.write('tests/a.swg')
        self.write('tests/b.swg', '#global if #os == Swag.TargetOs.Linux\n#test\n{\n}\n')
        self.assertEqual(test_batches.test_files(self.root, windows=True), ['tests/a.swg'])
        self.assertEqual(test_batches.test_files(self.root, windows=False), ['tests/a.swg', 'tests/b.swg'])

    def test_a_tag_that_the_host_cannot_run_is_excluded(self):
        tagged = '#[Swag.TestTag("needs.ipv6")]\n#test\n{\n}\n'
        self.write('std/modules/m/src/a.swg', tagged + '#test\n{\n}\n')
        self.write('std/modules/m/src/b.swg', tagged)
        self.write('std/modules/m/src/c.swg')
        runner = test_batches.Runner(self.root, self.root / 'swc', 'release', 1, self.root, 1, missing={'needs.ipv6'})
        module = self.root / 'std/modules/m'
        self.assertEqual(test_batches.test_files(module, windows=False, missing=runner.missing), ['src/a.swg', 'src/c.swg'])
        self.assertIn('!needs.ipv6', runner.command('std', 'm', ['src/a.swg'], []))
        self.assertNotIn('!needs.ipv6', runner.command('std', 'm', ['src/c.swg'], []))

    def test_only_files_that_hold_goldens_are_selected_for_goldens(self):
        self.write('tests/a.swg')
        self.write('tests/b.swg', '#[Swag.TestTag("golden")]\n#test\n{\n}\n')
        self.assertEqual(test_batches.test_files(self.root, windows=True, tag='golden'), ['tests/b.swg'])

    def test_only_files_that_hold_the_exact_tag_are_selected_for_integrations(self):
        for name, tag in (('a', 'integration.renderer.vulkan'), ('b', 'integration.renderer.vulkan.long'), ('c', 'golden')):
            self.write(f'tests/cases/integration/{name}.swg', f'#[Swag.TestTag("{tag}")]\n#test\n{{\n}}\n')
        for tag, name in (('integration.renderer.vulkan', 'a'), ('integration.renderer.vulkan.long', 'b')):
            self.assertEqual(test_batches.test_files(self.root, windows=False, tag=tag), [f'tests/cases/integration/{name}.swg'])

    def test_the_driver_the_caller_chose_is_kept(self):
        environment = test_batches.vulkan_environment({'VK_DRIVER_FILES': 'mine', 'SWAG_PRISM_VALIDATION': '0'})
        self.assertEqual(environment, {'VK_DRIVER_FILES': 'mine', 'SWAG_PRISM_VALIDATION': '0'})

    def test_passes_do_not_mix(self):
        for arguments in (['--goldens', '--vulkan'], ['--long']):
            with self.assertRaises(ValueError):
                test_batches.main(arguments)

    def test_goldens_refuse_the_devmode_configuration(self):
        with self.assertRaises(ValueError):
            test_batches.main(['--goldens', '-bc', 'devmode'])

    def test_batches_cover_every_file_and_never_repeat_a_base_name(self):
        files = [f'{folder}/{index}.swg' for index in range(20) for folder in ('x', 'y')]
        result = test_batches.batches(files, 1)
        self.assertEqual(sorted(file for batch in result for file in batch), sorted(files))
        for batch in result:
            self.assertEqual(len({file.rsplit('/', 1)[-1] for file in batch}), len(batch))

    def test_a_kept_time_sets_the_number_of_batches_and_the_longest_start_first(self):
        files = [f'{index}.swg' for index in range(100)]
        self.assertEqual(test_batches.batch_count(files, 5, None), 10)
        self.assertEqual(test_batches.batch_count(files, 5, 2.0), 1)
        self.assertEqual(test_batches.batch_count(files, 5, 600.0), 20)
        self.assertEqual(test_batches.batch_count(files, 5, 9000.0), 30)
        for module in ('cheap', 'costly'):
            self.write(f'std/modules/{module}/src/a.swg')
        costs = {'std/cheap': 5.0, 'std/costly': 100.0}
        runner = test_batches.Runner(self.root, self.root / 'swc', 'devmode', 1, self.root, 1, costs=costs)
        runner.add('std', 'cheap')
        runner.add('std', 'costly')
        started = []
        runner.run_batch = lambda workspace, module, files: started.append(module)
        runner.run()
        self.assertEqual(started, ['costly', 'cheap'])

    def test_the_workers_follow_the_cores_and_the_memory(self):
        gigabyte = 1024 * 1024 * 1024
        self.assertEqual(test_batches.default_workers(20, 16 * gigabyte, 'release'), 8)
        self.assertEqual(test_batches.default_workers(20, 14 * gigabyte, 'release'), 7)
        self.assertEqual(test_batches.default_workers(20, 14 * gigabyte, 'devmode'), 5)
        self.assertEqual(test_batches.default_workers(64, None, 'devmode'), 8)
        self.assertEqual(test_batches.default_workers(2, 4 * gigabyte, 'release'), 1)
        self.assertEqual(test_batches.default_workers(4, 16 * gigabyte, 'devmode'), 2)
        self.assertEqual(test_batches.default_workers(4, 2 * gigabyte, 'release'), 1)
        self.assertEqual(test_batches.default_workers(20, 16 * gigabyte, 'release', vulkan=True), 5)

    def test_one_functional_pass_checks_the_shaders(self):
        def unchecked(platform, configuration, checks=None, inherited=None):
            environment = test_batches.functional_environment(inherited or {}, platform, configuration, checks)
            return 'PRISM_CPU_UNCHECKED' in environment

        self.assertFalse(unchecked('linux', 'release'))
        self.assertTrue(unchecked('linux', 'devmode'))
        self.assertTrue(unchecked('win32', 'release'))
        self.assertTrue(unchecked('win32', 'devmode'))
        self.assertFalse(unchecked('win32', 'release', checks=True))
        self.assertTrue(unchecked('linux', 'release', checks=False))
        self.assertFalse(unchecked('linux', 'release', inherited={'PRISM_CPU_UNCHECKED': '1'}))

    def test_a_failed_check_is_attributed_to_its_own_test(self):
        output = event('start', 'a.swg:1') + event('fail', 'a.swg:1') + event('start', 'b.swg:1') + event('pass', 'b.swg:1') + TALLY
        self.assertEqual(test_batches.read_events(output), (['a.swg:1', 'b.swg:1'], ['b.swg:1'], ['a.swg:1']))

    def test_a_crash_is_attributed_to_the_test_that_did_not_end(self):
        output = event('start', 'a.swg:1') + event('pass', 'a.swg:1') + event('start', 'b.swg:4')
        self.assertEqual(test_batches.read_events(output)[2], ['b.swg:4'])

    def run_module(self, outputs):
        for name in 'abc':
            self.write(f'std/modules/m/src/{name}.swg')
        runner = test_batches.Runner(self.root, self.root / 'swc', 'devmode', 1, self.root, 1)
        launches = []

        def launch(workspace, module, files):
            launches.append(files)
            return outputs[len(launches) - 1]
        runner.launch = launch
        self.printed = io.StringIO()
        with redirect_stdout(self.printed):
            runner.passed['std', 'm'], runner.failures['std', 'm'], runner.silent['std', 'm'] = 0, 0, []
            runner.run_batch('std', 'm', ['src/a.swg', 'src/b.swg', 'src/c.swg'])
        return launches, runner

    def test_a_stopped_batch_resumes_with_the_files_that_did_not_start(self):
        launches, runner = self.run_module([
            (1, event('start', 'a.swg:1') + event('fail', 'a.swg:1') + TALLY),
            (0, event('start', 'b.swg:1') + event('pass', 'b.swg:1') + event('start', 'c.swg:1') + event('pass', 'c.swg:1') + TALLY)])
        self.assertEqual(launches[1:], [['src/b.swg', 'src/c.swg']])
        self.assertEqual((runner.passed['std', 'm'], runner.failures['std', 'm']), (2, 1))

    def test_each_batch_reports_its_time_and_its_log(self):
        self.run_module([(0, event('start', 'a.swg:1') + event('pass', 'a.swg:1') + TALLY)])
        self.assertRegex(self.printed.getvalue(), r'batch std/m files=3 tests=1 time=\d+\.\d s log=.+m-1\.log')

    def test_a_failure_before_any_test_is_reported_once(self):
        launches, runner = self.run_module([(1, 'message: cannot start\n')])
        self.assertEqual((len(launches), runner.failures['std', 'm']), (1, 1))

    def test_a_batch_that_starts_none_of_its_files_fails(self):
        for output in ('', event('start', 'other.swg:1') + event('pass', 'other.swg:1') + TALLY):
            launches, runner = self.run_module([(0, output)])
            self.assertEqual((len(launches), runner.failures['std', 'm']), (1, 1))

    def test_a_failure_of_another_file_is_not_launched_again(self):
        output = event('start', 'other.swg:1') + event('fail', 'other.swg:1') + TALLY
        launches, runner = self.run_module([(1, output)] * 3)
        self.assertEqual((len(launches), runner.failures['std', 'm']), (1, 1))

    def test_a_resumed_batch_stops_when_nothing_more_starts(self):
        first = (1, event('start', 'a.swg:1') + event('fail', 'a.swg:1') + TALLY)
        launches, runner = self.run_module([first, (1, 'message: cannot start\n'), first])
        self.assertEqual(launches, [['src/a.swg', 'src/b.swg', 'src/c.swg'], ['src/b.swg', 'src/c.swg']])
        self.assertEqual(runner.failures['std', 'm'], 2)

    def test_files_without_an_active_test_are_reported_but_do_not_fail(self):
        launches, runner = self.run_module([(0, event('start', 'a.swg:1') + event('pass', 'a.swg:1') + TALLY)])
        self.assertEqual((len(launches), runner.failures['std', 'm']), (1, 0))
        self.assertEqual(runner.silent['std', 'm'], ['src/b.swg', 'src/c.swg'])

    def test_a_batch_builds_only_its_own_files_and_tag(self):
        self.write('std/modules/m/src/a.swg')
        runner = test_batches.Runner(self.root, self.root / 'swc', 'release', 1, self.root, 1, 'golden')
        command = runner.command('std', 'm', ['src/a.swg'], ['--out-dir', 'out'])
        self.assertEqual([command[i + 1] for i, value in enumerate(command) if value == '--test-file'], ['modules/m/src/a.swg'])
        self.assertEqual(command[command.index('--test-tag') + 1], 'golden')
        functional = test_batches.Runner(self.root, self.root / 'swc', 'release', 1, self.root, 1)
        command = functional.command('std', 'm', ['src/a.swg'], [])
        self.assertEqual(command[command.index('--test-tag') + 1], '!golden')

    def test_sources_that_only_hold_goldens_are_left_out_of_the_functional_pass(self):
        self.write('tests/a.swg', '#[Swag.TestTag("golden")]\n#test\n{\n}\n')
        self.write('tests/b.swg', '#[Swag.TestTag("golden")]\n#test\n{\n}\n#test\n{\n}\n')
        self.assertEqual(test_batches.test_files(self.root, windows=True), ['tests/b.swg'])

    def test_native_declarations_of_the_other_host_are_left_out(self):
        self.assertTrue(test_batches.foreign_module('linux', windows=True))
        self.assertTrue(test_batches.foreign_module('win32', windows=False))
        self.assertFalse(test_batches.foreign_module('win32', windows=True))

    def test_unknown_modules_are_refused(self):
        for workspace in ('std', 'apps'):
            (self.root / workspace / 'modules/m').mkdir(parents=True)
        self.assertEqual(test_batches.select_modules(self.root, ['std/m']), [('std', 'm')])
        for name in ('std/x', 'm', 'reference/m'):
            with self.assertRaises(ValueError):
                test_batches.select_modules(self.root, [name])


if __name__ == '__main__':
    unittest.main()
