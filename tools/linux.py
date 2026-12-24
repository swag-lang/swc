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
export SWAG_PATH="$source/bin"
swcs="$source/tools/compiler/swcs/.output"
export TMPDIR="$(dirname "$source")/tmp"
export PATH="$swcs/release:$PATH"
mkdir -p "$TMPDIR"
case "$action" in
    shell)
        printf 'Swag Linux: %s\nCompiler: %s\n' "$source" "$swcs/release/swcs"
        printf 'Build the compiler, also after a sync that changes it: python3 tools/tool.py swcs\n'
        printf 'Workspace commands: python3 tools/tool.py apps build swagscope\n'
        exec bash -i
        ;;
    sync)
        windows_source=$(wslpath -u "$windows_source")
        git fetch "$windows_source" master
        exec git merge --ff-only FETCH_HEAD
        ;;
    build)
        exec python3 tools/tool.py swcs "$@"
        ;;
    test)
        suite=${1:-compiler}
        if [ "$#" -gt 0 ]; then shift; fi
        exec python3 tools/linux-tests.py "$suite" --compiler "$swcs/$configuration/swcs" "$@"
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
    root = Path(__file__).resolve().parent.parent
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
