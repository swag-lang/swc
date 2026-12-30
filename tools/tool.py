"""Run repository commands on Windows and Linux.

Usage: tool.py <command> [options]
Workspace commands: std, apps, examples, reference, scripts, build, format, docs.
Use tool.py apps mcp swagscope to build and serve its native Release application on stdin/stdout.
Validation commands: tests, unittests, coverage, batches, goldens, clauses, vault.
Host commands: swc, setup, wsl, linux-tests, package-linux.
These commands use swc, the compiler written in Swag. `tool.py swc` builds it.
Use dm immediately after a workspace or validation command to select its DevMode build.
Use `tool.py tests [dm] [functional|goldens|smoke|integrations] [swc options]` to run a pass.
The default functional pass includes stress tests.
Use `tests integrations --list` to list integration tags and their modules.
Use `tests integrations --test-tag <tag>` to select a specific integration. Repeat the option to select more tags.
Use `tool.py goldens accept` to promote reviewed pending snapshots.
Set SWC_COMPILER or SWC_DEVMODE_COMPILER to select another compiler.
Use --keep-going to continue independent test stages after a failure.
"""

import argparse
from dataclasses import dataclass, field
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile


SOURCE_SUITES = ('lexer', 'parser', 'sema', 'jit', 'safety', 'sanity', 'native')
WORKSPACES = ('std', 'examples', 'apps', 'reference')
COMPILER_SUITES = (*SOURCE_SUITES, 'workspace')
DEFAULT_BUILD_CONFIG = 'release-safe'
TEST_PASSES = ('functional', 'goldens', 'smoke', 'integrations')
COMPILER_TOOLS = ('build', 'format', 'docs', 'scripts', 'coverage', 'vault')
HOST_TOOLS = {
    'batches': 'repo/test-batches.py',
    'sessions': 'repo/sessions.py',
    'clauses': 'repo/clauses.py',
    'wsl': 'host/linux.py',
    'linux-tests': 'host/linux-tests.py',
    'package-linux': 'host/package-linux.py',
    'swc': 'compiler/bootstrap.py',
}
TEST_TAG = re.compile(r'^\s*#\[\s*Swag\.TestTag\(\s*"([^"]+)"\s*\)\s*\]', re.MULTILINE)
FILE_GUARD = re.compile(r'^#global if ([^\r\n]+)', re.MULTILINE)


@dataclass
class Stage:
    name: str
    command: list[str]
    requires: list[str] = field(default_factory=list)


def default_compiler(root, *, devmode, windows):
    """Return the swc that `tool.py swc` installs in the checkout."""
    return (root / 'tools/compiler/swc/.output' / ('devmode' if devmode else 'release') /
            ('swc.exe' if windows else 'swc'))


def option_values(options, names):
    for index, option in enumerate(options):
        if option in names:
            if index + 1 == len(options):
                raise ValueError(f'option {option!r} needs a value')
            yield options[index + 1]
        for name in names:
            if option.startswith(name + '='):
                yield option[len(name) + 1:]


def option_value(options, names, default):
    value = default
    for option in option_values(options, names):
        value = option
    return value


def without_options(options, names):
    result = []
    index = 0
    while index < len(options):
        option = options[index]
        if option in names:
            if index + 1 == len(options):
                raise ValueError(f'option {option!r} needs a value')
            index += 2
        elif any(option.startswith(name + '=') for name in names):
            index += 1
        else:
            result.append(option)
            index += 1
    return result


def runtime_workers(options):
    value = option_value(options, ('-j', '--num-cores'), '0')
    return str(int(value)) if value.isdecimal() and int(value) > 0 else str(os.cpu_count() or 1)


def module_names(workspace):
    return sorted(path.name for path in (workspace / 'modules').iterdir() if path.is_dir())


