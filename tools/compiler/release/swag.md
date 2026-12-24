# Swag {version}

This is the Swag compiler, `swc`, with everything it needs: the runtime, the standard modules, the examples, the
sources of the applications, the language reference and the help pages. There is nothing else to install: no C compiler,
no linker and no SDK.

## Run a first program

Open a terminal in this folder.

On Windows:

```text
.\swc new script hello
.\swc hello.swgs
.\swc examples\scripts\flappy.swgs
```

On Linux:

```text
./swc new script hello
./swc hello.swgs
./swc examples/scripts/flappy.swgs
```

The first run of a program that uses the standard modules takes a few seconds more than the next ones.

To use `swc` from any folder, add this one to your `PATH`. Do not move `swc` out of it: the compiler finds `runtime` and
`std` beside itself.

## Build a native program

```text
swc new module hello
swc run --workspace hello --workspace-module hello
swc build --workspace hello -bc release
```

The program is in `hello/.output/hello/executable/release/x86_64`. To build an application of this folder, run
`swc build --workspace apps --workspace-module swagscope -bc release`.

## What is in this folder

| Path | Content |
| --- | --- |
| `swc` | The compiler |
| `devmode/swc` | The same compiler with its internal checks, slower, to report a problem of the compiler |
| `runtime`, `std` | The runtime and the standard modules |
| `examples` | Scripts and programs to read and run |
| `apps` | The sources of Swag Scope, Swag Capture and Swag Vault |
| `help` | The documentation: open `help/index.html` in a browser |
| `reference`, `unittests` | The language reference as programs, and the tests of the language |

On Linux, a program with a window needs X11 or XWayland and the packages `libegl1 libgl1 libxcursor1 libxtst6
libxkbcommon-x11-0`, and `libfaudio0` for sound (names of Debian and Ubuntu).
