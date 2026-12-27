# Draw with your own shaders

[[Prism.Canvas]] opens a window and draws it with shaders that are functions of the program. A script of a few lines is
enough, with no renderer, scene or pipeline to describe:

```swag
#import("prism", location: "swag@std")
using Prism, Prism.Canvas

#[Swag.Shader(.Fragment)]
func rings(frame: Frame, #[Swag.StageInput] at: Canvas.Point)->F32x4
{
    let p     = frame.place(at.uv)
    let light = Swag.sin(Swag.vecLength(p) * 40 - frame.time * 4) * 0.5 + 0.5
    return [light, light * 0.6, 0.2, 1]
}

#main { Canvas.run("Rings", Swag.shaderOf(rings)) }
```

`examples/scripts/shaders.swgs` shows what this reaches: an ocean, a black hole, a fluid, two galaxies, a coral and a
path tracer, in one file.

## Several steps for one image

Give [[Prism.Canvas.run]] a function to compute before drawing. It receives a [[Prism.Canvas.Context]] and calls its
steps in their order; each step sees what the previous ones wrote.

- [[Prism.Canvas.Context.fitImage]] and [[Prism.Canvas.Context.createBuffer]] make what the shaders keep between images.
- [[Prism.Canvas.Context.dispatch]] runs a compute shader on a grid.
- [[Prism.Canvas.Context.draw]] draws triangles in the window or in an image. Without a vertex shader, one triangle
  covers it all.
- [[Prism.Canvas.Context.frame]] holds the size, the time, the pointer and the samplers. Put it in the push constants of
  each shader.

In a shader, [[Prism.Canvas.sample]] reads an image, `Canvas.texels!{Format}` writes one, and `Canvas.elements!{T}` reads
and writes a buffer. They take the numbers that the program passes in its push constants.

## In a window of your own

[[Prism.Canvas.View]] is the same drawing as a control, to place among others. Its hints tell the gestures of the image.

## When it fails

A mistake in a shader is an error of the build. When a step fails while the program runs, the view stops, shows the reason
in place of the image and writes it to the console.

A computer without a suitable Vulkan device draws with [[Prism.CpuDevice]], which gives the same images slowly.
