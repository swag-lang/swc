#global internal

using Core, Prism.Canvas

// Shaders of a canvas that the tests run on the processor and on a graphics device.

struct CanvasPush
{
    frame:  Canvas.Frame
    image:  u32
    buffer: u32
    red:    f32
    pad:    u32
}

// Writes `red` in a buffer and a color in an image.
#[Swag.Shader(.Compute), Swag.Workgroup(8, 8)]
func fillCanvas(push: CanvasPush)
{
    let at = Swag.Gpu.globalInvocationId()
    if at.x < 4 and at.y < 5
    {
        Canvas.elements!{f32}(push.buffer)[at.y * 4 + at.x] = push.red
        Swag.Gpu.store(Canvas.texels!{.Rgba16F}(push.image), [cast(s32, at.x), cast(s32, at.y)], [push.red, 0, 0, 1])
    }
}

// Shows the image with the first half of the buffer, in red at the top and with blue at the bottom.
#[Swag.Shader(.Fragment)]
func showCanvas(push: CanvasPush, #[Swag.StageInput] at: Canvas.Point)->F32x4
{
    let read = Canvas.sample(push.image, push.frame.smooth, at.uv).x
    let kept = Canvas.constElements!{f32}(push.buffer)[5]
    return [read * kept, 0, at.uv.y < 0.5 ? 1.0_f32 : 0, 1]
}

// Adds green on the left half of the window.
#[Swag.Shader(.Fragment)]
func addGreen(_: CanvasPush, #[Swag.StageInput] at: Canvas.Point)->F32x4 => [0, at.uv.x < 0.5 ? 1.0_f32 : 0, 0, 0]

// Draws two images of a canvas in `canvas`, the second one with other sizes, and gives each texture to `check`.
func drawCanvasImages(canvas: *Canvas.Context, renderer: Pixel.IRenderer, check: func||(Pixel.Texture, index: u32)) fail
{
    var image:  Canvas.Image
    var buffer: Canvas.Buffer
    for index in 8_u32
    {
        let size = index < 4 ? 64_u32 : 48_u32
        try canvas.begin(renderer, size, 48, {time: cast(f32, index), index: index})
        Swag.require(canvas.frame.width == cast(f32, size) and canvas.frame.index == index)
        let isNew = try canvas.fitImage(ref image, 4, index < 4 ? 4_u32 : 5)
        Swag.require(isNew == (index == 0 or index == 4))
        if buffer.size == 0
        {
            buffer = try canvas.createBuffer(20 * #sizeof(f32))
        }

        var push = CanvasPush{frame: canvas.frame, image: image.stored, buffer: buffer.index, red: 1}
        try canvas.dispatch(Swag.shaderOf(fillCanvas), push, 4, 5)
        push.image = image.sampled
        try canvas.draw({fragment: Swag.shaderOf(showCanvas)}, push)
        try canvas.draw({fragment: Swag.shaderOf(addGreen), blend: .Additive}, push)
        let texture = try canvas.present()
        Swag.require(texture.width == cast(s32, size) and texture.height == 48)
        check(texture, index)
    }

    canvas.destroyImage(ref image)
    canvas.destroyBuffer(ref buffer)
    canvas.destroyBuffer(ref buffer)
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
