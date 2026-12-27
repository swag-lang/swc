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

## Render with OpenGL

The OpenGL backend, [[Pixel.RenderOgl]], draws through the [[Pixel.Ogl]] binding surface that
this module also carries: the canonical OpenGL bindings, generated from the pinned Khronos
registry and usable by applications that issue OpenGL commands directly. Backends follow one
layout, shared with Prism: each lives under `src/device/<api>/`, and the raw native bindings of an
API sit in an `api/` folder under its backend, so only that folder knows the native names.

Call [[Pixel.Ogl.glInitExtensions]] only after making a rendering context current.
OpenGL 1.1 entry points come from the platform library, which Linux loads with the first
context; later core and extension entry points are resolved from that current context. Raw `gl*` names, `GL_*`
constants, scalar widths, and pointer shapes follow the pinned Khronos registry.

On Windows, `Pixel.Ogl.Platform.Win32.createContext` owns a WGL context and its acquired
window device context, and borrows a [[Core.Env.Window]] that must outlive it. On
Linux, `Pixel.Ogl.Platform.Xcb.createContext` provides an owned EGL OpenGL 3.3
compatibility context for an X11 window with an initial surface that borrows a
[[Core.Env.Window]]; destroy that surface before its window. The Linux adapter needs
libGL.so.1, libEGL.so.1 and EGL_EXT_platform_xcb; without those libraries a program still
starts, and creating a context fails. Linux renderers can use `Context.takeSurface` and
`Context.createSurface` to own several window surfaces independently while sharing one context.
Each surface must be destroyed before its window and before the context. A drawable borrowed
on the UI thread can be passed to `createContextForDrawable` on the rendering thread.
For offscreen GPU rendering, `Pixel.Ogl.Platform.Egl.createOffscreenContext` creates an EGL pbuffer
without an X11 connection. It requires EGL_MESA_platform_surfaceless. `Platform.Egl.Context`
and `Surface` alias the existing EGL owners in `Platform.Xcb`; `Context.createPbufferSurface`
creates another pbuffer on the same display, including a compatible window context's display.
No CPU fallback is selected. Native Wayland contexts are not provided.

The image content selects a decoder when possible, with the filename extension as a
hint and fallback for formats without a distinctive signature. The filename
extension selects the encoder when saving. Operations that can reject malformed
data, fail to access a file, or fail in a backend use Swag's normal `fail` mechanism.
*/

#import("core")
#import("truetype")
#import("gpu")
#static if #os == Swag.TargetOs.Windows
{
    #import("win32")
}

#static if #os == Swag.TargetOs.Linux
{
    #import("linux")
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
    cfg.repoPath        = "https://github.com/swag-lang/swc/blob/master/std/modules/pixel"

    cfg.genDoc.kind         = .Api
    cfg.genDoc.banner       = "Work in progress: Swag is pre-1.0. Syntax, libraries and these pages change often, and some claims are still being measured."
    cfg.genDoc.outputName   = "std.pixel"
    cfg.genDoc.titleContent = "Pixel"
    cfg.genDoc.titleToc     = "Pixel documentation"
    cfg.genDoc.icon         = "favicon.svg"
    cfg.genDoc.css          = "css/style.css"
}
