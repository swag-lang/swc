<p align="center">
  <img src="bin/help/imgs/swag_icon.png" alt="Swag" width="112" height="112">
</p>

<h1 align="center">Swag</h1>

<p align="center"><strong>A systems language that runs while it compiles.</strong></p>

<p align="center">
  Native x86-64 for Windows and Linux · compile-time execution · memory safety without annotations
</p>

---

> [!WARNING]
> **Work in progress.** Swag is pre-1.0: the language, the compiler, the libraries, the applications and
> this documentation all change often, and source compatibility can break from one revision to the next.
> There is no macOS or ARM backend yet. Open work is listed, with its evidence, in [`backlog/`](backlog).

Swag compiles to native code with its own backend and its own linker, and its compiler, `swc`, is
written in Swag. It can run your code while it builds it. The functions you write for the program are the functions you call
at compile time. Constants, generated declarations, tests, scripts and the program itself share
one language, one type system and one error model.

Swag is built for a world where agents write the code. What matters then is not how nice the
syntax is to type, but how fast the compiler answers, how fast the program runs, and how much the
compiler refuses to let through. The measurements, including the kernels where gcc, clang and rustc
generate faster code, are in
[Measured, not claimed](bin/reference/modules/web/src/performance.md).

```swag
// Evaluated by the compiler, with the same function the program calls.
func buildMask(bitCount: u32)->u32
{
    return (1_u32 << bitCount) - 1
}

const LowByteMask = #run buildMask(8)
#assert(LowByteMask == 0xFF)

// A function that can fail says so, and the caller has to answer.
func divide(numerator, denominator: s32)->s32 fail
{
    if denominator == 0
    {
        fail Swag.BaseError{"division by zero"}
    }

    return numerator / denominator
}

#main
{
    // Independent iterations, and a visible list of what the body touches.
    var squares: [16] u64
    parallel for |ref squares| index in 16
    {
        squares[index] = index * index
    }

    let ratio = catch divide(12, 0) orelse -1
    Swag.print("squares[15] = ", squares[15], ", ratio = ", ratio, "\n")
}
```

Save it as `demo.swgs` and run `swc demo.swgs`. There is no project, no build step and no binary
left behind.

## Why Swag

| | |
|---|---|
| **A compiler that answers fast** | On four cores, `swc` builds a file of 4,000 functions in 0.15 s in release, against 4.1 s for rustc `-O`, 6.5 s for clang `-O2` and 18.6 s for gcc `-O2`. |
| **Generated code in range, with known gaps** | On a set of small kernels, `swc` is level with gcc, clang and rustc or ahead on most, and behind on others such as Mandelbrot and N-body. The [measurements](bin/reference/modules/web/src/performance.md) show each one. |
| **One language, two times** | `#run` executes ordinary functions at build time, reflection reads any type, and `#static if` picks the code it needs. There is no second language for metaprogramming. |
| **Safety you never write** | A view must not outlive the storage it reads, and the compiler infers that rule from your code. No lifetime parameters, no borrow sigils, no ownership annotations. Not every case is proven yet. |
| **Failure is in the signature** | `fail`, `try`, `catch` and `orelse`. An error cannot be forgotten, and there is no hidden control flow. |
| **Parallelism in the syntax** | `parallel for` distributes independent iterations over the worker pool. Its capture list states exactly what the body shares. |
| **Self-contained toolchain** | No LLVM, no assembler, no external linker. `swc syntax` and `swc sema` answer without code generation. |
| **Scripts and projects, one toolchain** | Run a `.swgs` file directly, or grow it into a workspace of modules that build into executables, shared libraries or static libraries. |
| **Built to be driven** | One plain ASCII line grammar, a stable identifier on every diagnostic, and cheap `syntax` and `sema` commands. People, scripts and AI agents read the same output. |
| **A language reference that runs** | The reference is written as Swag sources, and the compiler that publishes it parses, type-checks and tests them. |

There are three build configurations. `devmode` (the default) keeps the safety checks with optimized
code, `release` drops the runtime guards for speed, and `release-safe` keeps them in an optimized build.
The borrow rules apply in all of them.

## Built with Swag

The compiler, the standard library and every shipped application are written in Swag.

- **Standard library**: collections, text and Unicode, files, JSON and serialization, networking,
  cryptography, a vector renderer, a 3D renderer, a desktop GUI toolkit, audio, video and TrueType fonts.
