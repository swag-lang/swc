"""Check that the public functions of the standard modules say in their clauses what their bodies do.

Usage: tool.py clauses [module...]

Without a module, the check takes those whose clauses are complete. The findings that the repository accepts are in
`tools/repo/clauses.txt`, one on each line: module | function | clause | reason.
"""

import os
from pathlib import Path
import re
import subprocess
import sys


ROOT = Path(__file__).resolve().parents[2]
FINDING = re.compile(r"^(?P<place>.*?): error\[(?P<id>\w+)\]: (?P<text>.*)$")
SIGNATURE = re.compile(r"^the signature of '(?P<name>.+?)' does not say '(?P<clauses>.+)', which its body does$")
INTERFACE = re.compile(r"^'(?P<name>.+?)' does not say '(?P<clauses>.+)', which '.+?' does$")
TOO_LARGE = re.compile(r"^'(?P<name>.+?)' handles more places than the memory checker can follow$")
# The modules whose public functions say all that they do. Add one here once it has no finding left.
MODULES = ('linux', 'win32', 'core', 'net', 'truetype', 'audio', 'video', 'screen', 'pixel')
# Calls the generic functions of a module, which have no body to check where nothing calls them.
CALLS = 'tests/cases/functional/clauses.swg'
# A function can have another body, or exist, on one system only.
SYSTEMS = ('linux', 'windows')


def read_exceptions(path):
    """Return the accepted findings with their line."""
    accepted = {}
    for number, line in enumerate(path.read_text('utf-8').splitlines(), 1):
        if not line.strip() or line.startswith('#'):
            continue
        parts = [part.strip() for part in line.split('|')]
        if len(parts) != 4 or not all(parts):
            raise ValueError(f'{path.name}:{number} needs: module | function | clause | reason')
        accepted[tuple(parts[:3])] = number
    return accepted


def read_findings(module, output):
    """Return the clauses that are missing with the line that says so, and whether the compiler reports something else."""
    findings, others = {}, False
    for line in output.splitlines():
        match = FINDING.match(line)
        if not match:
            continue
        large = TOO_LARGE.match(match['text'])
        said = SIGNATURE.match(match['text']) or INTERFACE.match(match['text'])
        if match['id'] == 'strict_err_function_too_large' and large:
            findings.setdefault((module, large['name'], 'too large'), line)
        elif match['id'] == 'strict_err_unsaid_effect' and said:
            for clause in said['clauses'].split("' and '"):
                findings.setdefault((module, said['name'], clause), line)
        else:
            others = True
    return findings, others


def check(compiler, root, module):
    """Return the findings of a module on the two systems, or None when the compiler refuses its sources."""
    findings = {}
    for system in SYSTEMS:
        command = [str(compiler), 'sema', '--module', str(root / 'std/modules' / module), '--os', system,
                   '-bc', 'release', '--check-clauses']
        if (root / 'std/modules' / module / CALLS).is_file():
            command += ['--file', CALLS]
        result = subprocess.run(command, capture_output=True, text=True, encoding='utf-8', check=False)
        found, others = read_findings(module, result.stdout + result.stderr)
        if others or result.returncode and not found:
            print(result.stdout + result.stderr, end='')
            return None
        for key, line in found.items():
            findings.setdefault(key, line)
    return findings


def compare(module, findings, accepted):
    """Print what is not accepted and what is accepted for nothing. Return whether there is any."""
    new = [(key, line) for key, line in findings.items() if key not in accepted]
    for line in dict.fromkeys(line for _, line in new):
        print(line)
    old = [(number, key) for key, number in accepted.items() if key[0] == module and key not in findings]
    for number, key in old:
        print(f"tools/repo/clauses.txt:{number}: '{key[1]}' says '{key[2]}' now, or does it no more; remove this line")
    print(f'clauses {module}: {len(findings) - len(new)} accepted, {len(new)} missing, {len(old)} to remove')
    return bool(new or old)


def main(arguments):
    if arguments and arguments[0] in ('-h', '--help'):
        print(__doc__.strip())
        return 0
    name = 'swc.exe' if sys.platform == 'win32' else 'swc'
    compiler = Path(os.environ.get('SWC_COMPILER', ROOT / 'tools/compiler/swc/.output/release' / name)).absolute()
    if not compiler.is_file():
        print(f'error: compiler not found: {compiler}; build it with `tool.py swc`', file=sys.stderr)
        return 1
    modules = arguments or MODULES
    for module in modules:
        if not (ROOT / 'std/modules' / module / 'module.swg').is_file():
            print(f"error: unknown module '{module}'", file=sys.stderr)
            return 1
    accepted = read_exceptions(ROOT / 'tools/repo/clauses.txt')
    has_error = False
    for module in modules:
        findings = check(compiler, ROOT, module)
        if findings is None:
            has_error = True
            continue
        has_error = compare(module, findings, accepted) or has_error
    return int(has_error)


if __name__ == '__main__':
    sys.exit(main(sys.argv[1:]))
