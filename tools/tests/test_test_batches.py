"""Check batch selection, failure attribution and resumption without a compiled module."""

import importlib.util
from contextlib import redirect_stdout
import io
from pathlib import Path
import sys
import tempfile
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
SPEC = importlib.util.spec_from_file_location('test_batches', Path(__file__).resolve().parents[1] / 'test-batches.py')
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
        self.assertEqual([file for batch in result for file in batch], files)
        for batch in result:
            self.assertEqual(len({file.rsplit('/', 1)[-1] for file in batch}), len(batch))

    def test_a_failed_check_is_attributed_to_its_own_test(self):
        output = event('start', 'a.swg:1') + event('fail', 'a.swg:1') + event('start', 'b.swg:1') + event('pass', 'b.swg:1') + TALLY
        self.assertEqual(test_batches.read_events(output), (['a.swg:1', 'b.swg:1'], ['b.swg:1'], ['a.swg:1']))

    def test_a_crash_is_attributed_to_the_test_that_did_not_end(self):
        output = event('start', 'a.swg:1') + event('pass', 'a.swg:1') + event('start', 'b.swg:4')
        self.assertEqual(test_batches.read_events(output)[2], ['b.swg:4'])

    def run_module(self, outputs):
        for name in 'abc':
            self.write(f'std/modules/m/src/{name}.swg')
        runner = test_batches.Runner(self.root, 'devmode', 1, self.root, 1)
        launches = []

        def launch(workspace, module, files):
            launches.append(files)
            return outputs[len(launches) - 1]
        runner.launch = launch
        with redirect_stdout(io.StringIO()):
            runner.passed['std', 'm'], runner.failures['std', 'm'] = 0, 0
            runner.run_batch('std', 'm', ['src/a.swg', 'src/b.swg', 'src/c.swg'])
        return launches, runner

    def test_a_stopped_batch_resumes_with_the_files_that_did_not_start(self):
        launches, runner = self.run_module([
            (1, event('start', 'a.swg:1') + event('fail', 'a.swg:1') + TALLY),
            (0, event('start', 'b.swg:1') + event('pass', 'b.swg:1') + event('start', 'c.swg:1') + event('pass', 'c.swg:1') + TALLY)])
        self.assertEqual(launches[1:], [['src/b.swg', 'src/c.swg']])
        self.assertEqual((runner.passed['std', 'm'], runner.failures['std', 'm']), (2, 1))

    def test_a_failure_before_any_test_is_reported_once(self):
        launches, runner = self.run_module([(1, 'message: cannot start\n')])
        self.assertEqual((len(launches), runner.failures['std', 'm']), (1, 1))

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
