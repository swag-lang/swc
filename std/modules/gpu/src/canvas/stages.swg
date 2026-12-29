#global #[Swag.StrictSafety]
#global public
#global namespace Canvas

using Core.Math.Simd

// What a canvas gives to its shaders. They are ordinary functions, so the vectors and the numbers of `Core.Math`, the noise of
// `Core.Noise` and the colors of `Pixel` serve them too.

// What a canvas tells its shaders about the current image, as push constants.
//
// A fragment shader given to [[Gui.Canvas.run]] takes it alone. A shader with values of its own puts it first in
// its structure of push constants and fills it from [[Gpu.Canvas.Context.frame]].
struct Frame
{
    public
    {
        pointer: F32x4       // Pointer in pixels from the bottom left, then `1` while the left button is down, then the wheel steps since the start.
        width:   f32         // Width of the image, in pixels.
        height:  f32         // Height of the image, in pixels.
        time:    f32         // Seconds since the first image.
        delta:   f32         // Seconds since the previous image.
        index:   u32         // Number of the image, from zero.
        smooth:  Sampler     // Sampler that filters and stops at the edges.
        tiled:   Sampler     // Sampler that filters and repeats the image.
        nearest: Sampler     // Sampler that takes the closest texel and stops at the edges.
    }
}

impl Frame
{
    // Returns a point of the image with the center at zero, from `-1` at the bottom to `1` at the top.
    //
    // `uv` is [[Gpu.Canvas.Point.uv]]. The horizontal range follows the shape of the image, so circles stay round.
    #[Swag.Inline]
    mtd const place(uv: F32x2)->F32x2 => [(2 * uv.x - 1) * .width / .height, 2 * uv.y - 1]

    // Returns where the pointer is, in the coordinates of [[Gpu.Canvas.Frame.place]].
    #[Swag.Inline]
    mtd const pointerPlace()->F32x2 => [(2 * .pointer.x - .width) / .height, 2 * .pointer.y / .height - 1]
}

// What the vertex stage of a full image gives to the fragment stage.
struct Point
{
    public
    {
        #[Swag.Shader.Position]
        position: F32x4     // Position in clip space, for the rasterizer; a fragment shader reads [[Swag.Shader.fragmentPosition]].
        uv:       F32x2     // Place in the image from `0` to `1`, from the bottom left.
    }
}

// Covers the target with one triangle. It is the vertex stage of a draw that names none.
#[Swag.Shader.Vertex]
func cover()->Point
{
    let index = Swag.Shader.vertexIndex()
    let u     = index == 1 ? 2.0_f32 : 0
    let v     = index == 2 ? 2.0_f32 : 0
    return {position: [2 * u - 1, 2 * v - 1, 0, 1], uv: [u, v]}
}