def source_stages(compiler, source_root, suite, options, output_root=None):
    output_root = output_root or source_root / 'tests/.output'
    flags = {'lexer': ['--lex-only'], 'parser': ['--syntax-only'], 'sema': ['--sema-only'],
             'jit': ['--no-output'], 'safety': ['--no-output', '--tag', 'Swag.AllocatorSafety'],
             'sanity': ['--no-output'], 'native': []}[suite]
    if suite == 'native':
        directories = [suite]
        if '--no-test-native' not in options and '--no-output' not in options:
            directories += ['errors/native/owning']
    else:
        directories = [suite, 'errors/' + suite] if suite in ('lexer', 'parser', 'sema') else [suite]
    filters = tuple(option_values(options, ('--file-filter', '-ff')))
    if filters and len(directories) > 1:
        # A filter applies to the whole suite, while swc diagnoses an empty directory on its own.
        def matches(directory):
            return any(path.suffix in ('.swg', '.swgs') and all(part in str(path) for part in filters)
                       for path in (source_root / 'tests' / directory).rglob('*'))

        directories = [directory for directory in directories if matches(directory)] or directories[:1]
    stages = []
    for directory in directories:
        # The expected-error semantic corpus depends on deterministic cross-file analysis.
        workers = '1' if directory == 'errors/sema' else '0'
        stage_options = without_options(options, ('-j', '--num-cores')) if directory == 'errors/sema' else options
        # An expected-error fixture holds no test: natively it would link a program without '#main'.
        if directory.startswith('errors/native'):
            stage_options = [option for option in stage_options if option != '--no-test-jit']
        command = [str(compiler), 'test', '--directory', str(source_root / 'tests' / directory),
                   '--module-namespace', suite.capitalize(), '--artifact-kind', 'executable',
                   '--num-cores', workers, *flags,
                   '--out-dir', str(output_root / 'out' / directory),
                   '--work-dir', str(output_root / 'work' / directory), *stage_options]
        stages.append(Stage(directory.replace('/', '-'), command))
    return stages


def workspace_stages(compiler, source_root, options, *, windows=False, modules=None, script=True, execution=None):
    workspace = source_root / 'tests/workspace'
    cfg = option_value(options, ('-bc', '--build-cfg'), DEFAULT_BUILD_CONFIG)
    workers = option_value(options, ('-j', '--num-cores'), '0')
    extension = '.dll' if windows else '.so'
    library = workspace / '.output/runtime_context_dynamic_dll/shared-library' / cfg / 'x86_64' / ('runtime_context_dynamic_dll' + extension)
    dynamic_dependency = workspace / '.output/runtime_context_dynamic_dep/shared-library' / cfg / 'x86_64' / ('runtime_context_dynamic_dep' + extension)
    build_name = 'workspace-build-dynamic-library'
    package_name = 'workspace-package-dynamic-library-dependency'
    build_options = ['--build-cfg', cfg, '--num-cores', workers]
    if '--rebuild' in options:
        build_options.append('--rebuild')
    selected = module_names(workspace) if modules is None else modules
    stages = []
    if 'runtime_context_dynamic_consumer' in selected:
        stages.append(Stage(build_name, [str(compiler), 'build', '--workspace', str(workspace),
                                         '--workspace-module', 'runtime_context_dynamic_dll', *build_options]))
        # A NativeLibrary path identifies one deployable directory. Package its workspace
        # dependency beside it so the platform loader can resolve the library's SONAME.
        stages.append(Stage(package_name, [sys.executable, '-c',
                                           'import shutil, sys; shutil.copy2(sys.argv[1], sys.argv[2])',
                                           str(dynamic_dependency), str(library.parent)], [build_name]))
    for module in selected:
        command = [str(compiler), 'test', '--workspace', str(workspace), '--workspace-module', module]
        requires = []
        if module == 'sandbox_consumer':
            command += ['--rebuild', '--no-test-native']
        elif module == 'runtime_context_dynamic_consumer' and execution == 'jit':
            command += ['--test-jit', '--no-test-native']
        elif module == 'runtime_context_dynamic_consumer' and execution == 'both':
            command.append('--test-jit')
        else:
            command.append('--no-test-jit')
        if module == 'runtime_context_dynamic_consumer':
            command.append('--run-arg=--dynamic-runtime-library=' + str(library))
            requires = [package_name]
        stages.append(Stage('workspace-' + module, [*command, '--num-cores', '0', *options], requires))
    if script:
        for name, filename in (('import-png-script', 'import_png.swgs'),
                               ('import-script', 'import_core_without_using.swgs'),
                               ('lifecycle-script', 'lifecycle_order.swgs')):
            stages.append(Stage('workspace-' + name, [str(compiler), '--build-cfg', cfg,
                                                      '--num-cores', workers, str(workspace / filename)]))
        # Six workers record '#include' dependencies of one generated module at the same time.
        stages.append(Stage('workspace-include-witness', [sys.executable, str(Path(__file__).parent / 'compiler' / 'include-witness.py'),
                                                          str(compiler), str(workspace / '.output'),
                                                          '--build-cfg', cfg, '--workers', '6']))
        # Repeated rebuilds must agree with each other and with a one-worker build.
        stages.append(Stage('workspace-parallel-determinism', [sys.executable, str(Path(__file__).parent / 'compiler' / 'parallel-determinism.py'),
                                                               str(compiler), str(workspace / '.output'),
                                                               '--build-cfg', cfg, '--workers', '6', '--compare-serial']))
    return stages


