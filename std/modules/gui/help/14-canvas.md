# Draw with your own shaders

[[Gui.Canvas]] opens a window and draws it with shaders that are functions of the program. A script of a few lines is
enough, with no renderer, scene or pipeline to describe:

```swag
#import("gui", location: "swag@std")
#import("gpu", location: "swag@std")
using Core.Math, Core.Math.Simd, Gpu.Canvas

#[Swag.Shader.Fragment]
func rings(frame: Frame, #[Swag.Shader.StageInput] at: Gpu.Canvas.Point)->F32x4
{
    let p     = frame.place(at.uv)
    let light = sin(p.length() * 40 - frame.time * 4) * 0.5 + 0.5
    return [light, light * 0.6, 0.2, 1]
}

#main { Gui.Canvas.run("Rings", Swag.shaderOf(rings)) }
```

A shader calls the same libraries as the rest of the program:

- `Core.Math` has the packed vectors, with functions such as `length`, `normalized`, `lerp`, `saturate` and `reflected`, and
  [[Core.Math.Camera3]], which gives the ray of each pixel.
- `Core.Noise` has smooth noise, and `Noise.random` for numbers that look random.
- [[Pixel.displayColor]] turns linear light into the color to show.

`examples/scripts/shaders.swgs` shows what this reaches: an ocean, a black hole, a fluid, two galaxies, a coral and a
path tracer, in one file.

## Change a shader while it runs

Run the script, then save it after each change: the image takes the new shaders at once, where it is. A simulation goes on, and the
camera stays in place.

- A mistake shows over the image, with its line, and the former shaders go on drawing.
- The rest of the program goes on as it started. After a change of a structure that it fills for a shader, the canvas asks to start the
  script again.
- Only a script that `swc` runs follows its file. A program made by `swc build` holds its shaders and watches nothing.

## Several steps for one image

Give [[Gui.Canvas.run]] a function to compute before drawing. It receives a [[Gpu.Canvas.Context]] and calls its
steps in their order; each step sees what the previous ones wrote.

- [[Gpu.Canvas.Context.fitImage]] and [[Gpu.Canvas.Context.fitBuffer]] make what the shaders keep between images.
- [[Gpu.Canvas.Context.dispatch]] runs a named compute shader on a grid and checks its push constant
  type. [[Gpu.Canvas.Context.dispatchCode]] accepts code selected during execution.
- [[Gpu.Canvas.Context.draw]] covers the window or an image with one triangle and binds the named
  fragment shader. Use [[Gpu.Canvas.Context.drawCode]] for dynamic or custom vertex stages.
- [[Gpu.Canvas.Context.frame]] holds the size, the time, the pointer and the samplers. Put it in the push constants of
  each shader.

The push constants say what each shader does with an image or a buffer, and the program passes the matching part of it:

| In the push constants | From | In the shader |
| --- | --- | --- |
| [[Gpu.Canvas.Sampled]] | `image.sampled` | `push.source.sample(push.frame.smooth, at.uv)` |
| `ConstTexels!{.Rgba16F}` | `image.constTexels` | `push.source.load(cell)` |
| `Texels!{.Rgba16F}` | `image.texels` | the same, and `push.target.store(cell, color)` |
| `ConstElements!{Star}` | `buffer.constElements` | `push.stars[index].place` |
| `Elements!{Star}` | `buffer.elements` | the same, and `push.stars[index].speed = speed` |

```swag
struct FadePush
{
    frame:  Frame
    source: Sampled
    target: Texels!{.Rgba16F}
}

#[Swag.Shader.Compute(8, 8)]
func fade(push: FadePush)
{
    let cell = Swag.Shader.globalInvocationId()
    let uv   = vec2((cast(f32, cell.x) + 0.5) / push.frame.width, (cast(f32, cell.y) + 0.5) / push.frame.height)
    push.target.store([cast(s32, cell.x), cast(s32, cell.y)], push.source.sample(push.frame.smooth, uv) * 0.98)
}
```

The compiler refuses an image where a buffer goes, one of another format, buffers of another type, and a shader that writes
what it only reads. These types cost nothing: each one is the number that the device reads.

## In a window of your own

[[Gui.Canvas.View]] is the same drawing as a control, to place among others. Its hints tell the gestures of the image.

## When it fails

A mistake in a shader is an error of the build. When a step fails while the program runs, the view stops, shows the reason
in place of the image and writes it to the console.

A native Canvas uses the application Vulkan device. Set `ViewOptions.software` to run its shaders on [[Gpu.CpuDevice]] explicitly.
