<html>
<div class="hero">
    <div class="hero-lockup">
        <img src="imgs/swag_mark.svg" alt="" width="86" height="86">
        <h1 class="hero-word">SWAG</h1>
    </div>
    <p class="hero-line">A native language whose compiler answers in milliseconds and refuses what it cannot prove safe.</p>
    <div class="hero-actions">
        <div class="round-button"><a href="getting-started.html">Run your first program</a></div>
        <div class="round-button"><a href="why-swag.html">What the compiler does</a></div>
    </div>
</div>
</html>

Swag compiles to x86-64 machine code for Windows and Linux with a toolchain that fits in one
executable: parser, type checker, optimizer, native backend, JIT, and the PE and ELF linkers. The
same compiler runs your code while it builds it, so constants, generated declarations, tests and
scripts use the language the program is written in.

Swag is designed for the way software is written now. A program is often produced by an agent,
checked by a compiler, and corrected in a loop. In that loop the language is judged by three things:
how quickly the compiler answers, how much it rejects before the program runs, and whether its
answer can be read by a machine. Those are the three things Swag is built around.

## What sets it apart

<html>
<div class="feature-grid">
    <section class="feature-item">
        <h3>A compiler built for the loop</h3>
        <p>One self-contained binary. A small module builds in about 0.2 s, an unchanged rebuild takes milliseconds, and <code>syntax</code> and <code>sema</code> answer without generating code. <a href="performance.html">See the measurements.</a></p>
    </section>
    <section class="feature-item">
        <h3>Diagnostics a machine can read</h3>
        <p>Every record is one plain ASCII line with a stable identifier, followed by its notes and its help. No color, no layout, no wrapping. An agent parses the answer the same way every time.</p>
    </section>
    <section class="feature-item">
        <h3>Memory safety without annotations</h3>
        <p>A view must not outlive the storage it reads. The compiler infers that from the code as written, with no lifetime parameters, borrow sigils or ownership markers, and it enforces it in every build configuration.</p>
    </section>
    <section class="feature-item">
        <h3>Failure the caller must answer</h3>
        <p>A function that can fail says <code>fail</code>, and a call to it needs <code>try</code>, <code>catch</code>, <code>expect</code> or <code>assume</code>. Generated code cannot silently drop an error.</p>
    </section>
    <section class="feature-item">
        <h3>Compile time is the same language</h3>
        <p><code>#run</code> evaluates ordinary functions, <code>#ast</code> turns a string into declarations, and <code>#message</code> lets a module inspect the functions and types the compiler sees. There is no second language for metaprogramming.</p>
    </section>
    <section class="feature-item">
        <h3>Tests are part of the source</h3>
        <p>A <code>#test</code> block runs through the JIT and through the native backend, so every test also compares the two. The language reference itself is a test suite.</p>
    </section>
    <section class="feature-item">
        <h3>Parallel work you can read</h3>
        <p><code>parallel for</code> distributes independent iterations over the worker pool, and its capture list says what the body shares. The memory model is written down, down to what a join guarantees.</p>
    </section>
    <section class="feature-item">
        <h3>A whole stack, already written</h3>
        <p>More than a million lines of Swag: collections, JSON, networking, cryptography, a vector renderer, a GUI toolkit, audio, video and PDF engines, and three desktop applications.</p>
    </section>
</div>
</html>

## The compiler's answer

This program returns a view of storage that dies with the function:

```swag
func firstTwo()->[..] const u8
{
    var buf: [4] u8
    return cast([..] const u8, buf)
}
```

`swc` refuses it, in lines that a person or a program can act on:

```text
e1.swgs:4:5-35: error[sanity_err_borrow_escape]: borrowed data from local variable 'buf' escapes through a return value
    return cast([..] const u8, buf)
e1.swgs:3:9-12: note: borrow source 'buf' is declared here
    var buf: [4] u8
help: copy the data or keep 'buf' alive longer
```

The location, the identifier, the origin of the borrow and the repair are separate fields. The
identifier is stable, so a test, a script or an agent matches it and not the wording.
[More examples](why-swag.html) show an ignored error, a division by zero and a collection
modified during iteration.

## One screen of Swag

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

Save it as `demo.swgs` and run `swc demo.swgs`. There is no project and no binary left behind.

## Choose your path

<html>
<div class="doc-grid">
    <a class="doc-card" href="getting-started.html">
        <span class="doc-card-label">Start</span>
        <strong>Run a first program</strong>
        <span>Build <code>swc</code>, write a script, then grow it into a workspace.</span>
    </a>
    <a class="doc-card" href="why-swag.html">
        <span class="doc-card-label">Decide</span>
        <strong>See what the compiler does</strong>
        <span>Real diagnostics, compile-time execution, and the limits that remain.</span>
    </a>
    <a class="doc-card" href="performance.html">
        <span class="doc-card-label">Measure</span>
        <strong>Read the measurements</strong>
        <span>Compile times and generated-code speed against gcc, clang, rustc and Go, including where Swag trails.</span>
    </a>
    <a class="doc-card" href="language.html">
        <span class="doc-card-label">Learn</span>
        <strong>Read the executable language reference</strong>
        <span>Take the tour, then use the chapters as syntax and behavior reference.</span>
    </a>
    <a class="doc-card" href="std.html">
        <span class="doc-card-label">Build</span>
        <strong>Use the standard library</strong>
        <span>Collections, files, networking, graphics, audio, video and a desktop GUI.</span>
    </a>
    <a class="doc-card" href="swag-as-script.html">
        <span class="doc-card-label">Automate</span>
        <strong>Run Swag as a script</strong>
        <span>Use a <code>.swgs</code> file, load companion sources, and import compiled dependencies.</span>
    </a>
    <a class="doc-card" href="applications.html">
        <span class="doc-card-label">Explore</span>
        <strong>See what is built with it</strong>
        <span>Three desktop applications and a shelf of games and demonstrations.</span>
    </a>
    <a class="doc-card" href="how-to-build-swag.html">
        <span class="doc-card-label">Install</span>
        <strong>Build the compiler from source</strong>
        <span>Compile <code>swc</code> on Windows or Linux and register it.</span>
    </a>
</div>
</html>

## See a complete program

The [Flappy Bird walkthrough](flappy.html) explains a single-file game that imports the GUI,
Pixel, Core and Audio modules and runs as a script. More runnable programs live in the
repository's [examples tree](https://github.com/swag-lang/swc/tree/master/bin/examples).

> WARNING:
> Swag is pre-1.0 and under active development. It targets x86-64 on Windows and Linux. The
> repository publishes no binary release yet, so you build `swc` from source, and source
> compatibility can change between revisions.

> NOTE:
> This website is generated by `swc doc` from Markdown, Swag source and API comments. The
> maintained sources live under `bin/reference`, `bin/runtime`, `bin/std` and `bin/examples`.