# A module's native test executable runs all of its tests in one process. The compiler's default
# limit of five minutes guards a single hung program, but the largest application suites take
# about that long on an idle machine and longer on a loaded one, so a sound run was reported as a
# hang. Module tests get twenty minutes unless the caller sets its own limit; each test still has
# to finish within its own deadline.
WORKSPACE_TEST_TIMEOUT_SECONDS = 1200
# The Vulkan tests of a module draw on the CPU under lavapipe, in one process.
LAVAPIPE_TEST_TIMEOUT_SECONDS = 3600
LAVAPIPE = Path('/usr/share/vulkan/icd.d/lvp_icd.json')
VULKAN_TAG = 'integration.renderer.vulkan'
# Tests that render hundreds of frames: seconds on a GPU, minutes on lavapipe.
LONG_VULKAN_TAG = VULKAN_TAG + '.long'


def module_stage(compiler, source_root, workspace, action, module, options, *, child_compiler=False):
    command = [str(compiler), action, '--workspace', str(source_root / workspace)]
    if module:
        command += ['--workspace-module', module]
    if action == 'test':
        if workspace in ('apps', 'std'):
            command.append('--no-test-jit')
            if option_value(options, ('--run-timeout',), None) is None:
                command += ['--run-timeout', str(WORKSPACE_TEST_TIMEOUT_SECONDS)]
        if workspace == 'std':
            command += ['--artifact-kind', 'executable']
    if workspace == 'apps' and action != 'build' and (not module or child_compiler):
        command += ['--run-arg=--compiler=' + str(compiler), '--run-arg=--compiler-workers=' + runtime_workers(options)]
    return Stage(workspace + ('-' + module if module else ''), [*command, '--num-cores', '0', *options])


def compiler_stages(compiler, source_root, suite, options, *, devmode=False, windows=False):
    stages = []
    for name in COMPILER_SUITES if suite is None else (suite,):
        if name == 'workspace':
            stages += workspace_stages(compiler, source_root, options, windows=windows)
        elif name in SOURCE_SUITES:
            stages += source_stages(compiler, source_root, name, options)
        else:
            raise ValueError(f'unknown compiler suite {name!r}; choose from {", ".join(COMPILER_SUITES)}')
    return stages


def tagged_modules(source_root, *, windows, files=()):
    foreign_suffix = '.linux.swg' if windows else '.win32.swg'
    foreign_os = ('#os == Swag.TargetOs.Linux', 'LINUX') if windows else ('#os == Swag.TargetOs.Windows', 'WINDOWS')
    files = tuple(part.replace('\\', '/').lower() if windows else part for part in files)
    for workspace in WORKSPACES:
        for cases in sorted((source_root / workspace / 'modules').glob('*/tests/cases')):
            tags = set()
            for case in cases.rglob('*.swg'):
                path = case.as_posix().lower() if windows else case.as_posix()
                if case.name.endswith(foreign_suffix) or (files and not any(part in path for part in files)):
                    continue
                source = case.read_text(encoding='utf-8-sig')
                # Recognize simple file-wide host requirements. The compiler evaluates other guards.
                if any(' or ' not in guard and any(os_test in guard.split(' and ') for os_test in foreign_os)
                       for guard in FILE_GUARD.findall(source)):
                    continue
                tags.update(TEST_TAG.findall(source))
            if tags:
                yield workspace, cases.parents[1].name, tags