- **The compiler**: a [module of the standard library](bin/std/modules/compiler) that other programs can embed.
- **Swag Scope**: a universal file viewer with 29 viewers, from PDF, DOCX and EPUB to images, video
  and hexadecimal, in one offline executable.
- **Swag Capture**: screen, window and area capture with an annotation editor.
- **Swag Vault**: encrypted containers mounted as drives, with hidden volumes.
- **Examples**: games, simulations and visualizations in single scripts, GUI, vector and OpenGL
  modules, and Advent of Code solutions for 2015 to 2024.

## Get started

Download the `swag` archive of your system, Windows or Linux on x86-64, from the
[latest release](https://github.com/swag-lang/swc/releases/latest). It holds the compiler, the standard
modules, the examples and the help pages. Extract it and add its folder to your `PATH`. The same page has
Swag Scope, Swag Capture and Swag Vault, and lists the known limits of the release.

On Linux, also set the `SWAG_PATH` variable to that folder: release 0.1.1200 needs it to find the standard
modules when you start `swc` by its name. A program with a window needs X11 or XWayland and the packages
`libegl1 libgl1 libxcursor1 libxtst6 libxkbcommon-x11-0`, and `libfaudio0` for sound (names of Debian and
Ubuntu).

Open a new terminal, then:

```text
swc new script hello
swc hello.swgs
```

When the program outgrows a script, create a workspace:

```text
swc new module hello
swc run --workspace hello --workspace-module hello
```

Run `swc help` for every command. In the extracted folder, try a complete game with
`swc examples/scripts/flappy.swgs`, or [read its source](bin/examples/scripts/flappy.swgs).

### Build the compiler from source

With Git and Python 3.9 or later, clone this repository and build `swc` from its last release. No C or C++
compiler is needed. Use `python` on Windows and `python3` on Linux:

```sh
python3 tools/tool.py swc
```

[tools/README.md](tools/README.md) describes that cycle and every other repository command.

## Documentation

The documentation is generated from this repository, and its sources are the files to edit.

| Read | Source |
|---|---|
| [Getting started](bin/reference/modules/web/src/getting-started.md), [scripting](bin/reference/modules/web/src/swag-as-script.md), [what the compiler does](bin/reference/modules/web/src/why-swag.md), [measurements](bin/reference/modules/web/src/performance.md) | [`bin/reference/modules/web/src`](bin/reference/modules/web/src) |
| Language reference, executable and tested | [`bin/reference/modules/language/src`](bin/reference/modules/language/src) |
| Standard library guides and API comments | [`bin/std/modules`](bin/std/modules) |
| Design of the compiler | [`docs/design/compiler`](docs/design/compiler/README.md) |
| Design of the applications and the GUI | [`docs/design/silence`](docs/design/silence/README.md) |

With `swc` built, `python3 tools/tool.py docs` generates the site into `bin/help`.

## Repository layout

| Path | Contents |
|---|---|
| [`bin/std/modules/compiler/`](bin/std/modules/compiler) | The compiler: language, backends, linkers, documentation and formatting |
| [`tools/compiler/swc/`](tools/compiler/swc) | The `swc` program over that module |
| [`bin/runtime/`](bin/runtime) | The runtime every program links against |
| [`bin/std/`](bin/std) | The standard modules |
| [`bin/apps/`](bin/apps) | Swag Scope, Swag Capture and Swag Vault |
| [`bin/examples/`](bin/examples) | Scripts and example modules |
| [`bin/reference/`](bin/reference) | The language reference and the website pages |
| [`bin/unittests/`](bin/unittests) | Compiler regression tests, by pipeline stage |
| [`tools/`](tools) | Build, test, packaging and maintenance |
| [`bench/`](bench) | Benchmarks and their reports |
| [`docs/`](docs) | Design specifications and campaign reports |
| [`backlog/`](backlog) | Unfinished work, one file per domain |
| [`src/`](src) | The previous compiler, in C++: a fallback until it is removed |

## Working on the repository

Work on this repository is often done with AI agents, and [`AGENTS.md`](AGENTS.md) holds the rules
they and human contributors follow. Compiler fixes start with a regression test at the narrowest
layer that can prove them.

## License

Swag is released under the [MIT License](LICENCE), except the Swag Vault application, which is under
the [GPL](bin/apps/modules/swagvault/LICENCE.md). Third-party components and their notices are listed in
[`bin/THIRDPARTY.md`](bin/THIRDPARTY.md).
