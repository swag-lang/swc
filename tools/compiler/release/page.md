The Swag compiler, its standard modules and its applications, for Windows and Linux on x86-64. Swag is pre-1.0: the
syntax and the libraries change often.

## Write programs in Swag

Download **`swag-{version}-windows-x86_64.zip`** or **`swag-{version}-linux-x86_64.tar.gz`**, extract it, open a terminal in the
folder, and run `.\swcs new script hello`, then `.\swcs hello.swgs` (`./swcs` on Linux). There is nothing else to install.

## Use the applications

Each one is an archive to extract and run. Its `README.md` says what the system needs.

| Application | |
| --- | --- |
| `swagscope` | Swag Scope shows files of many kinds |
| `swagcapture` | Swag Capture takes pictures of the screen |
| `swagvault` | Swag Vault keeps files in an encrypted drive. It installs the WinFsp driver on Windows, and needs `fuse3` on Linux |

The archives that end with `-devmode` hold the same programs with their runtime checks, slower, to report a problem.

## Known limits

Some native tests of the standard modules still fail on Windows with this compiler.
[backlog/std.compiler.md](https://github.com/swag-lang/swc/blob/master/backlog/std.compiler.md) lists them.
