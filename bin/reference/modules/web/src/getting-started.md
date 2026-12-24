# Getting started

You will have a Swag program running soon. First you get `swcs`, the
compiler. Then you run a script, which is the fastest way to try the language, and
grow it into a project when you need one.

`Swag` is the language and `swcs` is the compiler. Both Windows and Linux on x86-64
are supported, as hosts and as targets.

> NOTE:
> The repository publishes no binary release yet. `swcs` is written in Swag, so you first build
> `swc`, the earlier compiler in C++, which then builds `swcs`.

## 1. Get the compiler

Clone [swag-lang/swc](https://github.com/swag-lang/swc), then build the compiler for
your system.

**On Windows**, install Visual Studio 2026 or its Build Tools with the C++ desktop
workload, then build the release configuration and register the checkout:

```text
msbuild src/swc.sln /m /p:Configuration=Release /p:Platform=x64
python tools/tool.py swcs
python tools/tool.py setup
```

`python tools/tool.py setup` adds the compiler to your `PATH`. Open a new terminal afterward.

**On Linux**, install GCC 14 or later, build the compiler with the supplied script,
and register it in your shell profile. Run these from the repository root:

```text
python3 tools/tool.py compiler --build-dir "$HOME/swc-build/release" --configuration release
cp -a bin/runtime/. "$HOME/swc-build/release/runtime/"
python3 tools/tool.py swcs --base "$HOME/swc-build/release/swc"
python3 tools/tool.py setup --install --compiler "$PWD/tools/compiler/swcs/.output/release/swcs"
```

Open a new shell, then check the result:

```text
swcs help
```

GCC and MSVC are needed for this first build, not to use `swcs`. `swcs` contains its own PE and ELF linkers, so on Linux
an installed compiler needs no `cc`, assembler or external linker. On Windows it still reads the Windows SDK
import libraries, so keep the SDK installed. The
step-by-step build, including the pinned toolchain versions, is in
[Build Swag from source](how-to-build-swag.html).

## 2. Run a script

Create a standalone script and run it directly:

```text
swcs new script hello
swcs hello.swgs
```

`swcs new script` adds the `.swgs` extension when it is omitted and never overwrites an
existing file. The generated source is the whole program:

```swag
#main
{
    Swag.print("Hello, world!\n")
}
```

A script is compiled and executed through the JIT, so nothing is left beside the
source. It is the best way to experiment, and it can import the standard library, load
companion files and read command-line arguments. See
[Scripting with Swag](swag-as-script.html).

## 3. Use the standard library

Add one line at the top of the script to import a standard module:

```swag
#import("core", location: "swag@std")
using Core

#main
{
    var names: Array!{String}
    names.add("Ada")
    names.add("Grace")

    for name in names
    {
        Console.println("Hello, ", name, "!")
    }
}
```

The `swag@std` location is the standard library that sits beside the compiler. The
first run builds the module and caches the result, so later runs start quickly. The
[standard library](std.html) has modules for collections, files, text, JSON, networking,
graphics, audio, video and desktop interfaces.

## 4. Start a project

When a program has several modules, needs a native executable, or will be consumed by
another module, use a workspace:

```text
swcs new module hello
swcs run --workspace hello --workspace-module hello
```

The first command creates this source tree:

```text
hello/
`-- modules/
    `-- hello/
        |-- module.swg
        `-- src/
            `-- main.swg
```

`module.swg` runs at compile time and configures the module: its name, its backend, its
dependencies. It is written in Swag like everything else. The starter selects an
executable backend, and `src/main.swg` contains the same `#main` hook as the script.

Compilation keeps its generated files out of the way:

| Where | What it holds |
|---|---|
| `.output/` | Native artifacts and exported APIs, grouped by configuration |
| `.tmp/` | Intermediate compiler and native-tool files |
| Global dependency cache | Content-addressed artifacts shared by every workspace |

Add another module to the same workspace with `swcs new module tools --workspace hello`.

## Choose a configuration

```text
swcs build -w hello -m hello
swcs build -w hello -m hello -bc devmode
swcs build -w hello -m hello -bc release
swcs build -w hello -m hello --debug
```

`devmode` is the default. It keeps safety and sanity checks while using optimized code,
so it is the right choice while you write the program. `release` drops the runtime
guards and favors speed. Neither emits debug information. Add `--debug` when a debugger
needs symbols and line mappings; the build then keeps its artifacts in a directory of
its own, so the plain build is never disturbed. `swcs help build` lists every option, and
`--show-config` prints the resolved toolchain and output paths.

## Where to go next

- **Learn the language.** Take the [language tour](language.html#_001_002_language_tour_swg),
  then read the chapters in order or jump to the topic you need.
- **Find the command.** The [`swcs` command-line reference](language.html#_001_004_swcs_command_line_swg_The__swcs__Command_Line)
  lists every command and option.
- **Organize a project.** Read about
  [workspaces and modules](language.html#_002_001_workspaces_modules_and_dependencies_swg_Workspaces_and_Modules).
- **Use the libraries.** Browse the [standard library](std.html) and the
  [runtime API](swag.runtime.html).
- **Read real code.** Run the programs under
  [`bin/examples`](https://github.com/swag-lang/swc/tree/master/bin/examples).
