# The compiler module

`std/modules/compiler` is the Swag compiler, written in Swag as a library. `swc`, the program of
`tools/compiler/swc`, is built on it. It serves every program that has to read or run Swag: an editor, a
formatter, a documentation tool, a game that embeds scripts. This page states its design for the
people who change it. Remaining work is in
[std.compiler.md](../../../backlog/std.compiler.md).

`swc` builds itself, this repository and every shipped application. Read the status of each layer below before relying on it.

## Goals

1. **One implementation, several hosts.** A formatter stops after the tree, a scripting host goes on
   to machine code, and both use the same lexer and parser.
2. **No global state.** Everything a compilation knows is in values that its caller owns. Two
   compilations can run in one process, on two threads, with different options.
3. **Fast, in little memory.** A claim of speed or size names the input, the
   machine and the command that measured it.
4. **One language.** The reference and `tests/` decide what a program means. A difference is a
   defect of this module, or is listed [below](#choices-worth-knowing).
5. **Hostile input is ordinary input.** Any bytes produce tokens and diagnostics. They never crash
   the host.

## Layers

Each layer reads the one above it through plain data, so it can be tested, replaced or stopped at.

| Layer | Sources | Data it publishes | Status |
| --- | --- | --- | --- |
| Text | `src/syntax/sourcefile.swg` | `SourceFile`: padded bytes, lines on demand | Exists |
| Tokens | `src/syntax/lexer.swg`, `token*.swg`, `keywordtable.swg` | `TokenList` | Exists |
| Diagnostics | `src/diagnostics/` | `DiagnosticList` | Exists |
| Tree | `src/syntax/parser.swg`, `syntaxtree.swg`, `astkind.swg` | `SyntaxTree` | Exists |
| Semantic | `src/semantic/` | `LoweredProgram`: an `IrModule` and its entry points | Exists |
| Analysis | `src/analysis/` | The mistakes that the values of a function prove, from its IR and its marks | Exists for null, division, bounds, domains, moved values, and views that outlive what they show |
| IR | `src/ir/` | `IrModule`, its verifier, printer and optimizer | Exists |
| Interpreter | `src/interpreter/` | A result, from an `IrModule` | Exists |
| x64 JIT | `src/backend/` | Executable memory, from an `IrModule` | Exists for Linux and Windows |
| Native | `src/backend/native/` | ELF or PE executable, shared library or object, from an `IrModule` | Exists for Linux and Windows on x86-64, from either host |
| SPIR-V | `src/backend/spirv/` | The words of a module for Vulkan, from a compute shader of an `IrModule` | Exists for buffers, push constants, numbers, textures, images, atomics and the memory of a workgroup |
| Driver | `src/driver/` | The commands as a library: options in, records out | Exists for sources, modules and workspaces |
| Formatter | `src/format/` | The formatted text of a source | Exists |
| Documentation | `src/doc/` | `Model`: the public API of a module. Then the pages, as names and bytes | Exists |
| Runtime | `src/runtime/` | What a program needs without a host: printing and the report of a trap | Exists for Linux and Windows |

The interpreter and the JIT consume the same IR. The interpreter is the reference for its meaning:
it runs on every target, and a program that behaves differently in the two shows a defect of one.

What is evaluated at compile time does not depend on how the compiler was built. The IR does not state which NaN a
float operation gives, and the compiled code of a sum can put either operand first, so `interpreter/floats.swg` states
it for the interpreter and the constants of the sources: the first operand that is a NaN, an addend being the last one.

An evaluation at compile time gives the interpreter only what it uses. The data of the module is copied by
pages when the program first reads them, and a large program has far more of it than one evaluation reads, so the
rest is only copied after many accesses for its size. A short evaluation runs the code as it was lowered. One that
passes a first limit starts again, after the optimizer and `interpreter/fusion.swg`, which makes one
instruction of several ones. The optimizer only takes the functions that the first run called, with those that their
code names: the data of a program with interfaces leads to most of its functions, and few of them run. The others run
as they were lowered. An evaluation that passes the last limit in this way gets all of them optimized. Both forms of
the decoded code must give the same result.

An evaluation starts with the functions that its code names, without those that only its data leads to, such as the
methods of an interface. One that calls such a function starts again with it and with the others of the same table. A
long one also gets those of every table and type that its code names, then every function that its data leads to.

The interpreter cannot give the system one of its functions, nor run on a thread that the system starts. An
evaluation that calls a function of a shared library starts again as machine code, with the JIT, under the same
guard as a program. One evaluation at a time does so in the process. Outside of `#run`, the function needs
`Swag.ConstExpr`. This is only possible when the program is made for the system that compiles it.

Under the same condition, an evaluation can print. The text waits until the evaluation has a value, because one
that starts again would print twice, and comes out before the program runs. The code of a script that prints
while it is compiled is not kept, so that each run says the same.

The function that looks for a type in a dynamic value depends on every type described so far, so an evaluation
that needs it writes it again when types came since. When its code comes out the same, the functions that call it stay
as an earlier evaluation optimized them. `viewCandidates` remembers which ones can hold the type, and
only judges the new ones.

Threads share the optimizer and the generation of machine code, and their number never changes the result. A
thread takes a function when all those it can reach are optimized, except the ones that reach it too: between
these, a function only waits for the ones it can copy, which are not recursive, and `FunctionQueue` gives the
order. So a pass only writes in its function, never reads the code of the other functions of the same cycle, and
keeps nothing from one function to the next that could change what it does. The machine code is written in parts
of consecutive functions, which are then joined in order.

Threads also share the modules of a workspace. Each module has its own program, so several of them are analyzed
and compiled at once, while one thread takes them in order to report their messages, write their files and run
them. A program must then not change what the others read: the sources of an imported module are shared, but not
the messages about them. The analysis of the bodies of one program stays on one thread, because most of them add to
its tables. The judgments that follow only read the finished code. Threads share those of the values and of the
views and of the releases: `GroupSchedule` gives a group of functions to a thread as soon as those that it calls are
judged, the longest chain first. The order of the groups, not the one of the threads, decides what is known of another
function and which message comes first.

## Contracts

These files are the boundaries between layers. Changing one is a change to every layer that reads
it, so discuss the contract before the code.

### Text and tokens

- A `SourceFile` ends with 64 zero bytes that are not part of the text. A scanner can load a vector
  at any offset of the text, and stops on the zero that follows it. A zero inside the text is an
  invalid byte: compare the position with the end before treating it as the end.
- A token is an offset, a 16-bit length, a kind and flags, in eight bytes. A longer token stores its
  length beside the list: read it with `TokenList.lengthOf`, never from `shortLength`.
- Trivia leaves no token. `BlankBefore` and `EolBefore` state what the grammar needs from it, and
  the bytes between two tokens hold the rest. A tool that needs comments reads them there.
- A list ends with exactly one `EndOfFile` token, also when `#global if` excludes the source.
- `TokenKind` families are contiguous ranges. Add a kind inside its family.
- Reserved words are found with a perfect hash built at compile time. A new word needs only its kind
  and its spelling, and fits 16 bytes.
- The names of the `Swag` namespace that the compiler implements are identifiers for the lexer.
  `IntrinsicKind` names them, for the parser to resolve.

### Tree

- A node is a kind, flags, modifiers, one token and up to two inline slots. A kind with more slots,
  and every list, keeps them in one pool of `u32`. The tree is two arrays: it is copied, stored and
  dropped without visiting its nodes.
- Slots are read with `slot` and `listOf` and the names of the `Slot` namespace. No other code knows
  where a slot is stored.
- `AstKind.layout` tells which slots are nodes, lists, tokens or plain values. A generic visitor uses
  it and needs no case for a new kind.
- Node zero is the absent node. Children come before their parent in the array.
- The tree keeps no semantic result. Those belong to the layer that computes them.

### Diagnostics

- A diagnostic is an identifier, a severity, a byte range and a complete English text. Notes and
  helps follow the error they belong to. The caller chooses how to print them.
- Each message has a stable identifier, which tests and tools match.
- A message can have several templates. The first one that the given arguments fill is used, so list
  them from the most to the least specific.
- A token reports its first error only.
- A call does not look at every function of a name that has 32 of them or more. `semantic/overloadset.swg` finds them by
  the type of their first parameter: one that takes the first argument as it is comes before those that convert it,
  whatever they accept, and the address of a struct is not taken for the one of another struct. Every function is
  looked at when none of those that were found takes the call, when two take it as well, for a call on a value, for
  the functions of a type, and when the first argument is a literal. The messages are then the same.
- What is known at a place is a `FactSet`, one bit for each path. A condition keeps what its left part proves and
  changes, so that a long chain of `and` or `or` looks at each of its parts once.
- A failed attempt keeps its messages when its caller asks. `semantic/overloadreport.swg` tries each candidate of
  a call again and turns the first error of each one into the reason of a note, so an overload and a direct call
  refuse an argument for the same reason.
- A note stays in the list of its error, even when it shows another source. It then holds its own path and line,
  because a source of the runtime does not outlive the compilation. A note about an operand is printed under the
  excerpt of its error.
- `semantic/refusal.swg` says what a refused expression is: a namespace, a struct, the part of a temporary copy, or a
  variable where a constant is needed.
- `Program.needs` holds the declarations that are being checked, each one needed by the one before. When one needs
  itself, `semantic/cycle.swg` tells the whole chain, and finds in the sources where each one names the next.
- What an error causes stays silent: a name that has a type with errors, the variables that a function with
  errors leaves unused, the second use of a variable that a local function cannot reach.

### Modules

- A program is made of its own module and of all those behind its imports, compiled together from their
  sources. There is no published interface, no library to load and no second way to read a declaration.
- Each module has a namespace under the root scope, where it finds itself, the modules it needs and
  those that they need. A bare name finds only the module itself: the others need `using`.
- `SourceUnit.module` tells who writes, and `Symbol.isPublic` and `Field.isPublic` what it shows.
  `isReachable` and `isForeign` in `src/semantic/module.swg` are the only places that decide.
- What a module declares is checked and written in a program that needs it only when something uses it. The
  module itself is checked whole, once, before those that need it.
- The `#init` functions of the needed modules, then their `#premain` ones, run before any `#run`, and their `#drop`
  ones last. The order is that of the modules, then of the sources, never the one in which conditions such as
  `#global if` let the compiler find them. Their `#test`, `#main` and `#run` belong to their own program and are left out.
- The order of the sources of a module follows their names, which should decide nothing. A condition that decides what
  is declared cannot ask `#defined` about a name that a condition of its module declares (`checkDefinedSubject` in
  `semantic/conditionalname.swg`).
- The `#run` of one source run in the order they are written. One cannot change a variable of its module that a `#run`
  of another source uses (`checkSharedRuns` in `semantic/compiletime/buildrun.swg`).
- `semantic/runtime/globalend.swg` ends the global variables: after the `#drop` functions of a module, one function runs the
  `opDrop` of its variables, and a module without any has no such function. Code that runs at compile time ends nothing.
  A script that starts before all its code is there waits for the rest at its end, which can use more variables. When
  several files hold a module, `runtime/links.swg` leaves each variable to the file that owns it, and ends a library
  at the place of its module.
  An imported variable, or a `global` of a function, only ends when the program uses it. `settleEnds` decides this last,
  from what the code of the module itself leads to: what an earlier build looked at, and [Kept imports](#kept-imports)
  still knows, does not count. The table of the variables that a program shares with its libraries follows the same rule.
- `ImportedSources` parses the sources of a module once for all the programs of a command.
- A build frees the tokens and the trees of its program once its code is written, before it makes the file. Those of the
  imports go too, when the command builds one module only.
- `module.swg` is a program of its own, compiled and run before its module like any other `#run`. The driver
  writes the preset of the configuration in the data of that program, and reads there what the setup left.
  Nothing reads the meaning of a setup from its text, except the commands that only read sources.
- The code of a setup runs on this machine: `#os` is the system of the module, and `system` the one that runs.
- `#hastag` and `#gettag` read the same tags in a setup and in the sources: those of `--tag`, then those
  that the compiler gives.
- `publishDependencies` and `embeddedImports` have no effect: a program holds the code of all its modules
  and needs none of their files. The icon and the texts of an executable stay in `ModuleSetup.config` for the writer.

### Commands

- Each command is a function of `src/driver`: `ProjectMaker` for `new`, `Fixer` for `fix --edits`, `ClauseWriter` for `fix --clauses`,
  `Information` for `info`, `SafetyAudit` for `audit`. A library reads the `edit` records of an output with the public `EditSet`.
- `checkOptions` refuses what the options cannot ask for together, before anything is read. `ArgumentReader` only
  knows one argument at a time, whether it comes from the command line, from `--config-file` or from `@file`.
- The level of the optimizer, the names and the directories that the command line gives win over the setup of a
  module, and the setup sees them. For the warnings, the setup comes after the command line, and the attributes
  of the sources after the setup.
- `--module-file` names the setup and chooses no source: `--file` and `--directory` do, from the directory of the setup.
- `--work-dir` only gives `workDir` to the setup, as this compiler writes no intermediate file.
- `build --show-checks` counts the tests that the written code makes while it runs, by kind, and those that are in a loop. It
  reads the code after the optimizer, so a test that a function copied in its callers makes counts for each copy. A
  library only holds what others can call: `--export-api-dir` keeps all of its functions.
- `fix --clauses` runs `sema` on one module, then turns the summaries of the borrow analysis into the clauses that differ from
  the defaults (`src/semantic/clauseproposal.swg`), and writes them under the signatures. It says nothing of locks, waits,
  effects, `lends` and `drops`. What has no name where the function is declared becomes `ends any Type`, or is counted as
  left out. A method of an `impl` of an interface gives its clauses to the interface.
- `--dry-run` runs no setup, so it shows what the options and the directories tell, and not what the setup would change.

### IR

- A value is a register of a function with a machine type, and can be written several times. The IR is
  not in SSA form: a pass that needs that property computes it.
- An integer has no sign and a pointer is an `I64`. The operation states how it reads its operands,
  and arithmetic wraps. The checks of the language are explicit branches to a `Trap`.
- A block is a run of instructions ended by exactly one `Jump`, `Branch`, `Return` or `Trap`.
- A variable whose address is taken is a stack slot. Module data is one block of bytes, with the
  addresses to write in it listed as relocations.
- Host functions are declared by the host with their machine types. A module calls nothing else
  outside itself. One with a library is a foreign function: the driver looks it up, and the native writer
  imports it.
- The IR has no structure, so `src/semantic/foreign.swg` places the arguments of a C call: one word per
  register, zeros in the registers that a structure on the stack must not take, then the stack. The two
  registers of a structure that comes back are written at the address that is the last stack word.
- A function receives the address of a result that needs memory, its arguments, the address where an
  error goes, then the captures of a closure. A call by address always gives what the function type
  announces, and the function ignores the addresses at the end that it does not know: a function that
  cannot fail fits a type that can, and a plain function fits a closure type, without a wrapper.
- A closure is 72 bytes, as `Swag.ClosureValue` describes them: the address of the function and 64 bytes
  of captures, zero where nothing is captured. It is passed by address, and is null when its first word is.
- A call out of the module always states how many float registers it uses, as a variadic C function needs.
  Each list of argument types of such a function is a host function of its own.
- An instruction holds the source offset it comes from. It has 32 bytes: the instructions are the largest part of what
  a large program holds in memory. A function that is written, or optimized, gives back what its lists do not use.

### Architectures

- `IrModule.arch` names the machine that the module was lowered for, and `CodeTarget` (`src/ir/target.swg`) tells what it
  can do. The code before the backends asks it whether registers have lanes and whether the machine is a device, never
  which machine it is.
- The program of a device only has the functions with a shader stage attribute and what they need. It has no `#main`, no
  runtime and no test of the mistakes, which it could not tell.
- `optimizeModule` picks the passes from the same description. The ones shaped for x64 do not run for a device.
- The SPIR-V backend reads the function in two steps that write nothing: `structure.swg` finds the loops and selections
  again from the dominators, and `needs.swg` finds which form each value is read in. `memory.swg` turns an address into
  a member of a typed block, and `writer.swg` follows the structure and writes. `words.swg` only knows the format of a
  module. The [design of the shaders](../shaders/README.md) gives the reasons.

### Native

- `buildNative` returns the bytes of a file and calls no other tool. The code comes from the emitter of
  the JIT, and `code.swg` is all that a file format sees of it.
- `NativeFormat` chooses the system and the calling convention, never the host: `swc build --os windows` writes
  the same file on Linux and on Windows.
- A Windows program asks everything from `kernel32.dll`, since the numbers of the system calls change there. The
  process ends with `ExitProcess`, also when other threads still run.
- The convention of C is that of the target system. The IR has no structure, so `foreign.swg` turns each one into
  words: on Linux in the registers that its parts choose, on Windows in one integer register for 1, 2, 4 or 8
  bytes and by the address of a copy for the rest. The backend only sees integers and floats.
- C can call a function of the program by its address. When its signature has a structure or a small integer,
  the address is that of an entry, a function that turns the words of C into the arguments of Swag. An entry can
  have the convention of Windows in a program of Linux.
- A program reads the sources of the runtime of its target: `os.win32.swg` or the `os.linux.*.swg` ones.
- A Windows executable always has a manifest, which asks for the rights of the user and for the real pixels of each
  screen. Its icon and the texts of its properties come from the setup of the module, and nothing is written for
  what the setup leaves empty.
- A shared library for Windows comes with a `.lib`, the archive that linkers of other languages read. It holds the
  three objects that end and describe the table of the imports, so no other tool has to know our file.
- The debug information of a Windows program is in a `.pdb` beside it. A number links the two, and it comes from the
  content of the `.pdb`: the same program always gives the same two files, and a debugger refuses the file of
  another build.
- Windows finds how to leave a function from its prologue: pushes, one move of the stack pointer, then the vector
  registers. The epilogue is read from its instructions, so it must stay `add rsp`, `pop`, `ret`.
- A host function becomes an imported symbol. A Linux program that needs none is a static executable.
- A static library is an archive that holds one object. An `export` module makes no file: programs read its sources.
- No other linker is needed for the code of other languages. When `Swag.Foreign` gives an archive or an object as its
  `link`, `elf.linker.swg` or `pe.linker.swg` takes the objects that the program needs from the archives, as a linker does: groups that
  several objects give, weak and common symbols, constructors, destructors and the tables of the exceptions. The result
  is `Native.Linked`, a list of parts that the writer of the file places after the ones of the program.
- The paths of the archives start at the directory of the compiler. What an archive misses comes from the shared
  libraries that `#foreignlib` names, then from those of C and C++, when this machine has them. A simple name given as
  a `link`, such as `c`, is ignored: the `module` of `Swag.Foreign` already names the library.
- For Windows, an archive can also be an import library, whose functions are then those of its `.dll`. What is missing
  comes from the libraries that `#foreignlib` and the `/DEFAULTLIB` of the objects name, a `.lib` or else a `.dll`, in the
  directory of the compiler, in those of the variable `LIB`, then in the directory of the system. An object of `swc`
  names the library of each import in a section `.swagimp`, so a program can hold it without any of these files.
- The constructors run before any code of the program, and `exit` of the C library runs the destructors. Windows may
  have no such library: `pe.linker.swg` then writes `atexit`, the function that touches the pages of a large frame, and
  the function that runs the destructors before `ExitProcess`, or when the `.dll` is unloaded. The JIT and the
  interpreter cannot hold an archive, so `run` and `test` make a file for such a program.
- Variables of threads and functions chosen at the start (`IFUNC`) in an archive for Linux are refused, with the name of
  the object. So are, for Windows, objects of MinGW with constructors and objects made for link-time optimization.
- A program that imports a module takes its sources, so no library is needed. With `--export-api-dir`, a shared or a
  static library also gives a module to other programs. `moduleinterface.swg` writes the sources again, where
  `Swag.Foreign` replaces the body of each function that the library holds. What the user of the module copies or runs
  itself keeps its body: generic, inline and constant functions, macros, and what the module ran while it was compiled.
- `--import-api-dir`, `--import-api-module` and `--import-api-file` find such an interface before the sources of an
  import. The build puts the shared libraries beside the program, which looks for them there.
- A library exports every function that is not generic, private ones too, by its whole name, since the code of a generic
  function can call them. The first function with a name keeps it, the second one gets `#2`, the next one `#3`, in the
  order of the declarations. Nobody computes this symbol again: the interface, written by the same build, says which one
  each declaration means. The numbers can change when the library is built again, or for another system, so an interface
  only goes with its own library.
- A public function also has a short symbol for C, the last part of its name. When another function has it already, the
  symbol is the whole name, and a library with an interface has that one already. The other overloads
  have no short symbol.
- A parameter `#fwd` makes two functions of one declaration, which can name only one symbol, so its body stays.
- The files that `#include` reads come with the interface. Those in `src` keep their place, and the others go to
  `included`, where the new text of the source finds them. A path that the source computes must stay in `src`.
- Each library holds its own copy of the runtime and of the modules it took from sources, but they must share their
  variables: the context, the allocator, the scheduler, and the globals. The first program that has a variable owns it.
  The others read its address in a slot, which `runtime/links.swg` adds and which their start fills from the keys of the
  variables. The executable comes first and owns the runtime, so it pays nothing. A program without such a library has
  no slot and no table.
- The program calls `name#start` of each library when its runtime is ready, in the order of the imports, then its own
  `#init`. It calls `name#stop` in the other order at the end.
- A module that several files hold starts once and ends once, for all of them. Its mark is a variable that they share by
  the name of the module. The first file that starts, which is a library, sets the marks that are not set yet and starts
  these modules, so a module is ready before all that use it. The program starts the ones that remain. The file that
  owns the mark runs the `#drop` functions: the program when it holds the module, or else the first library, since both
  end after those that come later. No program knows this at build time, so each file has the code of both cases.
- This only holds for the files that start together. A library that a program loads itself has its own copy of each
  module that it holds, with its own variables: it starts them when it is loaded and ends them when it is closed, even
  before the program ends.
- A shared library without an interface is one that a program loads itself, with `dlopen` or `LoadLibrary`. It starts
  while the system loads it, before the program can give it anything, so there is no `name#start` to call. The program
  lends the function that finds the context of a thread instead: it calls `Swag.__lendContext` before each call that
  loads a library, which writes the address of a record in the memory that every copy of the runtime in the process can
  find. The start of the library takes it. Both then have the same context in each thread, and the allocator of the
  program, so a block can cross and nothing points into a library that is gone.
- The library keeps its own globals and its own scheduler, since its threads must end before its code goes away. A
  program without such a call has none of this. A program in C lends nothing, and the library then has a runtime of its
  own; so has one loaded by a program that the compiler runs in memory, or that only takes the address of `dlopen`.
- The record starts with a hash of the code of `context.swg`, without its comments and its spaces. A library with another
  one stops the process with a message, because a block that crosses would corrupt the other allocator.
- A dynamic cast compares addresses of descriptions, which are different in each library. When none is known, a program
  that uses libraries asks the runtime, which compares what the descriptions say. The same is done for the texts of an
  error that comes from another library.
- `Program.meetsOthers` asks for this comparison. It is set in a program that has or uses an interface, in a library that
  a program loads itself once it looks for a type, and in a program whose code calls what loads a library. The compiler
  can meet this call late, so the functions that look for a type are written last. The descriptions are enough: the
  program lends nothing for it, and nothing is left behind when a library closes. The code of another program is
  unchanged.
- A function whose body left the interface cannot run while its user is compiled, and the variable of a function is not
  shared.
- `contractFloats` rounds a product and the sum that uses it once instead of twice. It works on each function as the
  sources give it, before any pass, and writes the operation as one instruction. Nothing later merges a product and
  a sum: an executable, the JIT, the interpreter and what runs at compile time give the same bits. A module does it
  with `backend.math.fma`, which `release` and `release-safe` set. An expression whose operands are all constants is
  computed by the semantic pass, one operation after the other: its value is the same in every configuration.
- What it leaves alone is stated by the sources: a product read twice, a total that a loop adds to unless it is a vector,
  whose turns would wait longer, and a function under `Swag.StrictFloat`. A loop of two to eight turns that starts a new
  total is short enough to be merged: other work waits for its end, not for each turn. Of `a * b - c * d`, the second product is the
  one merged, but the first one in a loop, which then waits less for what it computes from itself. An addition takes one or
  two cycles less than a merged operation, so a sum whose products are ready before the rest stays an addition where
  something waits for it: a square root or a quotient just after, as in the length of a vector, or the next turn of a
  loop. Elsewhere, and in the shaders of a device, fewer operations are worth more. A golden image can
  change by one level when these rules do, and by more where a rounding decides the side of an edge.
- `hasNewResult` states that no parameter is an address in the result of a function. Whoever makes a call
  gives the result a storage of its own: a new variable, a temporary, the aggregate being built, or the
  result of the caller. `packer.swg` relies on it to work on several fields of a result at once.
- `stridereducer.swg` replaces `(k * step) << 4` in the addresses of a loop by a variable that grows at each turn, when only the
  caller knows the step. It takes a register, so a loop that reads many values stays as it is.
- `totalpacker.swg` gives vectors to totals that a loop of one block adds side by side, when each of them
  divides: a division of two numbers takes no longer than one. It brings the operands
  together without moving any access to the memory, and gives the totals back after the loop.
- `zerotrimmer.swg` does not clear the bytes of a variable that are written before they are read, by the instructions that
  follow or by a loop that fills an array from one element to the next.
- `twinpacker.swg` gives vectors of two `f64` to a block that does the same work on neighboring places, such as the
  `x` and `y` of a body. It starts from the stores of neighbors, and judges together all the operations that use each
  other, with what it costs to put numbers in the vectors and to take them out. It then writes a part of the block
  without calls in another order, where each instruction still comes after what it reads and after the accesses that
  can touch the same bytes. The backend does it for the smaller groups of `packer.swg`, one group of stores at a time
- `guardprover.swg` removes the tests that lead to a trap when what comes before shows that they pass: the index that is
  the counter of its loop, the overflow of a sum whose operands have known ends, a conversion after a test of the value.
  It looks for each answer from the value to what it is computed from, by induction on the loops, with a limit on the
  work spent for each test. It reads its own function only. A test that it cannot prove stays, with its place.
  A constant added to an unsigned number is read as a signed one, so `count - 1` takes one away. `irproofs.swg` compares
  random functions before and after, with their numbers near the ends of the types.
  The same proofs make unsigned the division of what is never negative by a constant. `DivU` and `RemU` then keep the number
  of low bits that the dividend can have, which is only true where the program reads the result: merging two divisions
  keeps the bits when both agree and forgets them otherwise.
  They also extend an index of 32 bits before a constant is added to it, when the sum cannot wrap: the constant then goes
  in the address, and one extension serves all the accesses around an index.
  The index of an array, a slice or a string is an error when it is negative, which `devmode` checks. The program tells
  it with the extension of the index in `release`, which then needs no sign: the number is already extended where it is
  computed. The index of a pointer can be negative, and keeps its sign.
  It also takes the only side of a choice that a loop can reach, as in `while left { bit = left ? last(left) : 0 }`.
- `loopinvariant.swg` moves out of the loops what gives the same result at each turn. It first groups what does not change
  in a sum, whatever the signs, so that `a - (b - x)` becomes `x + (a - b)`, and makes `c ? 0 : x` a mask of `x` when `c`
  does not change: the choice is made once.
- `productnarrower.swg` then computes with 32 bits the products that used 64 bits for the test that is gone.
- `loopguardmover.swg` tests once, before a small loop without another call than the guards of writes, what the tests in it need for all its turns: that
  `n` is at most `cells.count` for a loop over `n` that reads `cells[i]`. When it holds, a copy of the loop without any test
  runs. When it does not, the loop that was written runs: its first turns happen, and the program stops at the same place.
  Only a loop whose tests can all go, or all but one, is copied. `--show-checks` still counts the tests of the loop that was written.
  A test on a number that grows with the turns, such as `4 * i + 3 < count`, only has to pass at both ends. The guards of
  borrowed values become one question to the runtime about all the bytes that the loop can write, which stops nothing: when
  a call holds one of them, the loop that was written runs and stops at the same write. A loop with an atomic operation
  keeps its guards, as another thread could take a value meanwhile. A loop of less than four turns runs as it was written.
- The guard of a write changes nothing that the program reads, so what is in memory stays known after it. It reads everything:
  no store moves across it, since a program that it stops shows what was written before.
- `placekeeper.swg` keeps in a value what a short loop reads again and again in a variable that it also writes, such as a
  position in a text. The loads go away, with one before the loop, and every store stays: no other function or thread
  sees a difference. The loop calls nothing, and its other stores are known to be in other variables or in other bytes.
  What is added to the address of a variable is taken to stay in it.
- `storesinker.swg` then writes once after a loop what the loop wrote there at each turn, such as the position of a reader
  that goes through a text. Only for a loop that always writes the place before it ends, so nothing is written that was
  not, and that neither calls a function nor uses an address that nothing tells.
- `placereuser.swg` reads in a value what the memory is known to have when each way to a load has just written or read
  the place, such as the turns of a loop and what comes before it. The value then goes from one loop to the next without
  a wait for the memory. A place is a variable, or what is at an index that did not change since. A variable that a loop
  always loads first is loaded before it, for the turns to give each other its value. No value lives through a loop that
  does not access its place, where a register is more useful, unless this loop is very short. Nor do
  more values than registers go from one turn to the next. `placefinder.swg` tells which variable an access is in, for this
  pass, `placekeeper.swg` and `storesinker.swg`. It also knows that what an index without a sign adds to a place never leads
  before it: `cards[i + x]` leaves `cards[i - 1]` alone, and the cards that a loop has drawn stay in registers.
- `chainshortener.swg` adds last, in a loop of one block, what comes from the turn before: the order of the terms of
  a sum of integers is free, and the processor can then start a turn sooner. For the same reason, it adds a constant to
  both sides of a choice instead of to the choice, as in the distance between two words.
- `inliner.swg` allows more instructions to a function without calls that two places call, when it writes a variable of the
  module and one of the calls is in a loop or in a function that calls itself back: a parser then keeps its position in a
  register while it reads a text. A larger function that two loops call is copied too when the constants that it
  gets remove a third of it, such as the direction of an image filter. The frame of a function
  called once can be large, unless its caller calls itself back.
  A small function that calls itself gets copies of itself, up to 160 instructions. What its first level keeps during the
  calls can be in memory: only one call out of several levels reads it again.
  A larger one only gets, before each of its calls to itself, a copy of the tests that make it return at once
  (`quickpart.swg`): in a search, half of the calls then disappear, with the registers that they save. When `splitEntries`
  cuts such a function after these tests, `entryskipper.swg` makes the calls go straight to its second part.
- `storeupdater.swg`, in the backend, changes an integer in memory with one instruction instead of a load, an operation and a
  store, for `count[i] += 1` and the like. The value must have no other use. In memory that nothing has used yet, this is
  also one page fault instead of two.
- `indexstepper.swg`, in the backend, reads the memory at an index that was just moved from the new index: `text[at]` after
  `next = at + 1` becomes `text[next - 1]`, whose displacement costs nothing. The old index then ends where the new one
  starts, and `mergeCopies` in the allocator gives one register to all the variables that follow each other this way.
- A Linux executable that is always loaded at the same place reads the variables of a module at an address that is in the
  instruction, beside an index. No register then holds the start of a table, and an offset that nothing scales takes the
  place of the base, which is shorter than an index and faster. Libraries, Windows executables and the code
  that the JIT writes compute it from the address of the instruction. `ProcessStart.isFixed` says which one a file is.
- `lateblocks.swg`, in the backend, writes after the function what a loop only runs when a number is equal to another one,
  such as the escapes in a text, or what separates two keys that are the same. The other turns take no jump before the end of the loop.
- `reuseTest`, in the emitter, leaves out a comparison at the start of a block when the only branch that leads there wrote
  the same bytes: `a < b`, then `a == b`, compares once. The flags are still there, as a jump and a move keep them.
- `testsplitter.swg`, in the backend, gives two branches to a condition that needs a number to be under a limit and its
  bit to be set in a constant, such as a test of blanks. It comes last, for the other passes to see one condition.
- `worksinker.swg` moves what a block computes to the branches that use it, when a path does without, such as the fields
  of an instruction that each case of an interpreter reads. It runs twice. Before branches become selections, only for
  what several branches share: with the value at hand, `if a < b { at = value }` would become a selection, and the next
  turn would wait for it. At the end, for the rest, when a selection or a vector no longer needs a branch without work.
- `tiesplitter.swg` asks whether two keys are equal before it asks which one is the smallest, when the answer only chooses a
  value: `x < y or x == y and ...`, in a sort or a heap of records. The order is as often true as false, and the equality
  nearly never. The order is then a choice without a branch, and what a tie needs is out of the way.
- `branchhoister.swg` computes before a branch what both of its sides start by computing, such as the place of a key in a
  table: a load that takes long no longer waits for a branch that the processor did not guess.
- `edgesplitter.swg` takes out of the middle of a loop of one block the tests that only matter at its ends, such as
  `max(x - 2, 0)` in a filter that reads the neighbors of a pixel. The loop as it was does up to eight turns at each end,
  and a copy without these tests, which the backend can then give vectors, does the others. A short row only takes the
  loop as it was.
- `differencetester.swg` compares two numbers in a loop whose end alone reads their difference, and computes this at the
  end. Two numbers extended in the same way are compared before that.
- `branchflattener.swg` replaces all the branches of a turn by selections when a loop writes one result per turn, such as
  the next generation of a grid of cells. The backend can then give it vectors. A place that only some turns read is
  read each time when it is between two others that every turn reads, close enough for the same pages to hold them.
- `earlyloader.swg` reads before a branch what the next test needs, when both ways lead to that test and write nothing:
  the load is done by the time the processor knows that it did not guess the first branch.
- `bitcounter.swg` replaces a loop that counts the bits of a number by the operation that counts them at once: one that
  clears the lowest bit, or shifts to the right, until nothing is left, and one that looks for the first bit. The processor
  guesses the last turn of such a loop wrong most of the time. The loop stays for a number that it would never leave.
- `looprotator.swg` does not write again at the end of a turn what the test of a loop computes from values that the loop never
  changes. A second definition would hide from the other passes that the value stays the same.
- `stepreader.swg` reads a counter before it grows when a loop adds one, then subtracts it to use the counter as an index.
- `basemerger.swg` comes just before the registers are shared: a loop that keeps both an object and an address in this object
  reads the object from the second one alone.
- `loadedbases.swg`, in the backend, leaves the index of an array to the accesses, and loads the address of the array alone,
  when an addition to the index would need a copy of it or a shift before. `indexscaler.swg` then removes the shift of an
  index that the addresses of several blocks share, when each of them can do it.
- `plainaddresses.swg` removes the number that an array without storage gives as its address, when only accesses read it:
  none happens in an array without storage. A comparison or a call still gets this number.
- The allocator prefers for each step of a computation the register that a call or a return wants for its result
  (`hintOperand`), which spares a move at the end.
- `latchcopier.swg`, in the backend, writes the end of a turn a second time before a loop with a filter: a turn that stops
  early takes one jump and not two. The vectorizer and the passes that copy the turns of a loop want a single test, so this
  comes after them.
- `vectorregisters.swg` keeps in the frame the numbers from before a loop that find no register, and the operations read them there.
  Those that save the most reads get the registers that are left.
- `vectorizer.swg` also takes the loops whose counter or arrays go down, with the vectors in the order of the memory. A load at
  an address that stays the same fills a vector when the loop writes elsewhere. Whether two arrays touch is known from their
  variables, or tested before the loop: pair by pair, or group by group when there would be too many tests
  (`vectoroverlaps.swg`).
- `vectorhalves.swg` lets it read an array at the half of an index, such as the colors that two pixels of a picture share: each
  element fills two lanes. The first index must be even, which a test before the loop tells. Bytes and words that are eight
  bytes apart come from a vector of whole elements, of which shifts and masks keep the parts.
- `multipletester.swg` tells whether a number is a multiple of a constant with one product and a comparison, without its
  remainder.
- `quotienttester.swg` compares a number with a product instead of comparing its quotient: `x / 10 >= 10` becomes `x >= 100`.
  A loop that takes the digits of a number then ends without waiting for the last division.
- `signflipper.swg` replaces a branch between a number and its opposite by an exclusive or, when one bit of an integer tells
  the sign. The combiner of the backend keeps the number in a register of floats.
- `lanepacker.swg` computes four floats of a block at once when the same tree of operations gives them, such as the corners of
  a cell. What the lanes do not share is put together, and only a tree that saves more than that is changed. A loop of one
  block whose places in memory follow the counter is left to `vectorizer.swg`. Then two floats at once, or two and two that
  read the same values, such as the near and the far side of two boxes. In a loop of one block whose turns give floats to each
  other, such as the filters of two sounds, the variables of two or four lanes become one vector for the whole loop.
  Lanes that start as neighbor integers of 8, 16 or 32 bits are read with one load, widened and converted together.
- `lanestorer.swg` does the same at the other end: the lanes of a vector that go to neighbor places, as floats or as
  integers, are converted together and stored once. The distance between two places is known from what they add and
  multiply, however it is written, and the stores that come first move to the last one when nothing in between touches them.
- `loopstores.swg` tells which loads a loop cannot change, from the variables that its stores are in. Such a load leaves the
  loop, and the test at its end does not need to read it again.
- `rootpairer.swg`, in the backend, computes two square roots or two divisions of `f64` at once when they do not depend on
  each other, wherever they are in a block, and moves before the first one what the second one needs. Each result has the
  same bits.
- `packer.swg` also computes the four bytes of a pixel on lanes of 32 bits, as the scalar code does, and takes the low byte
  of each lane at the end. The operations need the same shifts and neighbor bytes, in any order of the stores. A division
  by a constant becomes a product and a shift when the dividend is known to have 16 bits: an exact one, not a rounded one.
  Its loads and stores can change places when they are in two variables: an address of the backend keeps the number of the
  variable of the module it starts from, found in `IrModule.starts` once `placeData` has emptied the list of the values.
- `indexsimplifier.swg` computes an index on 64 bits when its sums cannot wrap on 32 bits: from the greatest value of the
  counters, or as a constant that only sets low bits which are zero, such as the place of a byte in a pixel.
- In `packer.swg`, the lanes of a vector can differ by a sign: some add and the others subtract, or some use the opposite of a
  number. A vector that is there already also gives its lanes in another order. Both make the product of two complex
  numbers, or the rotation of a point, a few operations on one vector.
- `storejoiner.swg` writes neighbor integers at once: constants, a copy, or the bytes of an integer in either order. It
  runs twice. Before the vectorizer, only in loops and only for four bytes that become one integer: a loop that writes
  the four bytes of a word then works on words. After the packer, for all the others, up to eight bytes.
- `widths.swg`, in the backend, finds how many bits each value of a function can have, through its loops, when the function
  divides by a constant: a product with the inverse of the divisor needs fewer steps when the dividend is shorter.
- `combiner.swg`, in the backend, takes the lowest bit of a set, or removes it, in one instruction when the processor has
  the bit extensions. The flags that it sets are those of a test of the result.
- `overflowflags.swg`, in the backend, makes a test of overflow read the flags of the sum, the difference or the product just
  before it. The semantic pass writes this test with plain operations, for the interpreter and the optimizer to need nothing
  else: the signs of the operands and of the result, or both halves of a product. When an instruction that changes the
  flags stands in between, the test stays as it is written.
- A module lists the values of its data. The ones that the program reaches decide which functions stay, and
  `placeData` writes the constants first, then the variables, then what is all zeros. It runs before the
  optimizer, which can compute an address outside of a value.
  Zeros take no place in the file, so an array of them starts at a multiple of 32 bytes, and two large ones are
  never close to a multiple of 4096 bytes apart: the processor would take the writes of a loop in one for
  writes in the other.
- `splitConstants` runs before `placeData`. A constant that the program only copies, such as the first value of a
  large structure, keeps its long runs of zeros out of the file: each copy clears their place and writes the rest.
  Words that come back at a regular distance, as in an array of structures, are listed as runs that one function
  of the program writes.
  The shortest run that it takes out is chosen for each constant, from the size of the code that the copies need.
- The passes that work on the whole module read little of its code. `ModuleNames` lists the instructions that name a
  function or the data, once before the optimizer and once after it, and each pass keeps the list right. What is done for
  each function runs on several threads, and what they find is put together in the order of the functions.
- `mergeFunctions` makes the calls to equal functions run the same one, before the optimizer and after it. An
  address never changes, and the places in the sources count only where a trap or a debugger shows them.
- The table that gives the line of a trap is written once the code is final, for the lines that can stop only.
- A module states which bytes at the start of its data never change. Only an executable can protect
  them when the rest of the data changes.

- Every change of the stack pointer and every source line is recorded while the code is emitted, and
  becomes unwind tables, and DWARF lines on Linux. A new way to move the stack pointer must call `noteFrame`.
- Native functions share the routines that compare a number of bytes that is not known, and that copy or clear between 192
  and 2048 bytes. A routine uses the registers of the instruction and no stack, but its call writes below the stack
  pointer: `layFrame` counts it. They come before the first function, which tells the fault handler to report their caller.
- `Context.entry` of the JIT is the innermost call from the host, and each call keeps the one before it. A jump to an
  earlier place, as `catchPanic` makes, abandons the calls in between: `emitForget` runs before the functions that
  `jumpsBack` names, and finds the call that holds the frame of this place. Add to it any other function of the system
  that jumps.
- On Linux, a program can stop in its own handler of a fault, and the system then runs the refused instruction again.
  `emitRepeatedFault` sees the second call of the handler and changes the address that the system goes back to, so the
  thread leaves the program. It knows this call by the code of the C library that ends a handler.
- An executable has a symbol table only when it has debug information.
- A function that restores several registers has one epilogue. Its other returns jump back to it, which also keeps their
  rows out of the unwind tables.
- A function whose frame has many uses beyond 127 bytes keeps `rsp` plus a distance in `rbp` or `rbx`. The assembler takes
  this register for each place that it reaches with one byte. Unwinding only knows `rsp`.
- `mergeTails` makes the blocks of a function that end in the same way share their last instructions, once each function
  is optimized. A shared part stays in the later block, and nothing jumps from outside into a loop. An
  instruction that can stop the program is only shared with one of the same source line. The pass does not run when
  any instruction can fault, or when a debugger shows them all.
- `carryCopies` keeps in a register a stack variable of 4, 8 or 16 bytes that only goes from one place in memory to another, as
  the exchange of two structures does. It comes after all the functions are optimized: in a caller, the fields of such a
  variable can still be written one by one.
- `shareSlots` comes last: it gives one place in the frame to the stack variables that never hold something at the same
  time. `ParameterUses` tells it which functions keep the address that they receive, for the whole module at once. A
  variable whose address goes elsewhere is taken as in use from there on, wherever the code leads.
- Only `--debug` writes debug information, in any configuration: the lines and the variables.
  `shownvariable.swg` copies each local variable to a slot marked `isShown` when it starts and after each store, and
  the optimizer keeps these copies. The program computes as without them, and a debugger that changes one of these
  copies does not change the program. A name already in memory needs no copy. A function with shown variables is only
  inlined when `Swag.Inline` asks for it.
- `IrModule.shown` holds the types, the globals and the variables. `shownscopes.swg` finds the code where each
  name exists from the line rows, and the emitter gives the places in the frame. `debug.variables.swg` writes them as DWARF 4,
  and `codeview.swg` as the records that a `.pdb` and a COFF object share. An object leaves the addresses to the linker.
- The runtime is a Swag source lowered with the program. `compileProgram` adds it; a host that provides
  its own functions leaves it out.
- An executable says why a wrong pointer or too much stack ends it. Its code has no check for that: `Fault.watch` gives
  the system a function that writes one line on the error output, then lets the instruction run again. The process
  ends as it does without the line: signal `SIGSEGV`, code 139 on Linux, and the code of the exception on Windows.
- On Linux this function runs on another stack of 64 KB, which starts with a mark. `Fault.prepare` makes the one of the
  first thread, and `Swag.enterFaultStack` those of the threads of the runtime and of the library. A thread without
  this mark, a signal that a process sends, and a signal that something handles before the program or after it starts
  give no line. An address next to the stack pointer means that no stack is left. In tests the same stack lets the
  report go on with the place of the instruction, and the test fails.
- On Windows each of these threads keeps 64 KB of its stack for the function, which only speaks for a thread that does.

### Semantic

- `lowerSources` checks parsed sources together and writes their IR in one pass over each body. Its
  types, symbols and constants are internal until a tool needs them.
- Messages go to the unit of the source they concern. The module of a program with errors is not
  usable, and nothing else reports the failure.
- A construct that is not supported yet reports `sema_err_not_supported`. The errors that could follow
  from the missing part are then left out.
- What the IR has no operation for, such as printing, is a host function named by `RuntimeCall`.
- The default value of a struct is in the module data, unless it is all zeros. Each struct that holds a large one would
  hold its zeros again, so from 4096 bytes only the values of the fields are there. The code clears the memory, sets the
  fields that are not zero, and fills a large array with a loop. The whole value is only written for the code that
  needs it as data, such as a global variable.
- An error holds a copy of its texts. A `catch` that catches one frees the messages made in the error
  allocator since it started.
- A range that starts at the address of an element of a fixed array, as `Swag.makeSlice` or `Swag.memcpy` take it,
  must end inside that array, and the program stops when it does not. An array of one element that ends its struct is
  the exception: C and Windows write it for an array whose length is known elsewhere, so nothing bounds it.
- `settleBorrows` removes the calls that tell the runtime what a call holds by address, when a proof on all the functions
  shows that nothing can write there meanwhile. `AddressUses` tells what each function does with the addresses that it
  receives: a variable of the stack whose address never escapes is written by its own function and by those that it gives
  the address to, and by nothing else.
- A function often gives a part of its own parameter to another one. `BorrowRelays` lists these calls, and
  `dropRelays` removes their borrow in a native program once every call of the function is known to hold the parameter,
  or to give a variable that nothing can write meanwhile. A write is stopped at the same instruction, and the message
  names the first call that holds the value. A parameter that is only safe because it is read early protects nothing after that.
- `shareWriteGuards` runs after the optimizer. The guard of a write answers for the 65 bytes from its address: when no
  call holds anything there, the next writes in these bytes skip theirs, as long as nothing between them can open a
  borrow or wait for another thread. When it does not hold, each write makes its own check, so the write that is stopped
  and its message do not change.

### Analysis of the values

- It judges the IR of each function after every body is lowered and before the optimizer, so its answer never
  depends on the optimization level. A function that runs at compile time is judged before it runs.
- `FunctionMarks` is a table beside each function, for what the IR does not hold: the static checks asked
  for from an instruction on, and the operands of an operation that a check of the program tests first. The
  optimizer never sees it. Once the function is written, `StoredMarks` packs the lists that are not empty in one block,
  as nearly every function lacks most of them. The analysis reads them through `KeptMarks`, a view of this block that
  copies nothing.
- A fact holds on every path to an instruction. Paths that disagree leave nothing, and nothing never gives a
  message: a missed mistake is a defect of the analysis, a correct program that is refused is a worse one.
- A path that a known condition excludes is not followed. The check of `0 * x` divides by zero on such a path.
- A variable whose address goes where the analysis does not follow it is forgotten at each call and at each
  write to an unknown place.
- A moved value is a mask of abandoned bytes for each word of its variable. A write gives them a value again,
  and a call can do so for all of them. A pointer older than the move cannot write there, a new one can.
- `Swag.Safety(.Lifecycle)` fills what is moved or dropped with `0xDD`, except a value that holds the identity
  of its place. A build has it only where the source asks for it.
- Only the known facts are kept, and only where paths meet. A function of any size is judged: one with loops
  that settle too slowly loses facts instead.
- `ValueAnalyzer` owns all its state, so functions can be judged at the same time. `skipsValues` leaves the
  analysis out.
- `Swag.Sanity` selects the messages of this analysis.

### Analysis of the views

- It judges the borrow rules, which are rules of the language: no attribute and no optimization level changes
  them. It reads the same IR as the analysis of the values, right after it. `skipsValues` leaves both out.
- A fact holds on one path at least, since a view that escapes on one path is a mistake. The two analyses do not
  share their facts for this reason.
- An address is a region and an offset. A region is a stack variable, what a parameter shows, a variable of the
  module, or what an address read in another region shows. `BorrowTable` keeps each set of addresses once, so
  two sets are compared by their number.
- `BorrowPlace` is an offset in a region, or any multiple of a stride. When an array with a known length is indexed,
  it also has the bounds of the array, so an element is never taken for a field beside it. An address without bounds
  can be anywhere in its region.
- `FunctionMarks` says what the IR does not: the name of a stack variable, the block or statement that ends it,
  whether something runs at its end, the fields that own what they point to, and the values that leave by `fail`.
  A place without a mark never gives a message.
- Functions are judged after those that they call. `CallSummary` holds what each one writes in the memory
  of its caller and what it returns, in terms of its parameters. A finished group is only read, so independent
  groups are judged at the same time in a large program, each thread with its own `BorrowAnalyzer`. The same thread
  then follows what the group releases, while other threads judge its callers.
- The regions and the entries of a `CallSummary` are numbered inside it, so its content does not depend on the
  program that it is in.
- A summary is exact or absent. Functions that call each other have four turns to settle. After that, or when a
  function writes more than 64 places, or puts together the places it reaches, nothing is known of it. Its
  callers then report nothing about the call.
- A store that a call does under a condition, deep in what it was given, is often a cache or a flag that goes
  with a move. It counts only when it keeps the very address, or pair, that the caller gave. A store in what a
  global only points to, such as a pool, does not count.
- What the function returns, raises, or stores itself is judged when it shows a variable or a value without name.
  A view that a call keeps counts when the caller gave that very address, and what the call only found in memory
  does not. The address of what a variable owns, such as the buffer of an array, ends with the variable.
- `ReleaseAnalyzer` finds what is true on every path: a block used or given back again after its release, and the
  release of an address that no allocator gave. It names each value, and forgets what an unknown call can write.
  Its summary tells which addresses of the caller a new block holds, and which fields can still lead to a block that
  the function released. A value that is this block on some paths and null on the others is still wrong to read.
- `VariableUses` finds which functions can write a variable of the module whose address nothing keeps. The analysis of
  the releases asks it before it forgets such a variable at an unknown call.
- What a value owns goes where the value is moved, and its views with it.
- `ViewChanges` finds the views that are read after their storage was changed. The analysis gives it each change:
  a method that releases or moves what its receiver owns, an error that takes the place of another one, and a tagged
  union that gets another case. Then it walks the paths, for the few variables that show what changes: from the change
  back to where the variable was given its value, and from the change to an instruction that reads it.
- Only a variable that the source names is judged there. The ones that a collection declares to go from an element to
  the next are not, nor is a view of what a variable shows without owning it.
- The end of a variable with its block is a change too, for what it owns. A view that is read later is an error at the
  place that reads it, also when an array, a field or a list holds it. There, an element at an unknown index counts as
  the one with the view, and a call that can write the holder of the view ends the search.
- A summary tells which blocks a function can release or move, through the fields that own them. The marks of the
  source are in `ChangeMarks`: what `Swag.drop` ends, the tagged unions that are assigned, and the loops that a
  collection provides.
- A collection cannot change while a loop visits it, unless the loop ends there. A method without `const` that does not write its receiver, such as a `toSlice` that gives a mutable slice, is accepted.
- A block that a call made and gave to an owned field is one of the receiver's when this field holds nothing else on
  every path, and the call runs once. A block of a loop can be one of several.
- A view of a block whose address the method received, as in `list.remove(node)`, waits for the analysis of the
  releases. Its message is left out when the same read is already a use after a release on every path.
- An owned field that was emptied, or that was given another block, no longer leads to the views taken before.
- The code under `if false` is written and judged, although nothing goes there. The optimizer removes it.
- A wrong view hides the names that its function declares for nothing, since the correction can need them. These are
  reported with the body, and `retractUnused` takes them back.
- The memory that unknown code gives can belong to others: a view stored there is judged at the end, unless the
  function lent it to a call before.
- A function that looks for a type in a dynamic value has no summary, because it can go through any number of them.
  `viewedBy` follows its code instead when the description that it receives is known, and otherwise counts
  each part of the value that it can return. A cast to a type known at run time can give a view of storage of the
  function: `PlaceMarkKind.Cast` names it.
- A summary also tells which address of the caller is in the memory of the caller when a check fails. What a function
  writes later to take the address back does not run then, and the handler of the failure can read it.
- The address of a variable of the function, stored in memory that stays after it, is wrong when a check can fail
  before it is taken back. A store that is always taken back is accepted. A
  check that a configuration leaves out cannot fail there. The context is left out, since `defer` puts it back.
- A function that keeps an address found in what a variable of the module leads to counts as such a check: it can
  copy what its caller takes back later. `StatedFact` holds what the `Swag.BorrowSummary` of a function with code adds.
- A type with a lifetime owns what it holds. When a conversion makes such a value and its `opSet` keeps an address
  that it was given, the conversion is the mistake, and `ChangeKind.Set` marks its call. The value then shows
  nothing, so that the mistake is reported once.
- What a value keeps of itself when it ends, in its `opDrop`, is not judged: only a later read of that address is
  wrong.
- After a move or a copy, the new value shows its own content and no longer the old place. A type with
  `opPostCopy` or `opPostMove` puts it right, and the marks say where.
- A number is not an address, whatever it was made from. A constant of the module is read exactly.
- `fail` copies the error, with its texts, so only what else it shows leaves the function. The result of a call
  that failed is never read, so it is not judged.
- What a function gives an unknown function is not followed further, and nothing is reported for it.
- A method that takes a `Swag.AllocatorRequest` keeps nothing: a block that is given back is not a view.
- The nodes of a list or a tree have no end. When more than 16 regions are behind one variable, they are put
  together by the word of the variable that leads to them, then above 48 into one. The function is judged again
  from the start with this known.

### Unchanged builds

- `swc build` keeps the files of a program when nothing that they come from changed. It then reads neither the sources
  nor the imports, and its stage says `build ok: up to date, <file>`. For `swagscope`, this takes 30 ms instead of 17 s.
  In a workspace, each module is kept or compiled on its own.
- `BuildInputs` describes what is known before the compilation: the compiler, the options, and for the module and those that
  it imports, the text of `module.swg`, the configuration that it leaves, the sources, their dates and the library
  of an interface. The setups run at each build, so that a change in what they read shows in the configuration.
- `BuildRecord` keeps this with what only the build knows: the files that it included, those that the linker looked for
  even without success, and those that it wrote. They are compared by size, identity and date. A shared library copied beside
  a program is compared by its content, since another program can copy it to the same place. A file that is changed or
  missing is made again.
- The records are in `builds`, beside the code of the scripts: everything in the directory of a program can be given to its
  users. `--rebuild` ignores them, and `clean --cache` removes them. `test`, `run` and `sema` have none.
- A build that wrote a warning or that printed something at compile time leaves no record: the next one shows it again.
- Neither does a build whose evaluations read what nothing can list, such as a file, a directory, the environment, the
  number of processors or a library that is not of the system. `NativeRun` gives the address of a jump that notes the call
  in place of each function of the system, but for those that `staysInside` names. Only a call counts, as most evaluations
  hold functions that they never reach.
- The clock and the identity of the process are no input: a build that nothing changed keeps the former date.
  `#swcversion` and the other numbers of the compiler change with the compiler.

### Kept imports

- Most of the time of the semantic pass goes to the modules that a program imports, which rarely change. `HeldImports`
  keeps what the compiler knows of them, and the next builds only check the sources of the program itself.
- `Lowering` works in two parts. `startImports` declares the imports and checks what every program needs of them, then
  what an earlier build used. `startOwn` adds the sources of the program. Its positions come after those of the imports, and
  the ones of the runtime library after all.
- A first build notes in a `.use` file the functions, types, constants and variables that it used. The next build of the
  same imports checks these first, in a `HeldMemory`, and writes this memory to a `.held` file. The ones after it map this
  file: a page is read when something looks at it, and a change stays in the process.
- `HeldMemory` is an allocator at an address that its file names, where no system puts anything by itself, so that every
  pointer in it stays right. While it is open, all that the imports need comes from it. Linux takes back the pages
  of its free blocks, and Windows does not, as asking it costs most of the time of the build. Once closed it only lends:
  a collection that grows moves to the allocator of the process, and nothing goes back to the memory. When
  the place is taken, the build starts from nothing. `heldpages` has what each system does.
- The build that writes the file has the syntax of the imports twice, so it frees the first one once it is copied. On
  Linux it then puts the file in place of the memory, whose pages only take room when something looks at them: its own
  memory goes from 1.8 to 0.95 GB for `swagscope`. Windows can only map a file at a free place, and keeps the memory.
- The analyses of the values, the views and the releases run on the imports before the memory closes, and `KeptJudgments`
  keeps what the last two found. What they find in a function comes from its code, from the functions that it calls and from
  the constants that it reads, and the analyzer notes these constants. `GroupSchedule.takeKept` takes the result of a group
  in a program where none of these changed. It is never a guess: a function with a mistake, or whose analysis asked what the whole
  program does with a variable, is judged again. The functions that look for a type, which the compiler writes, change with
  each program: they are judged first, and those that call them stay when their summary is still the same.
- An expression that uses a variable of an imported module needs what gives it a value when this module starts. Finding it
  runs these functions once. The memory of the imports also has this list, but for what asks the system something.
- `BuildInputs.stateOfImports` is the key, with `placeOfCompiler`, as the memory also holds addresses of the compiler,
  which Windows can load elsewhere after a restart. The name of the memory is the hash of the `.use` file that it was made
  from: writing another one puts the memory aside. Windows refuses to delete a file that a process maps. The files that
  the imports include are compared one by one. Three names in the sources of the program change the code of the imports,
  and `HeldNames` lists them.
- Nothing is kept when an evaluation of the imports read something outside, or when they gave a message: the next build has
  to show it again. The build of a whole workspace keeps nothing, as the memories of its modules would be there together.
- `lentCount` tells `finishProgram` which functions have their code in the memory. `ModuleNames.read` copies this code, since
  the first change of each page of the memory would stop all the threads.
- The files are in `imports`, beside the code of the scripts. One module takes 0.3 to 1.5 GB, and all the files at most
  6 GB: the oldest ones leave. `clean --cache` removes them.
- A compiler of another size, date or identity takes nothing of what an earlier one kept. The runtime is in the compiler, so
  that a change in `runtime` counts from the next compiler. `--rebuild` also deletes what is kept of the module: the next
  build cannot find a wrong memory again.
- The file of a program does not depend on what was kept. `orderModule` puts the functions, the data and the shown types in
  the order that the entry leads to, `orderHosts` sorts the functions of the system, and the functions that compare types
  follow `rankOf`, which depends on the name of a type and not on when it was met.

### Kept optimized code

- `KeptCode` keeps the optimized code of a release program in a `.code` file, beside what is kept of its imports.
  `ProgramOptions.keptPath` names it, so that a program which uses the module can have one too. A debugger needs more than what
  this file has: a build with `--debug` does not use it.
- The optimizer reads other functions than the one it improves. The file has the list for each function, with one of four
  `KeptRead`: how the other one is called; that with its size and with what it does to its parameters; its code before the
  optimizer; its optimized code. A function gets its code back when it is the same before the optimizer and when what the
  list names is the same. One that was optimized again and that ends up the same stops the change there.
- A pass that starts to read something else of another function must add it to the list, or to what `faceOf` and `outlineOf`
  hash. The inliner, the evaluator and the resolver of the indirect calls note the functions whose code they read.
- The numbers of the functions, the offsets of the data and the positions in the sources change with nearly every edit. A
  function is compared without them, and they must then lead to the same things for the whole module: `match` pairs the
  functions, the functions of the system and the values of the data, and `compareSources` finds the lines that
  did not move. The optimizer only copies these numbers, so that they are replaced in its result. Where a loop
  adds an offset in the data to another number, `WholeData` marks the function, which is then optimized each time.
- `reuseAll` gives their code to the functions that depend on nothing that changed, in any order and from every thread. The
  queue only has the others.
- `PackedCode` writes an instruction in 7 bytes instead of 32. The file takes 40 to 70 MB, and is written while the machine
  code is made, only when more than 3% of the functions changed.
- What follows works on the whole module again: `mergeTails`, `mergeFunctions`, `splitEntries`, `carryCopies`, `shareSlots`, and
  the machine code.

### Kept machine code

- `KeptPieces` keeps the machine code of each function, in every configuration, in a `.machine` file next to the `.code` one.
- A piece is found by a number made from everything that it depends on: the optimized code of its function, how those that
  it calls receive their arguments, and a few facts of the module. The offsets of the data and the positions in the
  sources are in it. The numbers of the functions are not, as nearly every edit changes them: a piece names the other
  functions by their order in its own code.
- A backend that starts to read something else of the module must add it to `KeptPieces.keyOf`.
- A piece tells the alignment that its function needs, 16, 32 or 64 bytes. A short loop starts where the fewest lines of 64
  bytes hold it, as the processor keeps the instructions that it decoded by such lines.
- The file is written again when more than one piece of 32 changed. A damaged piece is not used.

### Scripts

- `swc name.swgs arguments` runs a script with the modules that it imports, and shows only what it writes.
- The first run keeps the machine code of the script, and the next ones start it without reading a source.
  With `core`, a run takes 3 to 4 ms instead of 45 ms. Each script and configuration has one file, in
  `~/.cache/swag/scripts` or `%LOCALAPPDATA%\swag\scripts`.
- The code does not depend on its address. What does is listed beside it: the addresses that the data holds,
  and the functions of the host, whose addresses the constants start with. The first argument of the
  functions of the engine is one of these entries, so that no constant of the IR is an address of the process.
- The file states what the compilation read: the text of the script and of each `module.swg`, the names, sizes
  and dates of the sources of the modules, the files that the sources include, the places where an import was
  searched without success, and the compiler itself. A run that finds one of them changed compiles again.
  `--rebuild` does so in any case, and `clean --cache` removes the files, or those that no run has used for some
  days with `--cache-days`.
- The first run of another script, or of one that changed, does not parse the modules again: their tokens and
  their trees are kept in `modules`, beside the code, in one file for each module. It takes 32 ms with `core`,
  where a run without any cache takes 45 ms. The files of the modules of `std` have 90 MB.
- A large script runs before all of it is compiled. `modules` also remembers which functions of the modules the
  scripts used at their start, in `FunctionUse`. When a script changes, `EarlyStart` first compiles its own code, the
  functions that were used and those that nothing knows yet, and runs it. The other ones had no error in another
  program: another thread compiles them meanwhile, then writes the cache. The window of `chess.swgs` is drawn 0.8 s
  after a change instead of 2 s, and 0.3 s without one.
- `Lowering` checks the program in two steps, `start` and `finish`, and `split` copies what is between them. The
  indexes of the functions and the places of the data stay the same. An absent function reads the address of its body
  in a slot of the data; while the slot is null, it waits for the other thread. What depends on the whole program,
  such as the search of a type, reads a slot too, and goes on with its first code while it is null.
- `JitProgram.extend` puts the second part after the first one, in the same memory. Both have the same data and the
  same addresses of functions: the second part takes the entries of the first one when there is one.
- A function tells that it runs only while nothing knows yet whether scripts use it, so that the others lose no time.
- What `core` prepares when a program starts is compiled with every program. A table is therefore filled when
  something uses it, and `Swag.NoSandboxArgument` tells `core` that no argument asks for its sandbox.
- The text of the messages is not kept. A script with a warning is compiled at each run. One that stops reads
  its sources again to show the place.
- A program that uses memory that it does not own stops at the place of the mistake, and `swc` goes on. When a
  function of a library made it, the place is the call of the program that led there.
- The file is code that the process runs. On Linux, one that another user owns or can write is not read.
- A test that stops keeps its locks and its threads, and leaves the global variables as they are. When the JIT runs it
  and no source expects the stop, `runOthers` therefore writes the program as `modules` does for a script, and this
  compiler loads it in a new process, which runs the next tests until one stops. No source is compiled again, and
  nothing is made while no test stops. The first process still writes every record and compares the stops with what the
  sources expect. On Linux, its code can no longer run, and a thread of the stopped test sleeps in the handler of
  the fault.

### Documentation

- `makeModel` reads the public API of a module from its trees, with the trees of the modules it imports
  and of the runtime. `makeApiPage` writes the page of a model. A tool that needs the API and no page
  stops at the model.
- The trees are nearly always enough, and an import is read from its sources instead of the interface that a
  build publishes. `Model.unread`, `Model.inexact` and `Model.unknown` count the conditions, the types and the
  names of a signature that they leave without an answer. Of the modules of `std`, only `prism` has one.
- `ISemantics` answers these questions, and no other: what a tree says never changes with a compilation. The
  `doc` command compiles a module only when its model has such a count, then makes the model again. This runs
  the code that the module runs when it is compiled. An error is not reported and leaves the text of the source.
- `Semantic.SourceFacts` receives the answers while the module is compiled: the function that each call chose, the
  enum value behind a name after a dot, the outcome of each condition, and the type of each field. What two
  instances of a generic declaration answer differently stays without an answer.
- The page of a declaration has its complete name as its anchor. A link is written only to an anchor that
  exists.
- Nothing in `src/doc` reads or writes a file. The `doc` command of the driver does.

## Choices worth knowing

Messages:

- An error is marked at what has to change. It is the name for a declaration (`tls`, `mtd`, a capture, a constant
  without a value), the operand for an operator that refuses only this one (a shift, `ref`, `#move`, an index), and the
  modifier itself when it does not apply. An operator that refuses both operands is marked at itself.
- A `#simd` type, a generic struct whose constraint refuses the arguments, and the left side of an assignment to
  something read-only are marked whole.
- A value that a compound assignment cannot convert is marked, with a note on the target.
- `#code` without a type is shown so, not as `#code->any`, and a refused attribute of a source as `a file`.
- A type that names something by its place in another one is shown whole: the array and not its element, the type of the
  value and not the one behind an enum. An element of an array literal is not called the initial value of the variable.
- A function type that follows the C convention is shown with its attribute.
- A literal inside another value has the type that the value gives it: `(f32, f32)`, `[3] s32`, `rune`. Alone, it is an
  `integer`, a `float` or a `character`.
- A number is shown with all its bits, a failed assertion with its expression, an unused result with the call that
  gives it, and a constraint on one line.
- A missing field is reported with its struct and its declaration, whatever the literal is for.
- The chain of a dependency starts at the first declaration that was needed, and its notes show each link once.
- An expression that is not constant has a note on the variable that is read in the end. A parameter is called a
  parameter, and a member of an enum an enum value.
- The notes of a generic instance, of a macro, of a `let` variable and of a required field come with their errors. They
  do not come when the mistake is in a local function given to the macro.
- An explicit cast is proposed only when it would be accepted, never to remove a `const`.
- The range of a call, an index or a literal between brackets includes its closing token, and the one of a call that no
  function takes its opening one.
- A variable read before it has a value, or declared without the value its type needs, is marked at its name.
- A type is named with its arguments, and with its `maybe`.
- A lambda has no name in a note.
- A field that a literal cannot give a type to is marked at its value, not at its name.
- An error does not hide the independent ones of the same statement, nor those of the next functions.
- A function that is only announced has a name for `#nameof` and for its overloads. A call to it is an unknown name.

The lexer:

- The range of a bad escape holds a whole character and stays inside the text.
- `EolBefore` holds for every line ending between two tokens.

The formatter counts a tab as one level of indentation.

The vector types follow the language reference: `Swag.vecReduceAdd`, `vecReduceMin` and `vecReduceMax` on floats
combine adjacent lanes first, then their results, and unary minus on a float lane changes its sign, so `-(+0)` is
`-0` as on a scalar.

The pages of the documentation:

- Colored code keeps its encoding, goes on after a byte that is not a character, gives a color to character
  literals, and leaves the dots of `1..2` out of the number.
- `\|` is a bar inside a cell of a table.
- The search index holds the characters of a heading, never their entities.
- A type written in an `impl` has its complete name and anchor, a place in the table of its owner, and
  links from other modules. The runtime page shows the types and the constants of its `impl` blocks.
- The comment before a `case` of a tagged union documents its member.
- The members of a generic type, a constant given as a value and a type given as a value have their links.
  The link of `Core.Array!{T}` is on `Array`, and the runtime page links to its own namespaces.
- `maybe` is written once when an alias already says it, and a type that another module cannot name has no
  link.
- In a code sample, a value after a dot, such as `.Multiply`, has no link: nothing tells its enum there.
- The value of an enum has its link after a comparison with a generic parameter, and in the arguments of an
  attribute.

The commands:

- `--os` is for `build`, `sema` and `doc`, as the other commands run what they make on this machine.
- `--workspace` accepts `--out-dir` and `--work-dir`.
- The help that goes with an error is a `help:` record of its own.
- `fix` counts a repeated edit once, and tells how many it left out because their text has other bytes than printable
  ASCII.
- `fix --clauses` changes nothing when the module has an error, and a second run writes nothing. A module with code for
  each system needs one run for each, with `--os`.
- `info` says what this compiler needs, which is no tool of the system, and exits with 1 for a wrong folder.
- `audit` reads the syntax only, one module at a time: it does not follow the imports of `--module`.

The semantic layer:

- A variable declared `public` can be used by the modules that need its own, as the reference says.
- A type that is internal to a module stays so when a public declaration names it.
- A name that a module takes from another with `using` is not one of its own names.
- The checks and the optimization of a program are those of its own module, also in the code of the modules it
  needs.
- Arguments run in the order they are written, also when they are named.
- A method that changes its receiver is refused on a `let` value.
- The name of a function without a call is an error where its value would be dropped.
- A struct literal that a function returns is built in the place that receives it, also when the function
  is expanded in its caller. No `opPostMove` runs: `native/operators/fresh_aggregate_ownership.swg` counts none.
- A `const` method cannot write a field of its receiver, as the reference says.
- `ref p` on a struct parameter gives a `*const`, and `func|ref p|` a capture that cannot be written.
- A function value that reads a variable around it without capturing it is refused.
- A function value without captures is a constant, also as the default value of a field.
- The fields of `Swag.Context` that hold the errors in flight, the panic stack and the identity of the thread
  storage are refused: the errors of a function are on its stack.
- The message of a failed check has its numbers, such as the index and the length, only when a source of the program
  names `Swag.catchPanic`.
- `Swag.jit()` is true in what runs at compile time, and false in a program that the driver runs.
- A constant and the first value of a global cannot hold only a part of an address, which a union makes when another field
  replaces some bytes of a pointer: `wholeaddress.swg` refuses it. The default value of a type can, for the local
  variables.
- Neither can hold an address that the default value of an opaque type of another module gives, such as a pointer to its
  private data: `opaquedefault.swg` refuses it, and a local variable gets the value. The texts and the null pointers of
  this default value are accepted, and so are the generic types.
- What a `#run` allocated is copied to the data of the program when a constant leads to it, in a native program too.
  `sema_err_constant_storage_not_static` is left for what cannot be copied.
- An evaluation whose result holds the address of something as a number is refused, since the number would be the address
  that the compiler had. `cast(u64, text.buffer)` alone stays an address, which the program corrects when it is loaded:
  it is accepted. A comparison with null and a remainder by a small alignment are plain numbers.
  To tell them from `cast(u64, text.buffer) >> 4`, an evaluation that takes an address for a number runs a second time with
  its memory elsewhere, and a result that changes is refused. This misses what is the same at both places, such as the test
  of one bit or the highest digits, an address read as bytes through another pointer, and an evaluation too long to run
  twice or that calls a foreign library. A number that is an address of the first run by chance also gets a second run,
  whatever its length: a table of checksums has such numbers when the system gives low addresses.
- The attributes of a struct, an enum or a function are not those of its fields, values or parameters.
- An `any` that holds a `*T` answers yes to `is maybe *T`, and one that holds a `maybe *T` that is not null answers yes
  to `is *T`.
- `ref s[i]` on a `let` array and `ref .field` in a `const` method are constant pointers.
- A method that is not `const` is refused on a literal when it writes its receiver.
- An array given to overloads that take `[..] T` and `[..] const T` chooses the first.
- The value of `fail #move e` is dropped after the handler.
- `#scopename` is an empty text in `#main`.

## Defects not to repeat

This module is designed against the cause of the defects that came back, and does not wait for the symptom.

| Rule | What happens without it |
| --- | --- |
| A step that fails has reported one located error, or depends on a declaration that did. | Jobs ended on "returned an error without a diagnostic". |
| A probe that fails leaves nothing behind. A rejected `where` rejects a candidate, whether the generic arguments are written or deduced. | Written arguments stopped at the first overload. |
| `=> expr`, `return`, a function literal, an argument and an initializer convert through one path. | An expression body returned garbage in its upper bits, or lost its return storage. |
| A written cast is never merged with the conversion around it. | A bit cast passed to an inlined function became a numeric conversion. |
| The type of a literal beside a typed operand does not depend on its value, and the arms of `?:` join as the operands of an operator. | `[0.5_f32, 0.35]` was `f64` beside `[0.5_f32, 0.25]` in `f32`. |
| A name resolves where it is written. Inlining is a pass of the IR, and never clones a tree. | Expanded bodies saw the names of their caller, and arguments were analyzed twice. |
| Arguments run once, from left to right, before the body. | An inlined body ran before some of its arguments. |
| The left operand of an operator is read before the code of the right one runs, and a target that `+=` writes after it. | `x + f()` read `x` after `f` changed it, and `-x + f()` before. |
| Each lowered value states whether it is owned or borrowed. A copy runs its hook, a move does not, and an owned value that nothing takes is dropped at the end of its statement, on every path. | Each kind of expression decided for itself: leaks and second drops in conditionals, `catch`, record literals and narrow results. |
| A hook or a type that is not supported yet is refused with an error, never ignored. | Narrow results skipped `opPostCopy` in silence. |
| An address written as an integer is plain data, and only the address of a constant is a relocation. | The default value of a struct field stopped the compiler. |
| Collections are equal when their elements are. | Slices compared bytes, and disagreed with their elements. |
| Attributes belong to one declaration, not to the types written inside it. | An anonymous record inherited `NoCopy`. |
| Results follow the order of the source, never the order of jobs, hashes or addresses. | Failures that no rerun reproduced. |
| An optimization ends by construction. A budget only limits its cost, and counts real progress. | Budgets ran out on long chains of tests. |

A literal alone keeps the rule of the reference: `f32` when it holds the value exactly, else `f64`.

The last two rows hold for the lexer, the parser and the optimizer, with tests. The semantic layer
follows the others for the subset it accepts: a case enters its tests with the feature it needs.

## Embedding

- The caller owns the source, the unit and the results. A result refers to the source by offset, so
  the source lives at least as long.
- A unit is reused from one source to the next, and keeps its storage. A host that compiles all day
  allocates while it warms up.
- Nothing prints. Nothing reads the environment, the current directory or the target of the process,
  except as the default value of an option that the caller can set.
- Errors in the compiled text are diagnostics. The `fail` of Swag is for what the host asked and the
  machine refused, such as reading a file.
- A script reaches the host only through the functions that the host declares. This is a boundary of
  names, not a sandbox: a script that writes through an address can write anywhere.
- No source uses all the stack, when the thread is large enough: 512 KiB for the lexer, the parser, the formatter and
  the documentation, 8 MiB for the semantic pass and what follows. The first thread of a program has 8 MiB, and so
  do those that the runtime starts for the compiler. A host with small threads gives one of this size to
  `lowerSources`. `ParseOptions` holds what the parser accepts: how deep the source nests, how long a chain such
  as `a + b + c` is, whose tree is as deep as it is long, and how many functions with a `#fwd` parameter are one
  inside the other, which each double the tree. `DepthLimit` bounds the semantic pass. A pass that walks the tree
  or the types by calling itself must fit in these limits, with the `devmode` compiler too.
- No layer exists only for embedding. A host combines the same layers as the compiler.

## Building and trying it

`python tools/tool.py swc` builds the compiler with its last published release, which
`tools/compiler/swc-base.json` pins, as [tools/README.md](../../../tools/README.md) describes. The program takes
the commands below:

```text
swc run -f hello.swg
swc hello.swgs arguments
```

## Validation

```text
python tools/tool.py std test compiler -bc release
```

The tests and their organization are described in
[tests/README.md](../../../std/modules/compiler/tests/README.md). A defect found on a real source
is reduced to the smallest text that shows it, and added there.