def probe_capabilities():
    """Name the optional host capabilities that tests may require; tags 'needs.<name>' skip without them."""
    import socket
    available = {}
    try:
        with socket.socket(socket.AF_INET6, socket.SOCK_DGRAM) as probe:
            probe.bind(('::1', 0))
        available['ipv6'] = True
    except OSError:
        available['ipv6'] = False
    return available


def vulkan_environment(environment):
    """Return `environment` set to run Vulkan tests under the validation layer, on Linux on lavapipe."""
    result = dict(environment)
    # Devices that Prism opens for itself, as a View does, run under the validation layer too, and
    # stop the test on any message.
    result.setdefault('SWAG_PRISM_VALIDATION', '1')
    # Render on the Mesa CPU driver unless the caller chose drivers.
    if LAVAPIPE.exists() and not result.get('VK_ICD_FILENAMES') and not result.get('VK_DRIVER_FILES'):
        result['VK_DRIVER_FILES'] = str(LAVAPIPE)
    return result


def default_integration_tags(windows):
    host = 'windows' if windows else 'linux'
    # Prism draws only through Vulkan; its tests need the validation layer. Linux hosts run them
    # under lavapipe, Windows hosts when the Vulkan SDK, which holds the layer, is installed: a GPU
    # with several queues shows defects that lavapipe hides. The long tests are explicit on lavapipe.
    vulkan = (VULKAN_TAG,) if not windows else (VULKAN_TAG, LONG_VULKAN_TAG) if os.environ.get('VULKAN_SDK') else ()
    return (*vulkan, f'integration.host.{host}',
            'integration.application.journey', 'integration.desktop.input')


def list_integrations(source_root, *, windows):
    modules_by_tag = {}
    for workspace, module, tags in tagged_modules(source_root, windows=windows):
        for tag in tags:
            if tag.startswith('integration.'):
                modules_by_tag.setdefault(tag, []).append(f'{workspace}/{module}')
    defaults = default_integration_tags(windows)
    for tag, modules in sorted(modules_by_tag.items()):
        mode = 'default' if tag in defaults else 'explicit'
        print(f'{tag} [{mode}]: {", ".join(modules)}')


