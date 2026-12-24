"""Windows operations used by the repository command runner."""

import argparse
import os
import subprocess


def setup(root, arguments):
    parser = argparse.ArgumentParser(prog='tool.py setup')
    parser.parse_args(arguments)
    import winreg

    library = root / 'bin'
    # `swcs` finds the runtime and the modules from the directories above its own.
    directory = str(root / 'tools/compiler/swcs/.output/release')
    with winreg.CreateKeyEx(winreg.HKEY_CURRENT_USER, 'Environment', 0,
                           winreg.KEY_QUERY_VALUE | winreg.KEY_SET_VALUE) as registry:
        try:
            path, kind = winreg.QueryValueEx(registry, 'Path')
        except FileNotFoundError:
            path, kind = '', winreg.REG_EXPAND_SZ
        if kind not in (winreg.REG_SZ, winreg.REG_EXPAND_SZ):
            raise ValueError('the user PATH needs a string registry value')
        normalized = {os.path.normcase(os.path.normpath(item)) for item in path.split(';') if item}
        if os.path.normcase(os.path.normpath(directory)) not in normalized:
            existing = path.rstrip(';')
            winreg.SetValueEx(registry, 'Path', 0, kind, f'{existing};{directory}' if existing else directory)
    # setx also notifies other Windows processes of the user environment change.
    code = subprocess.call(['setx', 'SWAG_PATH', str(library)], stdout=subprocess.DEVNULL)
    if code == 0:
        print(f'Registered "{directory}" in the user PATH and set SWAG_PATH.')
        print('Restart the terminal to use the updated environment.')
    return code
