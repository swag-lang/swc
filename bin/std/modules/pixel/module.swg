/*
Pixel provides owned image buffers, image codecs and transforms, vector-style
drawing primitives, text layout, colors, brushes, paths, and OpenGL or software
renderers.

Most image operations mutate an [[Pixel.Image]] in place. Pixel coordinates use
an origin at the top-left; `x` grows to the right and `y` grows downward.
Dimensions and integer coordinates are expressed in pixels unless a declaration
says otherwise. Colors use straight (non-premultiplied) alpha. The raw pixel
buffer of an image stores its bottom row first; see [[Pixel.Image]].

## Create and save an image

```swag
using Pixel

var image = Image.create(320, 180, .RGBA8)
image.fill(Color.fromRgb(24, 32, 48))
try image.save("preview.png")
```

## Record and render with the CPU backend

Create the concrete backend first, borrow it as an [[Pixel.IRenderer]], then
create the [[Pixel.Painter]] with that renderer. The painter records commands;
[[Pixel.Painter.render]] submits them to the renderer selected at creation.

```swag
var cpu: RenderCpu
let renderer: IRenderer = ref cpu
var painter = Painter.create(renderer)
var context = try renderer.createContext(null, 320, 180)
defer renderer.deleteContext(ref context)

renderer.init()
renderer.begin(context)
painter.begin()
painter.clear(Color.fromRgb(24, 32, 48))
painter.fillCircle(160, 90, 48, Color.fromRgb(72, 149, 239))
painter.end()
try painter.render()
renderer.end()

let image = cpu.surfaceImage()
```

The image content selects a decoder when possible, with the filename extension as a
hint and fallback for formats without a distinctive signature. The filename
extension selects the encoder when saving. Operations that can reject malformed
data, fail to access a file, or fail in a backend use Swag's normal `fail` mechanism.
*/

#import("core")
#import("ogl")
#import("truetype")
#static if #os == Swag.TargetOs.Windows
{
    #import("win32")
}

#run
{
    let itf = Swag.compiler()
    let cfg = unwrap itf.getBuildCfg()
    cfg.moduleVersion   = #swcversion
    cfg.moduleRevision  = #swcrevision
    cfg.moduleBuildNum  = #swcbuildnum
    cfg.moduleNamespace = "Pixel"
    cfg.backendKind     = .SharedLibrary
    cfg.repoPath        = "https://github.com/swag-lang/swc/blob/master/bin/std/modules/pixel"

    cfg.genDoc.kind         = .Api
    cfg.genDoc.banner       = "Work in progress: Swag is pre-1.0. Syntax, libraries and these pages change often, and some claims are still being measured."
    cfg.genDoc.outputName   = "std.pixel"
    cfg.genDoc.titleContent = "Pixel"
    cfg.genDoc.titleToc     = "Pixel documentation"
    cfg.genDoc.icon         = "favicon.svg"
    cfg.genDoc.css          = "css/style.css"
}
