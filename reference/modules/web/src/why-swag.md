# What the compiler does

Swag is built for a loop: something writes a program, the compiler answers, and the program is
corrected until the answer is clean. This page shows what the compiler's answers look like and what it
refuses to let through. Every output below was produced by the compiler itself.

## It answers in a form a program can read

Each record is a plain ASCII line that starts in column one. The source line and the notes that
belong to it are indented beneath it, and every error carries a stable identifier in brackets.
There is no color, no animation and no layout, and no option changes that.

A call to a function that can fail, with nothing to handle the failure:

```swag
func parse(text: string)->s32 fail
{
    if text.count == 0
    {
        fail Swag.BaseError{"empty input"}
    }

    return 42
}

#main
{
    let value = parse("abc")
}
```

```text
e2.swgs:13:17-29: error[sema_err_fallible_call_requires_handler]: call to fallible function 'parse' needs 'try', 'catch', 'expect', or 'assume'
    let value = parse("abc")
e2.swgs:1:6-11: note: function 'parse' is declared here
    func parse(text: string)->s32 fail
help: use 'try' to propagate from a 'fail' function, 'catch' to recover locally, or 'expect' to stop on error
```

The error says what the site needs, the note points at the declaration that fixed the requirement,
and the help names the repairs. The same verbs and the same structure appear in every diagnostic, so
an agent that has read one has read them all. The identifier, here `sema_err_fallible_call_requires_handler`,
is what a test matches.

## It proves faults before the program runs

A division by zero that the compiler can see is an error, not a crash at runtime:

```swag
#main
{
    var total = 10
    let ratio = total / 0
}
```

```text
e3.swgs:4:23-24: error[safety_err_division_zero]: division by zero
    let ratio = total / 0
    4:25-26: zero divisor is here
    let ratio = total / 0
```

These static proofs, called sanity checks, also cover overflow, null dereference, constant
out-of-bounds access, reads of uninitialized storage, use after free and use after move. They cost
the program nothing, and they stay on in `release`.

## It rejects views that outlive their storage

Swag has one rule about memory: a view must not outlive the storage it views. A view is a pointer,
a slice, a `string`, an `any`, an interface, or a closure that captures by address. You write nothing
to get the rule. There are no lifetime parameters, no borrow sigils and no ownership annotations, and
the compiler infers what it needs from the code as written.

```swag
func firstTwo()->[..] const u8
{
    var buf: [4] u8
    return cast([..] const u8, buf)
}
```

```text
e1.swgs:4:5-11: error[sanity_err_borrow_escape]: borrowed data from local variable 'buf' escapes through a return value
    return cast([..] const u8, buf)
e1.swgs:3:9-12: note: borrow source 'buf' is declared here
    var buf: [4] u8
help: copy the data or keep 'buf' alive longer
```

The rule also covers a collection that is modified while it is being walked:

```swag
#import("core", location: "swag@std")
using Core

#main
{
    var names: Array!{String}
    names.add("Ada")

    for name in names
    {
        names.add("Linus")
    }
}
```

```text
e4.swgs:11:18-19: error[sanity_err_collection_mutated]: 'add' structurally modifies 'names' during its iteration
    names.add("Linus")
e4.swgs:9:17-22: note: 'names' is being iterated here
    for name in names
help: break out of the loop before calling 'add', or apply the changes after iteration
```

A rule a caller can switch off is not a guarantee, so the language separates what is always on from
what is a choice:

| Layer | Spelling | On in `release` | Cost |
|---|---|---|---|
| Borrow rules | part of the language | yes | none |
| Static sanity proofs | `#[Swag.Sanity]`, `buildCfg.sanityGuards` | yes | none |
| Runtime guards | `#[Swag.Safety]`, `buildCfg.safetyGuards` | no | measured per guard |

Three build configurations exist. `devmode` keeps the runtime guards with optimized code,
`release-safe` keeps them too, and `release` drops them for speed.

## Compile time is the same language

Swag has no template sub-language and no preprocessor. The compiler contains a JIT and runs your
functions while it builds your program. `#run` evaluates an ordinary function, `#assert` checks the
result before code generation starts, and `#static if` picks the code a type needs.

```swag
func buildMask(bitCount: u32)->u32
{
    return (1_u32 << bitCount) - 1
}

const LowByteMask = #run buildMask(8)
#assert(LowByteMask == 0xFF)

func describe!{T}()->string
{
    #static if #typeof(T).kind == .Struct
    {
        return "struct"
    }
    else
    {
        return "value"
    }
}

#assert(describe!{u32}() == "value")
```

Because the same code runs in both worlds there is nothing to translate. A lookup table, a type derived
from reflection or a registry built from attributes is a function you can read, step through and test
like any other. Macros are hygienic: code injected through a `#code` parameter resolves in the caller's
scope and cannot see the macro's own locals.

## Parallel work states what it shares

`parallel for` is a statement. It distributes independent iterations over the process worker pool and
returns once every one of them has finished. The capture list between the bars names what the body
reads and writes, so what the iterations share is on the page and not inferred.

```swag
var squares: [16] u64

parallel for |ref squares| index in 16
{
    squares[index] = index * index
}
```

The runtime provides tasks, groups, locks, conditions, semaphores, barriers and atomics, and the
language reference states the memory model: what a thread may assume about another's writes, which
edges establish happens-before, and that a data race is a defect and not a slow path.

## One executable, no external toolchain

`swc` contains its own x86-64 backend, optimizer, JIT and linkers for PE and ELF. It embeds no LLVM and
calls no assembler, and an installed Linux compiler needs no `cc` or external linker. One command builds
executables, shared libraries and static libraries, and `--os` selects the target.
[Measured, not claimed](performance.html) compares its compile times and its generated code with gcc,
clang, rustc and Go.

## Where Swag stops today

| Area | Today |
|---|---|
| Targets | x86-64 on Windows and Linux. No macOS and no ARM backend yet |
| Hosts | `swc` builds and runs on both Windows and Linux |
| Distribution | [Archives](https://github.com/swag-lang/swc/releases/latest) for Windows and Linux, with the sources of the standard modules |
| Stability | Syntax and library APIs can change between revisions |
| Memory proofs | The borrow rules reject escaping views and collections modified while they are walked. Heap use-after-free is proven for the common shapes and not yet for all of them, and the open cases are listed in the [compiler backlog](https://github.com/swag-lang/swc/blob/master/backlog/std.compiler.md) |
| Builds | A build keeps what it knows of the imports and the optimized code of the functions that did not change. It still checks and links the whole module |

The roadmap is public: every open item, with its evidence and the condition for closing it, lives in the
repository's [`backlog`](https://github.com/swag-lang/swc/tree/master/backlog) folder.
If this fits what you want from a language, [run a first program](getting-started.html) and then read the
[language tour](language.html#_001_002_language_tour_swg).