def test_pass_stages(compiler, source_root, test_pass, options, *, devmode, windows):
    selected_tags = tuple(dict.fromkeys(option_values(options, ('--test-tag',))))
    if selected_tags and test_pass != 'integrations':
        raise ValueError(f'the {test_pass!r} pass selects its own test tags')

    if test_pass == 'functional':
        stages = compiler_stages(compiler, source_root, None, options, devmode=devmode, windows=windows)
        golden_workspaces = {workspace for workspace, _, tags in tagged_modules(source_root, windows=windows)
                             if 'golden' in tags}
        functional_options = [*options, '--test-tag', '!golden']
        # An explicit filter that selects zero tests fails. Some workspaces only compile examples.
        return stages + [module_stage(compiler, source_root, workspace, 'test', None,
                                      functional_options if workspace in golden_workspaces else options)
                         for workspace in WORKSPACES]

    if test_pass == 'smoke':
        stages = []
        if windows:
            for script in sorted((source_root / 'examples/scripts').glob('*.swgs')):
                command = [str(compiler), 'smoke', '-f', str(script), '--num-cores', '0', *options]
                stages.append(Stage(f'smoke-{script.stem}', command))
        # A script can also start before all of its functions are compiled, which `swc smoke` never does.
        stages.append(Stage('start-scripts', [sys.executable, str(Path(__file__).parent / 'compiler' / 'script-start.py'),
                                              str(compiler), str(source_root / 'examples/scripts')]))
        return stages + [module_stage(compiler, source_root, workspace, 'smoke', None, options)
                         for workspace in ('examples', 'apps')]

    if test_pass == 'goldens':
        config = option_value(options, ('-bc', '--build-cfg'), None)
        if config not in (None, 'release'):
            raise ValueError('the goldens pass needs -bc release')
        if config is None:
            options = [*options, '-bc', 'release']

    if test_pass == 'integrations':
        if any(not tag.startswith('integration.') for tag in selected_tags):
            raise ValueError("the integrations pass accepts test tags starting with 'integration.'")
        tags = selected_tags or default_integration_tags(windows)
        options = without_options(options, ('--test-tag',))
    else:
        tags = ('golden',)

    files = tuple(option_values(options, ('--test-file',)))
    stages = []
    found = set()
    for workspace, module, available in tagged_modules(source_root, windows=windows, files=files):
        module_tags = [tag for tag in tags if tag in available]
        if module_tags:
            found.update(module_tags)
            filters = [arg for tag in module_tags for arg in ('--test-tag', tag)]
            if not windows and any(tag in module_tags for tag in (VULKAN_TAG, LONG_VULKAN_TAG)) and \
               option_value(options, ('--run-timeout',), None) is None:
                filters += ['--run-timeout', str(LAVAPIPE_TEST_TIMEOUT_SECONDS)]
            stages.append(module_stage(compiler, source_root, workspace, 'test', module, [*options, *filters]))
    for tag in selected_tags:
        if tag not in found:
            raise ValueError(f'no integration tests declare {tag!r} in the selected files on this host')
    if files and not stages:
        raise ValueError(f'no tests in the {test_pass!r} pass match the selected files')
    return stages


def coverage_stages(compiler, source_root, options, *, devmode, windows):
    parser = argparse.ArgumentParser(prog='tool.py coverage')
    parser.add_argument('--suite', choices=('functional', 'goldens', 'parity', 'fast', 'full'), default='functional')
    parser.add_argument('--workspace', choices=('all', 'std', 'apps'), default='all')
    parser.add_argument('--module')
    parser.add_argument('--test-file', action='append', default=[])
    parser.add_argument('--configuration', choices=('devmode', 'release'))
    parser.add_argument('--workers', type=int, default=0)
    args = parser.parse_args(options)
    suite = 'functional' if args.suite == 'fast' else args.suite
    config = args.configuration or ('release' if suite in ('goldens', 'full') else 'devmode')
    if not 0 <= args.workers <= 2**31 - 1:
        raise ValueError('--workers needs a count from 0 to 2147483647')
    if args.module and args.workspace == 'all':
        raise ValueError('--module needs --workspace std or apps')
    if suite == 'goldens' and config != 'release':
        raise ValueError('the goldens suite needs --configuration release')

    flags = ['-bc', config, '--num-cores', str(args.workers)]
    flags += [arg for file in args.test_file for arg in ('--test-file', file)]
    if suite == 'goldens' and args.workspace == 'all' and not args.test_file:
        return test_pass_stages(compiler, source_root, 'goldens', flags, devmode=devmode, windows=windows)
    workspaces = ('std', 'apps') if args.workspace == 'all' else (args.workspace,)
    if suite in ('goldens', 'parity'):
        tag = 'golden' if suite == 'goldens' else VULKAN_TAG
        # The default parity pass compares the 2D renderer and its GUI integrations.
        # The generic Vulkan tag also covers device and 3D engine integration tests.
        parity_modules = {'pixel', 'gui'}
        owners = ([(args.workspace, args.module)] if args.module else
                  [(workspace, module) for workspace, module, tags in
                   tagged_modules(source_root, windows=windows, files=args.test_file)
                   if workspace in workspaces and tag in tags and
                   (suite != 'parity' or (workspace == 'std' and module in parity_modules))])
        if not owners:
            raise ValueError(f'no tests tagged {tag!r} match the selected workspaces and files')
        return [module_stage(compiler, source_root, workspace, 'test', module, [*flags, '--test-tag', tag])
                for workspace, module in owners]
    if suite == 'functional' or config == 'devmode':
        flags += ['--test-tag', '!golden']
    return [module_stage(compiler, source_root, workspace, 'test', args.module, flags) for workspace in workspaces]


