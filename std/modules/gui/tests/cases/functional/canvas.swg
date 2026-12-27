#global private

using Core, Gpu

// The processor runs the steps of a canvas, and the texture of the painter holds what they draw.
#test
{
    var renderer: Pixel.RenderCpu
    var canvas:   Canvas.WindowContext
    expect canvas.open({software: true})
    defer canvas.close()
    Swag.require(canvas.cpu != null)
    let view: *Canvas.WindowContext = ref canvas
    expect drawCanvasImages(ref canvas, ref renderer, func|view|(_: Pixel.Texture, _: u32)
    {
        requireCanvasCorners(canvasImage(expect (unwrap view.device).readTargetTexels(view.target)))
    })
}

// A draw goes in an image of the canvas, and an image without a draw is black.
#test
{
    var renderer: Pixel.RenderCpu
    var canvas:   Canvas.WindowContext
    expect canvas.open({software: true})
    defer canvas.close()
    expect canvas.begin(ref renderer, 8, 8, {})
    let image = expect canvas.drawing.createImage!{.Rgba16F}(8, 8)
    var push  = ShownPush{frame: canvas.drawing.frame}
    expect canvas.drawing.draw({fragment: Swag.shaderOf(addGreen), into: ref image}, push)
    discard expect canvas.present()
    let device = unwrap canvas.device
    let texels = expect device.readTextureTexels(TextureView{texture: image.texture})
    Swag.require(texels.format == .Rgba16Float)
    let green = Slice.loadAt!{u16}(texels.bytes.toSlice(), (cast(u64, texels.width) + 1) * 8 + 2)
    Swag.require(green == 0x3C00)
    Swag.require(canvasImage(expect device.readTargetTexels(canvas.target)).pixelColor(1, 1).argb == Pixel.Argb.Black)
}

// A buffer starts with every element that the program gives, and with zeros after them.
#test
{
    var renderer: Pixel.RenderCpu
    var canvas:   Canvas.WindowContext
    expect canvas.open({software: true})
    defer canvas.close()
    expect canvas.begin(ref renderer, 8, 8, {})
    let tints: [3] Tint = [{5, [1, 0, 0, 1]}, {6, [0, 1, 0, 1]}, {7, [0, 0, 1, 1]}]
    let buffer = expect canvas.drawing.createBuffer!{Tint}(4, tints)
    Swag.require(buffer.count == 4)
    expect canvas.drawing.draw({fragment: Swag.shaderOf(showTint)}, TintsPush{frame: canvas.drawing.frame, tints: buffer.constElements})
    discard expect canvas.present()
    let device = unwrap canvas.device
    Swag.require(canvasImage(expect device.readTargetTexels(canvas.target)).pixelColor(1, 1).argb == Pixel.Argb.Blue)
}
