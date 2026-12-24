# Help and Examples Command Backlog

This file owns command help, the first-project path, and discovery and reuse of runnable examples.

### compiler.command.help.001 — The first command does not close the first-program loop

- Evidence: `swc-cpp help` shows `new script`, `new module` and their follow-up commands, but its
  links lead to the website and GitHub's moving `master` branch
  (`CommandLineParser.Help.cpp`). `swc-cpp new` embeds only a script and a module starter
  (`Command.New.cpp`). An offline user has no local route from a command,
  an error, or a generated starter to version-matched explanation.
- Next: give every command a local documentation topic in `swc-cpp help <command>`, with
  examples, defaults, side effects and destructive behavior. Add named embedded templates
  to `swc-cpp new` (workspace executable, tests, command-line arguments, files, errors, minimal
  GUI). Include the first test or verification command for each starter. Extend the existing
  collision-safe creation result with expected output and a local topic. Reuse `--dry-run`
  for the creation plan.
- Done when: an offline newcomer can complete a script and workspace tutorial with
  `swc-cpp` and its local resources, inspect a build before it runs, and recover from an intentional syntax error and a
  missing-toolchain error without a browser or repository.
- Related: compiler.command.doc.011, compiler.command.help.002, compiler.command.doc.012, language.design.049.

### compiler.command.help.002 — Examples are repository files, not a runnable catalogue

- Evidence: useful scripts, module demonstrations, applications, and tested reference pages exist
  below `bin/examples` and `bin/reference`, but their discovery depends on the repository tree and
  GitHub. Names alone do not tell a beginner whether an example writes files, opens a window,
  requires assets, imports native libraries, or is the right minimum for one concept.
- Next: expose local `list`, `show`, `copy`, `run`, and `test` operations over an offline example
  catalogue. Package each example’s assets and declare its learning goal, prerequisites, file and
  process effects, expected result and verification command. Use the same embedded example as the
  command input and release test fixture. Keep `show` read-only and `copy` collision-safe.
- Done when: a user can find, inspect, copy, run, and test one example for scripts, workspaces,
  imports, tests, errors, compile-time execution, core collections, and GUI from the same catalogue. The catalogue gives a useful prerequisite report rather than attempting an impossible
  native or GUI example.
- Related: compiler.command.help.001, compiler.command.doc.011, compiler.command.doc.012.
