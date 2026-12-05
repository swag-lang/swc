# Test and improve the compiler

A compiler is only as good as the tests that keep it honest, and Swag's tests are
Swag. A regression test is a small `.swg` file, run by the compiler it checks, with no
framework to learn. Fixing a bug starts by writing the smallest program that proves it.

Compiler regressions belong at the narrowest layer that can prove them. Swag's
source tests are normal `.swg` files driven by `swc test`; the repository tools
select the appropriate stage, configuration, JIT path, or native path. Start with
[Build Swag from source](how-to-build-swag.html) if you do not have a compiler yet.

## Choose the test boundary

| Location | Use it for | Runner |
|---|---|---|
| `bin/unittests/lexer` | Tokens, trivia, escapes, and literal scanning | `tools\unittests.bat dm lexer` |
| `bin/unittests/parser` | Grammar and source structure | `tools\unittests.bat dm parser` |
| `bin/unittests/sema` | Types, overloads, generics, attributes, and semantic rules | `tools\unittests.bat dm sema` |
| `bin/unittests/errors/<stage>` | Expected diagnostics at a compiler stage | Matching stage runner |
| `bin/unittests/jit` | Compile-time and in-memory execution | `tools\unittests.bat dm jit` |
| `bin/unittests/safety` | Runtime safety guards | `tools\unittests.bat dm safety` |
| `bin/unittests/sanity` | Static and lifecycle sanity analysis | `tools\unittests.bat dm sanity` |
| `bin/unittests/native` | Encoding, linking, and native execution | `tools\unittests.bat dm native` |
| `src/Unittest` | C++ internals and PDB consumer checks | `tools\unittests.bat dm cpp` |

Do not add a source test for a command-line, linker, backend, runtime, or
internal-only behavior when its real boundary has a dedicated harness.

## Write a successful source test

Keep the file focused and deterministic. `#assert` proves compile-time facts;
`Swag.assert` proves behavior while a `#test` function executes:

```swag
#global private

#test
{
    const Expected = 42
    let value = 6 * 7

    #assert(Expected == 42)
    Swag.assert(value == Expected)
}
```

During iteration, `--test-file <substring>` keeps the whole module available but executes only
the `#test` functions declared in matching source paths. Repeat the option to select several test
files. Do not use `--file-filter` for a module test: it removes non-matching implementation files
from the compiler input.

Use `#[Swag.TestTag("golden")]` on every `#test` that records or compares a text or image golden.
`--test-tag golden` selects that category independently of filenames and assertion helpers.
Positive tags form a union; `--test-tag !golden` excludes that category, with exclusions taking precedence.
Exclusions alone preserve the ordinary selection and never enable `integration.*`. Combining
`--test-file` and `--test-tag` requires both to match.
Tests must be headless by default. A test that requires a real OpenGL drawable or a host window
uses an `integration.` tag, such as `integration.renderer.opengl` or
`integration.host.windows`. Those tests run only when their tag is explicitly selected. Run the
ordinary campaign first, then `tools\integrations.bat opengl`,
`tools\integrations.bat windows`, and `tools\integrations.bat smoke` on an interactive host.

The default `test` command runs `#test` functions through both the JIT and
native backend. A layer runner narrows those paths when the layer itself is the
subject.

## Match an expected diagnostic

Put rejected programs under the matching `bin/unittests/errors` stage. Match
the stable diagnostic identifier at the source location that proves the error:

```swag
#global private

0b__0     // swc-expected-error {{lex_err_consecutive_num_sep}}
```

Use `// swc-expected-error@+ {{diagnostic_id}}` when the diagnostic belongs to
the next line. Run with `--verbose-verify` while diagnosing a match that the
harness normally consumes.

## Run the test

Build the `DevMode|x64` compiler first, then run the narrow layer:

```text
tools\unittests.bat dm sema
```

Before submitting a compiler change, follow the validation sequence in the
repository's `AGENTS.md`. The common aggregate commands are:

```text
tools\tests.bat dm
```

The batch campaign runs the default suite once. Run it again with `-bc release`
to validate the release language configuration.

## Keep failures reviewable

- Add one regression concept per small file or clearly named group.
- Keep every individual test below 40 seconds, excluding compiler build time.
- Avoid external services, user-specific paths, timing assumptions, and random
  input without a recorded seed.
- Keep passing tests silent; use temporary `Swag.print` calls only while debugging.
- After a change that can affect shared rendering output, run
  `tools\goldens.bat dm test`; it runs every golden-tagged test and reports all generated
  `.actual.txt` and `.actual.png` files without accepting them.
- Review any `*.actual.txt` snapshot before accepting it with
  `tools\goldens.bat accept`.
- Retain a regression test after the compiler fix lands.

The executable [language reference](language.html) is also a regression suite,
but it should teach supported behavior. Put edge cases and rejected forms in
`bin/unittests` unless they materially improve the explanation.