def documentation_stages(compiler, source_root, options):
    workspace = option_value(options, ('--workspace',), 'all')
    module = option_value(options, ('--workspace-module',), None)
    if workspace not in ('all', 'std', 'reference'):
        raise ValueError('docs accepts --workspace std or reference')
    if module and workspace == 'all':
        raise ValueError('--workspace-module needs --workspace std or reference')
    output = option_value(options, ('--doc-output-dir',), str(source_root / 'site'))
    forwarded = without_options(options, ('--workspace', '--workspace-module', '--doc-output-dir'))
    common = ['--doc-output-dir', str(Path(output).resolve()), *forwarded]
    stages = []
    if workspace in ('all', 'std'):
        if module in (None, 'linux'):
            linux_options = without_options(common, ('--os',))
            stages.append(Stage('docs-linux', [str(compiler), 'doc', '--workspace', str(source_root / 'std'),
                                              '--workspace-module', 'linux', '--num-cores', '0',
                                              *linux_options, '--os', 'linux']))
        if module != 'linux':
            stages.append(module_stage(compiler, source_root, 'std', 'doc', module, common))
    if workspace in ('all', 'reference'):
        stages.append(module_stage(compiler, source_root, 'reference', 'doc', module, common))
    return stages


def script_stages(compiler, source_root, options):
    options = list(options)
    action = 'run'
    if options and options[0] in ('run', 'smoke'):
        action = options.pop(0)
    folder = source_root / 'examples/scripts'
    if options and not options[0].startswith('-'):
        name = options.pop(0).removesuffix('.swgs')
        path = folder / (name + '.swgs')
        if Path(name).name != name or not path.is_file():
            raise ValueError(f'unknown example script {name!r}')
        scripts = [path]
    else:
        scripts = sorted(folder.glob('*.swgs'))
        action = 'smoke'
    return [Stage(f'{action}-{script.stem}', [str(compiler), action, '-f', str(script),
                                             '--num-cores', '0', *options]) for script in scripts]


def package_vault(source_root, module, options, *, before_run=False, output=None):
    if module and module != 'swagvault':
        return
    cfg = option_value(options, ('-bc', '--build-cfg'), DEFAULT_BUILD_CONFIG)
    if '--debug' in options:
        cfg += '-debug'
    if output is None:
        output = source_root / 'apps/.output/swagvault/executable' / cfg / 'x86_64'
    if not before_run and not (output / 'swagvault.exe').is_file():
        return
    output.mkdir(parents=True, exist_ok=True)
    app = source_root / 'apps/modules/swagvault'
    for source in (app / 'vendor/winfsp/runtime/winfsp-x64.dll', app / 'vendor/winfsp/runtime/winfsp-x64.sys',
                   app / 'LICENCE.md', app / 'THIRDPARTY.md'):
        shutil.copy2(source, output / source.name)
    shutil.copy2(app / 'vendor/winfsp/winfsp-2.2.26215.msi', output / 'winfsp.msi')


def run_vault_integration(compiler, source_root, options, environment):
    if options:
        raise ValueError('vault accepts only the compiler selection dm')
    build_options = ['-bc', 'release']
    module = source_root / 'apps/modules/swagvault'
    with tempfile.TemporaryDirectory(prefix='swagvault-integration-') as scratch:
        directory = Path(scratch) / 'output'
        work = Path(scratch) / 'work'
        integration = Stage('vault-integration', [str(compiler), 'build', '--module', str(module),
                                                  '--directory', 'tests/cases/integration',
                                                  '--out-dir', str(directory), '--work-dir', str(work),
                                                  *build_options, '--tag', 'vault.integration'])
        result = execute([integration], environment)
        if result:
            return result
        package_vault(source_root, 'swagvault', build_options, before_run=True, output=directory)
        result = subprocess.call([str(directory / 'swagvault.exe')], cwd=directory, env=environment)
        report = directory / 'integration-result.txt'
        if report.is_file():
            print(report.read_text(encoding='utf-8'), end='')
        return result


