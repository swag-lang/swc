# Contribute

Swag is developed in the open, and most of its changes are written by AI agents working under
written rules. Whether you are a person or an agent, the contract is the same: find the entry
that owns the work, change the narrowest layer that can prove it, and leave a test behind.

## Find the work

Every unfinished piece of work lives in one file per domain under
[`backlog/`](https://github.com/swag-lang/swc/tree/master/backlog), for example
`compiler.optimization.md`, `std.video.md` or `app.scope.pdf.md`. An entry has a stable
identifier such as `std.video.044` and four parts:

| Part | Content |
|---|---|
| Evidence | What was observed, with the numbers or the failing input |
| Intent or Next | The next useful action, including failed attempts that change it |
| Done when | The condition that deletes the entry |
| Related | Entries that constrain it |

Finished work is deleted from the backlog; Git is the history. A lead you cannot explain yet
still goes there, with its evidence, so it does not live in someone's head.

## Know the rules

[`AGENTS.md`](https://github.com/swag-lang/swc/blob/master/AGENTS.md) at the repository root is
the entry point, and it sends you to a skill under
[`.agents/skills/`](https://github.com/swag-lang/swc/tree/master/.agents/skills) for each kind of
change: modifying the codebase, choosing validation, writing idiomatic Swag, wording compiler
messages, designing a public module API, and the visual identity of pages and windows. Read the
skill before you change that kind of file. The rules are specific, for example how a diagnostic
is worded or which theme a golden image uses.

## Build and validate

Build the compiler first: [Build Swag from source](how-to-build-swag.html). Then pick the
validation from the behavior you changed, not from the size of the repository:

| You changed | Run |
|---|---|
| The lexer, parser or semantic analysis | The matching layer: `tools\unittests.bat dm lexer`, `parser` or `sema` |
| Code generation or the JIT | `tools\unittests.bat dm jit` or `native` |
| Compiler internals in C++ | `tools\unittests.bat dm cpp` |
| The language reference | `tools\reference.bat dm test` |
| A standard module or an application | `tools\std.bat` or `tools\apps.bat`, with `test` and the module name |
| Anything, as a final check | `tools\tests.bat dm`, the default campaign |

On Linux, the same launchers run through the shared engine:
`python3 tools/tool.py unittests dm sema`, `python3 tools/tool.py std test core`, and so on.
`tools/README.md` lists every launcher and the exact options.

## Write the test

A regression test belongs at the narrowest layer that can prove it. The compiler's own tests are
ordinary `.swg` files under `bin/unittests`, driven by `swc test`.

| Location | Proves |
|---|---|
| `bin/unittests/lexer`, `parser`, `sema` | Tokens, grammar, types, overloads, generics, attributes |
| `bin/unittests/errors/<stage>` | That a rejected program produces the expected diagnostic |
| `bin/unittests/jit`, `native` | Compile-time and native execution |
| `bin/unittests/safety`, `sanity` | Runtime guards and static fault proofs |
| `bin/unittests/workspace` | Workspace and module behavior |
| `src/Unittest` | C++ internals |
| A module's own `src/tests` | That module's behavior, run by its `test` command |

A successful test is a `#test` block. `#assert` proves a compile-time fact and `Swag.require`
proves behavior while the test runs:

```swag
#global private

#test
{
    const Expected = 42
    let value = 6 * 7

    #assert(Expected == 42)
    Swag.require(value == Expected)
}
```

A rejected program names the diagnostic it must produce, so the test reads the compiler's
stable identifier and not its wording:

```swag
#global private

0b__0     // swc-expected-error {{lex_err_consecutive_num_sep}}
```

Use `// swc-expected-error@+ {{id}}` when the diagnostic belongs to the next line.

Keep each test deterministic, focused on one concept and under 40 seconds. Tag image and text
comparisons with `#[Swag.TestTag("golden")]`, and tag tests that need a real window or an OpenGL
drawable with an `integration.` tag, since those run only when selected explicitly.
`--test-file <substring>` runs only the tests of matching files while keeping the whole module
available.

## Leave it better

Fixing a bug is not finished until a test fails without the fix. Keep a regression test after the
fix lands, delete the backlog entry it closes, and update the reference or the module's own help
when the behavior is part of the language or the API.
