# Getting started

You will have a Swag program running soon. First you get `swc`, the
compiler. Then you run a script, which is the fastest way to try the language, and
grow it into a project when you need one.

`Swag` is the language and `swc` is the compiler. Both Windows and Linux on x86-64
are supported, as hosts and as targets.

## 1. Get the compiler

Download the `swag` archive of your system from the [latest release](https://github.com/swag-lang/swc/releases/latest),
and extract it where you want to keep it. It holds `swc`, the runtime, the standard modules and the examples. `swc` contains its own linker, so there is nothing else to install.

Add the folder to your `PATH`, open a new terminal, then check the result:

```text
swc help
```

Keep `swc` in that folder: it finds `runtime` and `std` beside itself. On Linux, also set the `SWAG_PATH` variable
to this folder. Release 0.1.1200 needs it to find the standard modules when you start `swc` by its name.

On Linux, a program with a window also needs
X11 or XWayland, and the packages `libegl1 libgl1 libxcursor1 libxtst6 libxkbcommon-x11-0`. Sound needs `libfaudio0`.

To work on the compiler itself, see [Build Swag from source](how-to-build-swag.html).

## 2. Run a script

Create a standalone script and run it directly:

```text
swc new script hello
swc hello.swgs
```

`swc new script` adds the `.swgs` extension when it is omitted and never overwrites an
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

The `swag@std` location is the standard library that sits beside the compiler, which compiles
it from its sources. `swc` keeps the code of a script that ran, so the next run starts faster. The
[standard library](std.html) has modules for collections, files, text, JSON, networking,
graphics, audio, video and desktop interfaces.

## 4. Start a project

When a program has several modules, needs a native executable, or will be consumed by
another module, use a workspace:

```text
swc new module hello
swc run --workspace hello --workspace-module hello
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

A build writes its files in the `.output` directory of the workspace, grouped by module and configuration.
When nothing that a program comes from changed, the next build keeps its file and says that it is up to date.
`--rebuild` compiles it again.
The code that is kept for scripts is in a cache of your user, which `swc info` shows.

Add another module to the same workspace with `swc new module tools --workspace hello`.

## Choose a configuration

```text
swc build -w hello -m hello
swc build -w hello -m hello -bc devmode
swc build -w hello -m hello -bc release
swc build -w hello -m hello --debug
```

`devmode` is the default. It keeps safety and sanity checks while using optimized code,
so it is the right choice while you write the program. `release` drops the runtime
guards and favors speed. Neither emits debug information. Add `--debug` when a debugger
needs symbols and line mappings; the build then keeps its artifacts in a directory of
its own, so the plain build is never disturbed. Release 0.1.1200 has a known defect that can make some
`release` code wrong: compare a strange result with `devmode`. `swc help build` lists every option, and
`--show-config` prints the value of every option.

## Where to go next

- **Learn the language.** Take the [language tour](language.html#_001_002_language_tour_swg),
  then read the chapters in order or jump to the topic you need.
- **Find the command.** The [`swc` command-line reference](language.html#_001_004_swc_command_line_swg_The__swc__Command_Line)
  lists every command and option.
- **Organize a project.** Read about
  [workspaces and modules](language.html#_002_001_workspaces_modules_and_dependencies_swg_Workspaces_and_Modules).
- **Use the libraries.** Browse the [standard library](std.html) and the
  [runtime API](swag.runtime.html).
- **Read real code.** Run the programs under
  [`examples`](https://github.com/swag-lang/swc/tree/master/examples).
