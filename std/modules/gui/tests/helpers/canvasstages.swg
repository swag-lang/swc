#global internal

using Core, Gpu

// Shaders of a canvas that the tests run on the processor and on a graphics device.

struct CanvasPush
{
    frame:  Gpu.Canvas.Frame
    image:  Gpu.Canvas.Texels!{.Rgba16F}
    buffer: Gpu.Canvas.Elements!{f32}
    red:    f32
    pad:    u32
}

struct ShownPush
{
    frame:  Gpu.Canvas.Frame
    image:  Gpu.Canvas.Sampled
    texels: Gpu.Canvas.ConstTexels!{.Rgba16F}
    buffer: Gpu.Canvas.ConstElements!{f32}
    pad:    u32
}

// Writes `red` in a buffer and a color in an image.
#[Swag.Shader(.Compute), Swag.Workgroup(8, 8)]
func fillCanvas(push: CanvasPush)
{
    let at = Swag.Gpu.globalInvocationId()
    if at.x < 4 and at.y < 5
    {
        push.buffer[at.y * 4 + at.x] = push.red
        push.image.store([cast(s32, at.x), cast(s32, at.y)], [push.red, 0, 0, 1])
    }
}

// Shows the image with the first half of the buffer, in red at the top and with blue at the bottom.
#[Swag.Shader(.Fragment)]
func showCanvas(push: ShownPush, #[Swag.StageInput] at: Gpu.Canvas.Point)->Gpu.Canvas.F32x4
{
    let read = push.image.sample(push.frame.smooth, at.uv).x
    let kept = push.buffer[5] * push.texels.load([3, 2]).w
    return [read * kept, 0, at.uv.y < 0.5 ? 1.0_f32 : 0, 1]
}

struct Tint
{
    name:  u32
    color: Gpu.Canvas.F32x4
}

struct TintsPush
{
    frame: Gpu.Canvas.Frame
    tints: Gpu.Canvas.ConstElements!{Tint}
}

// Shows the color of the last of three elements that the program gave.
#[Swag.Shader(.Fragment)]
func showTint(push: TintsPush, #[Swag.StageInput] _: Gpu.Canvas.Point)->Gpu.Canvas.F32x4 => push.tints[2].name == 7 ? push.tints[2].color : Gpu.Canvas.vec4(0, 0, 0, 0)

// Adds green on the left half of the window.
#[Swag.Shader(.Fragment)]
func addGreen(_: ShownPush, #[Swag.StageInput] at: Gpu.Canvas.Point)->Gpu.Canvas.F32x4 => [0, at.uv.x < 0.5 ? 1.0_f32 : 0, 0, 0]

// Draws two images of a canvas in `canvas`, the second one with other sizes, and gives each texture to `check`.
func drawCanvasImages(canvas: *Canvas.WindowContext, renderer: Pixel.IRenderer, check: func||(Pixel.Texture, index: u32)) fail
{
    var image:  Gpu.Canvas.Image!{.Rgba16F}
    var buffer: Gpu.Canvas.Buffer!{f32}
    for index in 8_u32
    {
        let size = index < 4 ? 64_u32 : 48_u32
        try canvas.begin(renderer, size, 48, {time: cast(f32, index), index: index})
        Swag.require(canvas.drawing.frame.width == cast(f32, size) and canvas.drawing.frame.index == index)
        let isNew = try canvas.drawing.fitImage(ref image, 4, index < 4 ? 4_u32 : 5)
        Swag.require(isNew == (index == 0 or index == 4))
        let isFirst = try canvas.drawing.fitBuffer(ref buffer, 20)
        Swag.require(isFirst == (index == 0))
        try canvas.drawing.dispatch(Swag.shaderOf(fillCanvas), CanvasPush{frame: canvas.drawing.frame, image: image.texels, buffer: buffer.elements, red: 1}, 4, 5)
        let push = ShownPush{frame: canvas.drawing.frame, image: image.sampled, texels: image.constTexels, buffer: buffer.constElements}
        try canvas.drawing.draw({fragment: Swag.shaderOf(showCanvas)}, push)
        try canvas.drawing.draw({fragment: Swag.shaderOf(addGreen), blend: .Additive}, push)
        let texture = try canvas.present()
        Swag.require(texture.width == cast(s32, size) and texture.height == 48)
        check(texture, index)
    }

    canvas.drawing.destroyImage(ref image)
    canvas.drawing.destroyBuffer(ref buffer)
    canvas.drawing.destroyBuffer(ref buffer)
}

// Requires the four corners that the shaders draw, the first row of `image` at the top.
func requireCanvasCorners(image: Pixel.Image)
{
    let right  = image.width - 2
    let bottom = image.height - 2
    let places = [[1_s32, 1], [right, 1], [1, bottom], [right, bottom]]
    let colors = [Pixel.Argb.Yellow, .Red, .White, .Magenta]
    for corner, at in colors
    {
        let color = image.pixelColor(places[at][0], places[at][1])
        Swag.require(color.argb == corner, Format.toString("corner %: % % % %", at, color.r, color.g, color.b, color.a))
    }
}

// Converts a Canvas RGBA8 target to the image inspected by the assertions.
func canvasImage(texels: TexelReadback)->Pixel.Image
{
    Swag.require(texels.format == .Rgba8)
    var result = Pixel.Image.describe(cast(s32, texels.width), cast(s32, texels.height), .RGBA8)
    result.pixels = texels.bytes
    return result
}
