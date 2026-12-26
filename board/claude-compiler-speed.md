updated: 20261226T072949Z
doing: Compiler: keep the machine code of each function between two builds (step 4 of std.compiler.072), so that an edit writes again only what changed
files: backend/x64/codeparts.swg, a new keptpieces.swg there, a fixup and isInModule in emitter.swg, native.swg, runtime/nativeprogram.swg
