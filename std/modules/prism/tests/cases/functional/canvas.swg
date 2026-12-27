#global private

using Core

// The processor runs the steps of a canvas, and the texture of the painter holds what they draw.
#test
{
    var renderer: Pixel.RenderCpu
    var canvas:   Canvas.Context
    expect canvas.open({software: true})
    defer canvas.close()
    Swag.require(canvas.isSoftware())
    let view: *Canvas.Context = ref canvas
    expect drawCanvasImages(ref canvas, ref renderer, func|view|(_: Pixel.Texture, _: u32)
    {
        requireCanvasCorners(expect view.gpu().readTarget(view.target))
    })
}

// A draw goes in an image of the canvas, and an image without a draw is black.
#test
{
    var renderer: Pixel.RenderCpu
    var canvas:   Canvas.Context
    expect canvas.open({software: true})
    defer canvas.close()
    expect canvas.begin(ref renderer, 8, 8, {})
    let image = expect canvas.createImage!{.Rgba16F}(8, 8)
    var push  = CanvasPush{frame: canvas.frame}
    expect canvas.draw({fragment: Swag.shaderOf(addGreen), into: ref image}, push)
    discard expect canvas.present()
    Swag.require((expect canvas.gpu().readTexture(TextureView{texture: image.texture})).pixelColor(1, 1).g > 200)
    Swag.require((expect canvas.gpu().readTarget(canvas.target)).pixelColor(1, 1).argb == Pixel.Argb.Black)
}

// The coordinates of a canvas put zero at the center and keep circles round.
#test
{
    let frame = Canvas.Frame{width: 200, height: 100, pointer: [200, 50, 0, 0]}
    let right = frame.place([1, 0.5])
    Swag.require(right.x == 2 and right.y == 0)
    let pointer = frame.pointerPlace()
    Swag.require(pointer.x == 2 and pointer.y == 0)
}