def execute(stages, environment, *, keep_going=False):
    passed = set()
    first_failure = 0
    for stage in stages:
        if any(name not in passed for name in stage.requires):
            print(f'blocked {stage.name}: prerequisite did not pass', file=sys.stderr)
            first_failure = first_failure or 1
            if not keep_going:
                return first_failure
            continue
        result = subprocess.run(stage.command, env=environment, check=False)
        stage_failure = result.returncode if result.returncode >= 0 else 128 - result.returncode
        if stage_failure:
            first_failure = first_failure or stage_failure
            if not keep_going:
                return first_failure
        else:
            passed.add(stage.name)
    return first_failure


def accept_goldens(source_root):
    """Promote reviewed pending text and image snapshots using the same rule on both hosts."""
    accepted = 0
    for actual in sorted(path for name in (*WORKSPACES, 'tests') for path in (source_root / name).rglob('*')):
        if not actual.is_file() or not actual.name.endswith(('.actual.txt', '.actual.png')):
            continue
        golden = actual.with_name(actual.name.removesuffix(actual.suffix).removesuffix('.actual') + actual.suffix)
        actual.replace(golden)
        accepted += 1
        print(f'accepted {actual.name}')
    if not accepted:
        print('no pending snapshot to accept')
    return 0


def main(arguments=None):
    arguments = list(sys.argv[1:] if arguments is None else arguments)
    if not arguments or arguments[0] in ('-h', '--help'):
        print(__doc__)
        return 0
    tool = arguments.pop(0).lower()
    root = Path(__file__).resolve().parent.parent
    windows = sys.platform == 'win32'
    if tool == 'apps' and arguments == ['mcp', 'swagscope']:
        # Native run captures the child's output. MCP needs both pipes throughout the session.
        build = [sys.executable, str(root / 'tools/tool.py'), 'apps', 'build', 'swagscope', '-bc', 'release']
        result = subprocess.run(build, cwd=root, stdin=subprocess.DEVNULL, stdout=sys.stderr)
        if result.returncode:
            return result.returncode
        folder = root / 'apps/.output/swagscope/executable/release/x86_64'
        return subprocess.call([str(folder / ('swagscope.exe' if windows else 'swagscope')), '--mcp'],
                               cwd=root, stdin=sys.stdin, stdout=sys.stdout, stderr=sys.stderr)
    if tool in HOST_TOOLS:
        return subprocess.call([sys.executable, str(root / 'tools' / HOST_TOOLS[tool]), *arguments])
    if tool == 'setup':
        if not windows:
            return subprocess.call(['bash', str(root / 'tools/host/setup.sh'), *arguments])
        sys.path.insert(0, str(root / 'tools/host'))
        from windows_tools import setup
        return setup(root, arguments)
    if tool not in ('tests', 'unittests', 'goldens', *WORKSPACES, *COMPILER_TOOLS):
        raise ValueError(f'unknown tool {tool!r}')
    devmode = bool(arguments and arguments[0].lower() == 'dm')
    if devmode:
        arguments.pop(0)
    if tool != 'coverage' and arguments and arguments[0] in ('-h', '--help'):
        print(__doc__)
        print('Compiler suites: ' + ', '.join(COMPILER_SUITES))
        if tool == 'docs':
            print('Usage: tool.py docs [dm] [--workspace std|reference] [--workspace-module NAME] [swc options]')
        elif tool == 'scripts':
            print('Usage: tool.py scripts [dm] [run|smoke] [name] [swc options]')
        return 0
    keep_going = '--keep-going' in arguments
    arguments = [argument for argument in arguments if argument != '--keep-going']
    source_root = root
    if tool == 'goldens' and len(arguments) == 1 and arguments[0].lower() == 'accept':
        return accept_goldens(source_root)
    if tool == 'vault' and not windows:
        raise ValueError('the Vault integration needs Windows and WinFsp')
    test_pass = None
    if tool == 'tests':
        test_pass = arguments.pop(0).lower() if arguments and not arguments[0].startswith('-') else 'functional'
        if test_pass not in TEST_PASSES:
            raise ValueError(f'unknown test pass {test_pass!r} (choose {", ".join(TEST_PASSES)})')
    elif tool == 'goldens':
        if arguments and not arguments[0].startswith('-'):
            if arguments.pop(0).lower() != 'test':
                raise ValueError('choose goldens test or goldens accept')
        test_pass = 'goldens'
    if test_pass and arguments and arguments[0] in ('-h', '--help'):
        print(__doc__)
        return 0
    if test_pass == 'integrations' and arguments == ['--list']:
        list_integrations(source_root, windows=windows)
        return 0
    default = default_compiler(root, devmode=devmode, windows=windows)
    compiler = Path(os.environ.get('SWC_DEVMODE_COMPILER' if devmode else 'SWC_COMPILER', str(default))).absolute()
    coverage_help = tool == 'coverage' and any(flag in arguments for flag in ('-h', '--help'))
    if not compiler.is_file() and not coverage_help:
        advice = '; build it with `tool.py swc`' if compiler == default else ''
        raise ValueError(f'compiler not found: {compiler}{advice}')
    environment = os.environ.copy()
    action, module = 'test', None
    if tool == 'vault':
        return run_vault_integration(compiler, source_root, arguments, environment)
    if tool == 'coverage':
        stages = coverage_stages(compiler, source_root, arguments, devmode=devmode, windows=windows)
        # A nonzero coverage result records any failed owner while still running its peers.
        if any(VULKAN_TAG in stage.command for stage in stages):
            environment = vulkan_environment(environment)
        environment.setdefault('SWAG_RUNTIME_THREADS', runtime_workers(stages[0].command if stages else ()))
        return int(bool(execute(stages, environment, keep_going=True)))
    if tool == 'build':
        action = 'build'
        stages = [module_stage(compiler, source_root, workspace, action, None, arguments) for workspace in WORKSPACES]
    elif tool == 'format':
        action = 'format'
        stages = [Stage('format', [str(compiler), 'format', '-d', str(source_root), '--num-cores', '0', *arguments])]
    elif tool == 'docs':
        action = 'doc'
        stages = documentation_stages(compiler, source_root, arguments)
    elif tool == 'scripts':
        action = 'run'
        stages = script_stages(compiler, source_root, arguments)
    elif test_pass:
        stages = test_pass_stages(compiler, source_root, test_pass, arguments, devmode=devmode, windows=windows)
        action = 'smoke' if test_pass == 'smoke' else 'test'
        keep_going = keep_going or test_pass in ('goldens', 'integrations')
    elif tool == 'unittests':
        suite = arguments.pop(0) if arguments and not arguments[0].startswith('-') else None
        stages = compiler_stages(compiler, source_root, suite, arguments, devmode=devmode, windows=windows)
    else:
        action = 'test' if tool == 'reference' else 'build'
        if arguments and arguments[0] in ('build', 'test', 'run', 'smoke'):
            action = arguments.pop(0)
        if arguments and not arguments[0].startswith('-'):
            module = arguments.pop(0).strip('"')
        if tool == 'apps' and action == 'run' and not module:
            raise ValueError('running an application needs its name')
        stages = [module_stage(compiler, source_root, tool, action, module, arguments)]
    if action == 'test':
        if test_pass == 'integrations' and any(VULKAN_TAG in stage.command or LONG_VULKAN_TAG in stage.command for stage in stages):
            environment = vulkan_environment(environment)
        environment.setdefault('SWAG_RUNTIME_THREADS', runtime_workers(arguments))
    if windows and tool == 'apps' and action == 'run':
        package_vault(source_root, module, arguments, before_run=True)
    result = execute(stages, environment, keep_going=keep_going)
    if result == 0 and windows and tool in ('apps', 'build') and action == 'build':
        package_vault(source_root, module, arguments)
    return int(bool(result)) if tool == 'goldens' else result


if __name__ == '__main__':
    try:
        raise SystemExit(main())
    except (OSError, ValueError) as error:
        print(f'error: {error}', file=sys.stderr)
        raise SystemExit(1)
