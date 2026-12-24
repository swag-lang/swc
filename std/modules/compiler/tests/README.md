# Compiler tests

The sources under test are short texts, so they are string literals in the test that uses them.
There are no fixture files.

- `cases/functional/lexer.swg`: names, symbols, positions, flags, reuse of a unit.
- `cases/functional/lexer.numbers.swg`, `lexer.strings.swg`, `lexer.trivia.swg`: each family of
  tokens with its messages. Trivia covers comments, byte order marks, invalid bytes and `#global if`.
- `cases/functional/lexer.robustness.swg`: properties that hold for any bytes. It truncates and
  damages one sample, always the same way, and compares the tokens with a byte by byte reader of
  blanks, comments and strings. It also moves tokens across vector boundaries.
- `cases/functional/parser.swg`: tree shapes, recovery, any cut of a sample, endless nesting.
- `cases/functional/keywords.swg`: every reserved word and symbol of `TokenKind`.
- `cases/functional/x64encoder.swg`: instruction bytes, as the GNU assembler writes them.
- `cases/functional/jit*.swg`: compiled code, called with both calling conventions and with few or no
  registers. `jitfuzz.swg` compares random programs with the reference interpreter of `helpers/`.
  `jitloops.swg` and `jittotals.swg` do the same with random loops that a vector unit can run.
- `cases/functional/ir*.swg`, `interpreter.swg`: verifier, printer, optimizer and interpreter.
  `irpipeline.swg` runs random programs through the optimizer and the JIT, and compares them with the
  reference interpreter on their original form.
- `cases/functional/irproofs.swg`: the tests that the optimizer removes, and near ones that must still stop the program.
  Random functions of `helpers/irguards.swg` stop with the same test before and after.
- `cases/functional/irstability.swg`: the optimizer answers the same whatever it did before, and long
  chains of blocks end.
- `cases/functional/semantic.*.swg`: small programs from their text to their output or their
  messages. `expectOutput` runs each one in the interpreter and in the JIT, optimized or not.
- `cases/functional/elf.*.swg`, `native.swg`: the files that `buildNative` writes, read back by
  `helpers/elfreader.swg`, and the options it refuses.
- `cases/functional/runtime.swg`: the printing functions of the native runtime.
- `cases/functional/native.*.linux.swg`: executables and libraries that run in a temporary directory, including random
  programs compared with the interpreter. Only Linux runs them.
- `cases/functional/format.*.swg`: one file for each family of options of the formatter, from a previous
  formatter. An expected text must also stay as it is when it is formatted again.
- `cases/functional/doc.*.swg`: the pages of an API, of Markdown and of examples, with one test for each defect
  that the generator corrects. `helpers/doc.swg` makes a page
  from a few lines of source.
- `cases/functional/driver*.swg`: the commands on sources and modules in memory or in a temporary
  directory, with their records.
- `cases/functional/driver.import.swg`: programs made of several modules. It checks which names each module
  sees, the messages for the others, and the order in which the modules start and stop.
- `cases/functional/sourcefile.swg`, `diagnostics.swg`: text ownership, locations, message templates.

`helpers/lexer/helpers.swg` holds the shared checks. `requireDiagnostic` compares the identifier, the
range and the whole text of a message: a reworded message must be reworded there too.

Add a text that broke the lexer to the file of its family, as the smallest text that shows it.
