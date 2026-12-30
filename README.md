<p align="center">
  <img src="site/imgs/swag_icon.png" alt="Swag" width="112" height="112">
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
[Measured, not claimed](reference/modules/web/src/performance.md).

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
| **A compiler that answers fast** | On four cores, `swc` builds a file of 4,000 functions in 0.09 s in release, against 2.86 s for rustc `-O`, 4.05 s for clang `-O2` and 10.2 s for gcc `-O2`. |
| **Generated code in range, with known gaps** | On 18 small kernels and 57 programs, `swc` has the best time on 56 of the 75, equal ones included, and is within 3 percent of it on 17 more. It trails by 9 percent on a sparse matrix solver and by 4 percent on an interpreter. The [measurements](reference/modules/web/src/performance.md) show each one. |
| **One language, two times** | `#run` executes ordinary functions at build time, reflection reads any type, and `#static if` picks the code it needs. There is no second language for metaprogramming. |
| **Safety you never write** | A view must not outlive the storage it reads, and the compiler infers that rule from your code. No lifetime parameters, no borrow sigils, no ownership annotations. Not every case is proven yet. |
| **Failure is in the signature** | `fail`, `try`, `catch` and `orelse`. An error cannot be forgotten, and there is no hidden control flow. |
| **Parallelism in the syntax** | `parallel for` distributes independent iterations over the worker pool. Its capture list states exactly what the body shares. |
| **Self-contained toolchain** | No LLVM, no assembler, no external linker. `swc syntax` and `swc sema` answer without code generation. |
| **Scripts and projects, one toolchain** | Run a `.swgs` file directly, or grow it into a workspace of modules that build into executables, shared libraries or static libraries. |
| **Built to be driven** | One plain ASCII line grammar, a stable identifier on every diagnostic, and cheap `syntax` and `sema` commands. People, scripts and AI agents read the same output. |
| **A language reference that runs** | The reference is written as Swag sources, and the compiler that publishes it parses, type-checks and tests them. |

The default build configuration is `release-safe`. It optimizes the program and keeps its runtime safety
checks. Choose `-bc devmode` for faster compilation or `-bc release` to optimize without runtime guards.
The borrow rules apply in all three configurations.

## Built with Swag

The compiler, the standard library and every shipped application are written in Swag.

- **Standard library**: collections, text and Unicode, files, JSON and serialization, networking,
  cryptography, a vector renderer, a 3D renderer, a desktop GUI toolkit, audio, video and TrueType fonts.
- **The compiler**: a [module of the standard library](std/modules/compiler) that other programs can embed.
- **Swag Scope**: a universal file viewer with 29 viewers, from PDF, DOCX and EPUB to images, video
  and hexadecimal, in one offline executable.
- **Swag Capture**: screen, window and area capture with an annotation editor.
- **Swag Vault**: encrypted containers mounted as drives, with hidden volumes.
- **Examples**: games, simulations and visualizations in single scripts, GUI, vector and GPU
  modules, and Advent of Code solutions for 2015 to 2024.

## Get started

Download the `swag` archive of your system, Windows or Linux on x86-64, from the
[latest release](https://github.com/swag-lang/swc/releases/latest). It holds the compiler, the runtime,
the standard modules and the examples. Extract it and add its folder to your `PATH`. The same page has
Swag Scope, Swag Capture and Swag Vault.

Desktop programs require a Vulkan 1.3 driver. On Windows they use DirectComposition presentation
from Windows 11 build 22000. On Linux they need X11 or XWayland and the packages
`libvulkan1 libxcursor1 libxtst6 libxkbcommon-x11-0`, `libfaudio0` for sound, and `libcurl4` for HTTP
(names of Debian and Ubuntu).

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
`swc examples/scripts/flappy.swgs`, or [read its source](examples/scripts/flappy.swgs).
`swc examples/scripts/shaders.swgs` draws six scenes with GPU shaders written in the same file, in Swag.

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
| [Getting started](reference/modules/web/src/getting-started.md), [scripting](reference/modules/web/src/swag-as-script.md), [what the compiler does](reference/modules/web/src/why-swag.md), [measurements](reference/modules/web/src/performance.md) | [`reference/modules/web/src`](reference/modules/web/src) |
| Language reference, executable and tested | [`reference/modules/language/src`](reference/modules/language/src) |
| Standard library guides and API comments | [`std/modules`](std/modules) |
| Design of the compiler | [`docs/design/compiler`](docs/design/compiler/README.md) |
| Design of the applications and the GUI | [`docs/design/silence`](docs/design/silence/README.md) |

With `swc` built, `python3 tools/tool.py docs` generates the site into `site`.

## Repository layout

| Path | Contents |
|---|---|
| [`std/modules/compiler/`](std/modules/compiler) | The compiler: language, backends, linkers, documentation and formatting |
| [`tools/compiler/swc/`](tools/compiler/swc) | The `swc` program over that module |
| [`runtime/`](runtime) | The runtime every program links against |
| [`std/`](std) | The standard modules |
| [`apps/`](apps) | Swag Scope, Swag Capture and Swag Vault |
| [`examples/`](examples) | Scripts and example modules |
| [`reference/`](reference) | The language reference and the website pages |
| [`tests/`](tests) | Compiler regression tests, by pipeline stage |
| [`tools/`](tools) | Build, test, packaging and maintenance |
| [`bench/`](bench) | Benchmarks and their reports |
| [`docs/`](docs) | Design specifications |
| [`backlog/`](backlog) | Unfinished work, one file per domain |

## Working on the repository

Work on this repository is often done with AI agents, and [`AGENTS.md`](AGENTS.md) holds the rules
they and human contributors follow. Compiler fixes start with a regression test at the narrowest
layer that can prove them.

## License

Swag is released under the [MIT License](LICENCE), except the Swag Vault application, which is under
the [GPL](apps/modules/swagvault/LICENCE.md). Third-party components and their notices are listed in
[`THIRDPARTY.md`](THIRDPARTY.md).
