# Backlog of the C++ Compiler

Unfinished work and known problems of `swc-cpp`, the C++ compiler of `src/`. It was named `swc` until 2026-12-24. This directory is deleted with the sources.
Problems of `swc`, the compiler written in Swag, belong in [std.compiler.md](../../backlog/std.compiler.md).
[The shared conventions](../../backlog/README.md) apply. The entries keep their identifiers.

| File | Area |
| --- | --- |
| [compiler.build.md](compiler.build.md) | Workspace compilation, caching, parallelism and compiler build performance |
| [compiler.codegen.md](compiler.codegen.md) | Lowering, ABI, Micro backend and emitted-code generation |
| [compiler.command.doc.md](compiler.command.doc.md) | Compiler `doc` command |
| [compiler.command.format.md](compiler.command.format.md) | Compiler `format` command |
| [compiler.command.help.md](compiler.command.help.md) | Help and examples commands |
| [compiler.command.md](compiler.command.md) | Shared compiler command contracts |
| [compiler.command.test.md](compiler.command.test.md) | Test selection and failure reporting |
| [compiler.frontend.md](compiler.frontend.md) | Lexer, parser, semantic analysis and diagnostics |
| [compiler.optimization.md](compiler.optimization.md) | Transformations and performance of generated Swag programs |
| [compiler.query.md](compiler.query.md) | Semantic queries and verified source edits |
| [compiler.safety.md](compiler.safety.md) | Memory safety and runtime guards |
