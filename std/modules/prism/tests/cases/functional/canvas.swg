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
        requireCanvasCorners(expect Prism.readTarget(view.gpu(), view.target))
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
    Swag.require((expect Prism.readTexture(canvas.gpu(), TextureView{texture: image.texture})).pixelColor(1, 1).g > 200)
    Swag.require((expect Prism.readTarget(canvas.gpu(), canvas.target)).pixelColor(1, 1).argb == Pixel.Argb.Black)
}

// A buffer starts with every element that the program gives, and with zeros after them.
#test
{
    var renderer: Pixel.RenderCpu
    var canvas:   Canvas.Context
    expect canvas.open({software: true})
    defer canvas.close()
    expect canvas.begin(ref renderer, 8, 8, {})
    let tints: [3] Tint = [{5, [1, 0, 0, 1]}, {6, [0, 1, 0, 1]}, {7, [0, 0, 1, 1]}]
    let buffer = expect canvas.createBuffer!{Tint}(4, tints)
    Swag.require(buffer.count == 4)
    expect canvas.draw({fragment: Swag.shaderOf(showTint)}, TintsPush{frame: canvas.frame, tints: buffer.constElements})
    discard expect canvas.present()
    Swag.require((expect Prism.readTarget(canvas.gpu(), canvas.target)).pixelColor(1, 1).argb == Pixel.Argb.Blue)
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

// Only the canvas makes the values that give an image or a buffer to a shader. A field that a program can write would turn one of
// them into another, since a structure with the same fields converts.
#test
{
    for type in [#type Canvas.Sampler, #type Canvas.Sampled, #type Canvas.Texels!{.Rgba16F}, #type Canvas.ConstTexels!{.Rgba16F},
                 #type Canvas.Elements!{f32}, #type Canvas.ConstElements!{f32}]
    {
        let info   = assume cast(*const Swag.TypeInfoStruct, type)
        let fields = unwrap info.fields
        Swag.require(info.sizeof == 4 and fields.count == 1)
        Swag.require(cast(bool, fields[0].flags & Swag.TypeValueFlags.Internal), info.name)
    }
}
