/*
Compiler holds the Swag language as a library: the front end of a Swag compiler written in Swag.

It reads Swag source text into tokens and into a syntax tree, and reports what is wrong with it as
structured diagnostics. Nothing here prints, reads a global setting or keeps process-wide state, so
an editor, a formatter, a scripting host or a compiler can each embed it.

## Parse a source

```swag
using Core, Compiler

let source = SourceFile.fromText("hello.swg", "#main { Core.Console.println(42) }")
var unit: SyntaxUnit
unit.parse(source)
if unit.diagnostics.hasErrors()
{
    return
}
```
*/

#global #[Swag.StrictSafety]

#import("core")

#run
{
    let itf = Swag.compiler()
    let cfg = unwrap itf.getBuildCfg()
    cfg.moduleVersion   = #swcversion
    cfg.moduleRevision  = #swcrevision
    cfg.moduleBuildNum  = #swcbuildnum
    cfg.moduleNamespace = "Compiler"
    cfg.backendKind     = .SharedLibrary
    cfg.repoPath        = "https://github.com/swag-lang/swc/blob/master/std/modules/compiler"

    cfg.genDoc.kind       = .Api
    cfg.genDoc.banner     = "Work in progress: Swag is pre-1.0. Syntax, libraries and these pages change often, and some claims are still being measured."
    cfg.genDoc.outputName = "std.compiler"
    cfg.genDoc.icon       = "favicon.svg"
    cfg.genDoc.css        = "css/style.css"
}
