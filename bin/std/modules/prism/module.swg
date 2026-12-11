/*
Prism renders 3D scenes. It is to 3D what [[Pixel]] is to 2D: a scene model, importers, a
renderer, and the GPU abstraction under them.

The module is split in two by one rule. The device layer, under `src/device/<api>/`, is the
only code that talks to a graphics API. Each backend implements the portable [[Prism.IDevice]]
contract. Everything else is portable and sees only that contract: the [[Prism.Scene]] model,
the glTF importer, the [[Prism.Renderer]], and the [[Prism.View]] that renders on its own thread.
OpenGL is the first backend.

## Show a glTF scene

```swag
using Prism

var scene = try Gltf.load("model.glb")
var view  = try View.open(640, 480)
defer view.close()
try view.setScene(#move scene)
view.orbit(Math.Angle.fromDegrees(30), Math.Angle.fromDegrees(-20))
let frame = try view.renderFrame()
try frame.save("model.png")
```

Coordinates follow glTF: right-handed, Y up, distances in meters. Colors in materials are
linear. A [[Prism.View]] owns its graphics context and must be used from one thread at a time.
Importers and backends report malformed input and driver failures through `fail`.
*/

#import("core")
#import("ogl")
#import("pixel")

#run
{
    let cfg = unwrap Swag.compiler().getBuildCfg()
    cfg.moduleVersion   = #swcversion
    cfg.moduleRevision  = #swcrevision
    cfg.moduleBuildNum  = #swcbuildnum
    cfg.moduleNamespace = "Prism"
    cfg.backendKind     = .SharedLibrary
    cfg.repoPath        = "https://github.com/swag-lang/swc/blob/master/bin/std/modules/prism"

    cfg.genDoc.kind         = .Api
    cfg.genDoc.banner       = "Work in progress: Swag is pre-1.0. Syntax, libraries and these pages change often, and some claims are still being measured."
    cfg.genDoc.outputName   = "std.prism"
    cfg.genDoc.titleContent = "Prism"
    cfg.genDoc.titleToc     = "Prism documentation"
    cfg.genDoc.icon         = "favicon.svg"
    cfg.genDoc.css          = "css/style.css"
}
