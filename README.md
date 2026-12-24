<p align="center">
  <img src="bin/help/imgs/swag_icon.png" alt="Swag" width="112" height="112">
</p>

<h1 align="center">Swag</h1>

<p align="center"><strong>A systems language that runs while it compiles.</strong></p>

<p align="center">
  Native x86-64 for Windows and Linux · compile-time execution · memory safety without annotations
</p>

---

> **Work in progress.** Swag is pre-1.0 and everything here is under active work: the language,
> the compiler, the libraries, the applications and this documentation. Syntax and APIs change
> between revisions, the repository publishes no binary release, and some results are still being
> measured. Open work, with its evidence, is listed in [`backlog/`](backlog).

Swag compiles to native code with its own backend and its own linker, and the compiler can run
your code while it builds it. The functions you write for the program are the functions you call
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

Save it as `demo.swgs` and run `swcs demo.swgs`. There is no project, no build step and no binary
left behind.

## Why Swag

| | |
|---|---|
| **A compiler that answers fast** | On a file of 4,000 functions, `swc`, the compiler in C++ that `swcs` replaces, takes 2.8 s in release against 4.7 s for rustc `-O`, 6.3 s for clang `-O2` and 15.8 s for gcc `-O2`. The backend, optimizer, JIT and linkers of `swcs` are inside it too. |
| **Generated code in range, with known gaps** | Level with gcc `-O2` on several kernels, and behind on others, such as small structs passed by value and matrix loops. Each gap is measured and recorded in the [optimization backlog](src/backlog/compiler.optimization.md). |
| **One language, two times** | `#run` executes ordinary functions at build time, reflection reads any type, and `#static if` picks the code it needs. There is no second language for metaprogramming. |
| **Safety you never write** | A view must not outlive the storage it reads, and the compiler infers that rule from your code. No lifetime parameters, no borrow sigils, no ownership annotations. |
| **Failure is in the signature** | `fail`, `try`, `catch` and `orelse`. An error cannot be forgotten, and there is no hidden control flow. |
| **Parallelism in the syntax** | `parallel for` distributes independent iterations over the worker pool. Its capture list states exactly what the body shares. |
| **Self-contained toolchain** | No LLVM, no assembler, and on Linux no external linker. `swcs syntax` and `swcs sema` answer without code generation. |
| **Scripts and projects, one toolchain** | Run a `.swgs` file directly, or grow it into a workspace of modules that build into executables, shared libraries or static libraries. |
| **Built to be driven** | One plain ASCII line grammar, a stable identifier on every diagnostic, and cheap `syntax` and `sema` commands. People, scripts and AI agents read the same output. |
| **A language reference that runs** | Every example in the reference is parsed, type-checked and executed by the compiler that publishes it, so the documentation cannot drift from the language. |

Two build configurations cover most needs. `devmode` (the default) keeps safety and sanity checks
with optimized code, and `release` drops the runtime guards for speed. The borrow rules apply in
both.

## Built with Swag

The standard library and every shipped application are written in Swag.

- **Standard library**: collections, text and Unicode, files, JSON and serialization, networking,
  cryptography, a vector renderer, a desktop GUI toolkit, audio, video and TrueType fonts.
- **Swag Scope**: a universal file viewer with 25 viewers, from PDF, DOCX and EPUB to images, video
  and hexadecimal, in one offline executable.
- **Swag Capture**: screen, window and area capture with an annotation editor.
- **Swag Vault**: encrypted containers mounted as drives, with hidden volumes.
- **Examples**: games, simulations and visualizations in single scripts, GUI, vector and OpenGL
  modules, and Advent of Code solutions for 2015 to 2024.

## Get started

`swcs` is written in Swag, and the repository publishes no binary release yet. You first build `swc`, the
earlier compiler in C++, which then builds `swcs`. Windows and Linux on x86-64 are supported as hosts and as
targets.

**Linux** needs GCC 14 or later. Run these from the repository root:

```sh
python3 tools/tool.py compiler --build-dir "$HOME/swc-build" --configuration release --cxx g++-14
cp -a bin/runtime/. "$HOME/swc-build/release/runtime/"
python3 tools/tool.py swcs --base "$HOME/swc-build/release/swc"
python3 tools/tool.py setup --install --compiler "$PWD/tools/compiler/swcs/.output/release/swcs"
```

**Windows** needs Visual Studio 2026 or its Build Tools with the C++ desktop workload, and run these from the repository root:

```bat
python tools/tool.py compiler --configuration release
python tools/tool.py swcs
python tools/tool.py setup
```

Open a new terminal, then:

```text
swcs new script hello
swcs hello.swgs
```

When the program outgrows a script, create a workspace:

```text
swcs new module hello
swcs run --workspace hello --workspace-module hello
```

Run `swcs help` for every command. Try a real program with `swcs bin/examples/scripts/snake.swgs`,
or read the [Flappy Bird script](bin/examples/scripts/flappy.swgs), a complete game in one file.

## Documentation

The documentation is generated from this repository, and its sources are the files to edit.

| Read | Source |
|---|---|
| Landing page, getting started, scripting, build and test guides | [`bin/reference/modules/web/src`](bin/reference/modules/web/src) |
| Language reference, executable and tested | [`bin/reference/modules/language/src`](bin/reference/modules/language/src) |
| Standard library guides and API comments | [`bin/std/modules`](bin/std/modules) |
| Runtime | [`bin/runtime`](bin/runtime) |
| Open work, with evidence and acceptance criteria | [`backlog`](backlog) |

Generate the site into `bin/help` with `python tools/tool.py docs dm` on Windows or
`python3 tools/tool.py docs dm` on Linux. See the [tool guide](tools/README.md) for all commands.

## Repository layout

| Path | Contents |
|---|---|
| [`src/`](src) | The compiler: language pipeline, native and JIT backend, documentation and formatting |
| [`bin/runtime/`](bin/runtime) | The runtime every program links against |
| [`bin/std/`](bin/std) | The standard modules |
| [`bin/apps/`](bin/apps) | Swag Scope, Swag Capture and Swag Vault |
| [`bin/examples/`](bin/examples) | Scripts and example modules |
| [`bin/reference/`](bin/reference) | The language reference and the website pages |
| [`bin/unittests/`](bin/unittests) | Compiler regression tests, by pipeline stage |
| [`bin/help/`](bin/help) | Generated documentation site |
| [`tools/`](tools) | Build, test, packaging, maintenance and benchmarks |
| [`docs/`](docs) | Design specifications and measurement reports |
| [`backlog/`](backlog) | Unfinished work, one file per domain |

## Status

Swag is a pre-1.0 language and the whole repository is a work in progress. Syntax and library APIs can change between
revisions, and there are no macOS or ARM backends yet. The roadmap lives in [`backlog/`](backlog),
one file per domain, with the evidence behind every entry.

## Working on the repository

Work on this repository is often done with AI agents, and [`AGENTS.md`](AGENTS.md) holds the rules
they and human contributors follow. Compiler fixes start with a regression test at the narrowest
layer that can prove them.

## License

Swag is released under the [MIT License](LICENCE). Third-party components and their notices are
listed in [`bin/THIRDPARTY.md`](bin/THIRDPARTY.md).
