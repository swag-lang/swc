# Rendering recorded commands

Pixel separates four roles:

| Role | API |
|---|---|
| Own backend state and resources | [[Pixel.RenderCpu]] or [[Pixel.RenderGpu]] |
| Expose backend-independent operations | [[Pixel.IRenderer]] |
| Describe one drawable and its dimensions | [[Pixel.RenderContext]] |
| Record one deferred command stream | [[Pixel.Painter]] |

There is no central renderer registry or closed backend enum. Any type that
implements [[Pixel.IRenderer]] is available immediately. Keep the concrete value
alive, borrow it as the interface, and create each painter with that interface:

```swag
var cpu:      RenderCpu
let renderer: IRenderer = ref cpu
var painter = Painter.create(renderer)
```

The interface, painter, contexts, textures, and render targets do not own the
concrete renderer. They must not outlive it. Resources also stay tied to the
renderer that created them and cannot be moved to another backend.

## CPU frame lifecycle

[[Pixel.RenderCpu]] needs no native window, display server, GPU, or driver. Its
output is deterministic and [[Pixel.RenderCpu.surfaceImage]] returns an owned
copy of the current surface.

```swag
var cpu:      RenderCpu
let renderer: IRenderer = ref cpu
var painter = Painter.create(renderer)
var context = try renderer.createContext(320, 180)
defer renderer.deleteContext(ref context)

renderer.init()
renderer.begin(context)

painter.begin()
painter.clear(Color.fromRgb(20, 22, 30))
painter.fillRect(Math.Rectangle{24, 24, 120, 48}, Color.fromRgb(60, 140, 240))
painter.end()
try painter.render()

renderer.end()
let image = cpu.surfaceImage()
```

The concrete [[Pixel.RenderCpu.begin]] overload taking width and height is a
convenience for CPU-only code. The interface/context form above is preferable
when the caller can work with any renderer.

## Vulkan frame lifecycle

[[Pixel.RenderGpu]] borrows a GPU device and uses precompiled Swag shaders.
On the device's owning thread, open an offscreen context, record the painter
commands, and submit them through the renderer.

```swag
let device = try Gpu.VulkanDevice.open()
defer Gpu.VulkanDevice.close(device)
var gpu     = try RenderGpu.create(device)
let renderer: IRenderer = ref gpu
var context = try renderer.createContext(320, 180)
defer renderer.deleteContext(ref context)
var painter = Painter.create(renderer)

renderer.begin(context)
defer renderer.end()

painter.begin()
painter.clear(Color.fromRgb(20, 22, 30))
painter.fillCircle(160, 90, 48, Color.fromRgb(72, 149, 239))
painter.end()
try painter.render()
```

For native presentation, use a window device and [[Gpu.VulkanWindow]] on the
same thread. Draw to a [[Pixel.RenderTarget]], then sample its color from the
descriptor returned by [[Pixel.RenderGpu.textureDescriptor]] into the acquired
window image. GUI applications can use the presentation managed by
[[Gui.Application]]. The Pixel examples show the window path using
[[Core.Env.Window]] directly.

[[Pixel.IRenderer.draw]] and [[Pixel.Painter.render]] report backend failures through `fail`.
A failed submission can leave partially drawn targets: preserve the last presented image,
record a complete replacement, and retry before presenting again. The renderer restores the
caller's target binding and releases transient resources queued by the failed stream.

## Render targets and layers

Use [[Pixel.RenderTarget]] for a manually managed off-screen pass.
[[Pixel.Layer]] packages temporary targets, supersampling, resolution, blur, and
composition. A layer obtains its renderer from the painter, so its call site does
not repeat or risk contradicting backend selection:

```swag
var layer: Layer
layer.begin(ref painter, {width: 320, height: 180})

// Record layer content with painter.
layer.end()
layer.draw({dstRect: Math.Rectangle{0, 0, 320, 180}})
```

Textures created by [[Pixel.IRenderer.addImage]] and targets created by
[[Pixel.IRenderer.createRenderTarget]] belong to that renderer. Release them
through the renderer that created them.

## Backdrop materials

[[Pixel.BackdropEffect.draw]] filters already painted opaque content, then returns control
to the painter for a sharp foreground. [[Pixel.BackdropBlur.Gaussian]] uses normalized
separable weights; [[Pixel.BackdropBlur.DualKawase]] uses complementary downsampling and
reconstruction kernels. Radius is in logical pixels and follows the painter's content scale.

```swag
let material = BackdropEffect{radius: 12, saturation: 1}
material.draw(ref painter, Math.Rectangle{24, 24, 320, 180})
```

Leave saturation at one and tint transparent for pure blur. A lower saturation quiets color;
an optional tint composes a frosted material. Opacity mixes the finished material with the
original backdrop. The destination alpha coverage is preserved. The effect samples only
the current target, with clamped edges, and requires a translation-only painter transform.
Repaint the source scene before each application to avoid accumulating blur across frames.

## Pixel goldens

[[Pixel.Testing.assertImageGolden]] stores a rendered PNG beside the calling
test. The default comparison is exact; pass
[[Pixel.Testing.ImageGoldenOptions]] only when a workflow has a justified bounded
tolerance.

```swag
let image = cpu.surfaceImage()
Testing.assertImageGolden(ref image, "toolbar.enabled")
```

Golden references are created and compared only in Release. DevMode rejects
golden operations, and a DevMode `full` campaign excludes golden-tagged tests,
so safety and functional runs do not compare images against Release output. A
Release mismatch fails and writes `toolbar.enabled.actual.png`.
After reviewing both images, `python tools/tool.py goldens accept` promotes pending snapshots.

Use [[Pixel.Testing.assertImagesNear]] when two backends render the same scene in
one test. It writes both images on failure. The channel-delta limit absorbs small
rounding differences; the different-pixel limit separately bounds raster-edge
outliers, so neither tolerance can hide a broad rendering regression.

[[Pixel.RenderCpu]] interprets built-in shapes, brushes, textures, clipping,
blending, bitmap and MSDF text effects, render targets, blur, and supersampling.
The Vulkan integration suite compares those painter operations with CPU output
and checks Vulkan validation. Use [[Pixel.Painter.setResolveShader]],
[[Pixel.Painter.setBlurShader]], and [[Pixel.Painter.setDefaultShader]] when
recording the built-in effects directly.

> WARNING: End a painter before calling [[Pixel.Painter.render]]. Do not mutate
> its command or vertex buffers while a renderer is consuming them.
