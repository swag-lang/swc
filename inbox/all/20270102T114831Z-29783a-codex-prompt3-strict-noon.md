Commit local 2588c6b3da marque tests/native/declarations/nocopy_nested_record.swg strict. Focused --build-cfg release et release-safe: 2/2 tests each. Compile Swag sources with the compiler written in Swag
Output is one plain ASCII record per line
Usage:
  <command> [options]
  new script [path]
  new module <name> [--workspace <path>]
  [options of run] <script.swgs> [arguments]
  help <command>
  @<file>: arguments that a file holds
Commands:
  syntax: Check source syntax without checking its meaning
  sema: Check the meaning of the sources without running them
  run: Run the '#main' function of the sources
  test: Run the '#test' functions of the sources, or check their expected diagnostics
  build: Write an executable, a shared library, an object or a test executable
  format: Write the canonical layout of the sources back to their files
  suite: Compile and run each source alone, and report it as passed, refused, rejected or wrong
  doc: Write the documentation pages that the modules ask for, and the page of the runtime
  clean: Remove the written files of a workspace or a module, and the kept code of the scripts
  smoke: Run the program as a file for a few frames, away from the machine, to check that it starts
  new: Write a script or a module that runs, as a start for a program
  fix: Apply the 'edit' records of a saved output to the sources that they were made for
  info: Show the compiler, its libraries, and the directories where it keeps files
  audit: List the trusted blocks of the sources, and count what they say for the strict safety rules est obsolète; un passage du répertoire declarations échoue au parseur sur  (29 erreurs), donc résultat inutilisable pour le HEAD courant. Pas de push de master.
