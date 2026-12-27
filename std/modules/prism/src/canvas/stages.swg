#global public
#global namespace Canvas

// What the shaders of a canvas are written with: vectors, the input of a full image, and access to
// the images and buffers of the canvas.

alias F32x2 = #simd [2] f32     // Two components, such as a point of the canvas.
alias F32x3 = #simd [3] f32     // Three components, such as a color or a point in space.
alias F32x4 = #simd [4] f32     // Four components, such as a color with its opacity.
alias S32x2 = #simd [2] s32     // Signed coordinates of a texel.
alias U32x2 = #simd [2] u32     // Unsigned coordinates of a texel or a cell.
alias U32x3 = #simd [3] u32     // Place of an invocation of a compute shader.

// Builds a vector from its components, inside an expression.
#[Swag.Inline]
func vec2(x, y: f32)->F32x2 => [x, y]

#[Swag.Inline]
func vec3(x, y, z: f32)->F32x3 => [x, y, z]

#[Swag.Inline]
func vec4(x, y, z, w: f32)->F32x4 => [x, y, z, w]

// What a canvas tells its shaders about the current image, as push constants.
//
// A fragment shader given to [[Prism.Canvas.run]] takes it alone. A shader with values of its own puts it first in
// its structure of push constants and fills it from [[Prism.Canvas.Context.frame]].
struct Frame
{
    public
    {
        pointer: F32x4     // Pointer in pixels from the bottom left, then `1` while the left button is down, then the wheel steps since the start.
        width:   f32       // Width of the image, in pixels.
        height:  f32       // Height of the image, in pixels.
        time:    f32       // Seconds since the first image.
        delta:   f32       // Seconds since the previous image.
        index:   u32       // Number of the image, from zero.
        smooth:  u32       // Sampler that filters and stops at the edges, for [[Prism.Canvas.sample]].
        tiled:   u32       // Sampler that filters and repeats the image, for [[Prism.Canvas.sample]].
        nearest: u32       // Sampler that takes the closest texel and stops at the edges, for [[Prism.Canvas.sample]].
    }
}

impl Frame
{
    // Returns a point of the image with the center at zero, from `-1` at the bottom to `1` at the top.
    //
    // `uv` is [[Prism.Canvas.Point.uv]]. The horizontal range follows the shape of the image, so circles stay round.
    #[Swag.Inline]
    mtd const place(uv: F32x2)->F32x2 => [(2 * uv.x - 1) * .width / .height, 2 * uv.y - 1]

    // Returns where the pointer is, in the coordinates of [[Prism.Canvas.Frame.place]].
    #[Swag.Inline]
    mtd const pointerPlace()->F32x2 => [(2 * .pointer.x - .width) / .height, 2 * .pointer.y / .height - 1]
}

// What the vertex stage of a full image gives to the fragment stage.
struct Point
{
    public
    {
        #[Swag.ShaderField(.Position)]
        position: F32x4     // Position in clip space, for the rasterizer; a fragment shader reads [[Swag.Gpu.fragmentPosition]].
        uv:       F32x2     // Place in the image from `0` to `1`, from the bottom left.
    }
}

// Covers the target with one triangle. It is the vertex stage of a draw that names none.
#[Swag.Shader(.Vertex)]
func cover()->Point
{
    let index = Swag.Gpu.vertexIndex()
    let u     = index == 1 ? 2.0_f32 : 0
    let v     = index == 2 ? 2.0_f32 : 0
    return {position: [2 * u - 1, 2 * v - 1, 0, 1], uv: [u, v]}
}

// Returns the elements of a buffer of the canvas, which the shader writes. `buffer` is [[Prism.Canvas.Buffer.index]].
#[Swag.Inline]
func elements!{T}(buffer: u32)->[*] T => Swag.Gpu.buffer!{T}(0, 2, buffer)

// Returns the elements of a buffer of the canvas, which the shader only reads.
#[Swag.Inline]
func constElements!{T}(buffer: u32)->[*] const T => Swag.Gpu.readBuffer!{T}(0, 2, buffer)

// Returns an image of the canvas, which a shader loads and stores by texel.
//
// `image` is [[Prism.Canvas.Image.stored]] and `Format` the one of the image: `.Rgba16F` for `.Rgba16Float`.
#[Swag.Inline]
func texels!{Format: Swag.Gpu.ImageFormat}(image: u32)->*Swag.Gpu.Image2D => Swag.Gpu.image2D(0, 3, image, Format)

// Reads an image of the canvas between its texels.
//
// `image` is [[Prism.Canvas.Image.sampled]], `sampler` one of [[Prism.Canvas.Frame]], and `uv` goes from `0` to `1`.
// Every stage may call it.
#[Swag.Inline]
func sample(image, sampler: u32, uv: F32x2)->F32x4
{
    return Swag.Gpu.sampleLevel(Swag.Gpu.texture2D(0, 0, image), Swag.Gpu.sampler(0, 1, sampler), uv, 0)
}

// Returns the value at `t` between `a` and `b`.
#[Swag.Inline]
func mix!{T}(a, b: T, t: f32)->T => a + (b - a) * t

// Returns the part of a number, or of each component, after its point.
#[Swag.Inline]
func fraction!{T}(x: T)->T => x - Swag.floor(x)

// Returns the smooth step from `0` at `low` to `1` at `high`.
#[Swag.Inline]
func smoothstep(low, high, x: f32)->f32
{
    let t = Swag.min(Swag.max((x - low) / (high - low), 0.0_f32), 1.0_f32)
    return t * t * (3 - 2 * t)
}

// Returns the color to show for a linear light: bright values fold under white, and the result is encoded in sRGB.
#[Swag.Inline]
func exposed(light: F32x3)->F32x4
{
    let x     = Swag.max(light, 0.0_f32)
    let curve = x * (x * 2.51 + 0.03) / (x * (x * 2.43 + 0.59) + 0.14)
    let shown = Swag.pow(Swag.min(curve, 1.0_f32), 1 / 2.2_f32)
    return [shown.x, shown.y, shown.z, 1]
}

// Returns a number from `0` to `1` that looks random and only depends on the cell.
#[Swag.Inline]
func noiseOf(cell: U32x3)->f32
{
    var h = (cell.x * #wrap 0x9E3779B1_u32) ^
            (cell.y * #wrap 0x85EBCA77_u32) ^
            (cell.z * #wrap 0xC2B2AE3D_u32)
    h = (h ^ (h >> 15)) * #wrap 0x2C1B3C6D_u32
    h = (h ^ (h >> 12)) * #wrap 0x297A2D39_u32
    return cast(f32, (h ^ (h >> 15)) >> 8) / 16777215
}
