"""Open the configured Linux checkout in WSL, or build and test it from Windows."""

import argparse
import os
from pathlib import Path
import subprocess
import sys


# Values cross the shell boundary as positional arguments, never as shell source.
SESSION = r'''
set -e
source=${1:-$HOME/swag/swc}
windows_source=$2
action=$3
configuration=$4
shift 4
cd "$source"
export SWAG_SOURCE="$source"
export SWAG_PATH="$source"
swc="$source/tools/compiler/swc/.output"
export TMPDIR="$(dirname "$source")/tmp"
export PATH="$swc/release:$PATH"
mkdir -p "$TMPDIR"
case "$action" in
    shell)
        printf 'Swag Linux: %s\nCompiler: %s\n' "$source" "$swc/release/swc"
        printf 'Build the compiler, also after a sync that changes it: python3 tools/tool.py swc\n'
        printf 'Workspace commands: python3 tools/tool.py apps build swagscope\n'
        exec bash -i
        ;;
    sync)
        windows_source=$(wslpath -u "$windows_source")
        # The branch that the Windows checkout is on: master, or the frozen one of a release.
        branch=$(git ls-remote --symref "$windows_source" HEAD | sed -n 's#^ref: refs/heads/\([^[:space:]]*\).*#\1#p')
        branch=${branch:-master}
        git fetch "$windows_source" "$branch"
        git switch "$branch" 2>/dev/null || git switch -c "$branch"
        exec git merge --ff-only FETCH_HEAD
        ;;
    build)
        exec python3 tools/tool.py swc "$@"
        ;;
    test)
        suite=${1:-compiler}
        if [ "$#" -gt 0 ]; then shift; fi
        exec python3 tools/host/linux-tests.py "$suite" --compiler "$swc/$configuration/swc" "$@"
        ;;
    exec) exec "$@" ;;
esac
'''


def main():
    parser = argparse.ArgumentParser(description=__doc__, epilog='Defaults: Ubuntu-24.04 and ~/swag/swc. Override with SWC_WSL_DISTRO and SWC_WSL_SOURCE.')
    parser.add_argument('--release', action='store_true', help='select the release compiler for test')
    parser.add_argument('action', nargs='?', default='shell', choices=('shell', 'sync', 'build', 'test', 'exec'))
    parser.add_argument('arguments', nargs=argparse.REMAINDER, help='suite and options for test, or command and arguments for exec')
    args = parser.parse_args()
    if sys.platform != 'win32':
        parser.error('this entry point opens WSL from Windows; use tools/tool.py inside Linux')
    if args.action == 'exec' and not args.arguments:
        parser.error('exec needs a command')
    if args.action in ('shell', 'sync') and args.arguments:
        parser.error(f'{args.action} does not accept extra arguments')
    root = Path(__file__).resolve().parents[2]
    command = ['wsl.exe', '--distribution', os.environ.get('SWC_WSL_DISTRO', 'Ubuntu-24.04'),
               '--exec', 'bash', '-c', SESSION, 'swag-linux',
               os.environ.get('SWC_WSL_SOURCE', ''), str(root),
               args.action, 'release' if args.release else 'devmode', *args.arguments]
    return subprocess.call(command)


if __name__ == '__main__':
    try:
        raise SystemExit(main())
    except OSError as error:
        print(f'cannot open Swag Linux: {error}', file=sys.stderr)
        raise SystemExit(1)
