#global if #command == Swag.CompilerCommand.Test
#global private

using Core

// Packing four nearest samples preserves the scalar texel, coverage and color mask.
#test
{
    const Width  = 13
    const Height = 9
    var colors: [Width * Height * 3] u8
    for i in colors.count
    {
        colors[i] = cast(u8, (i * 43 + i / 3 * 7) & 255)
    }

    let picture    = Image.create(Width, Height, .RGB8, colors)
    let background = Color.fromArgb(177_u8, 41, 81, 146)
    for format in [PixelFormat.RGB8, .BGR8, .Gray8]
    {
        let source = picture.convertedTo(format)
        var cpu: RenderCpu
        cpu.begin(77, 61)
        let renderer: IRenderer = ref cpu
        var texture = cpu.addBorrowedImage(ref source)
        defer renderer.end()
        defer renderer.removeTexture(ref texture)
        var outputs: [2] Image
        for index in outputs.count
        {
            var painter = Painter.createScanline(ref cpu)
            painter.begin()
            painter.setColorMaskFull()
            painter.clear(background)
            painter.setColorMaskColor()
            painter.setInterpolationMode(.Pixel)
            painter.pushClippingRect({3, 5, 65, 51})
            painter.setTransform(Math.Transform2{1.25, 0, 0, 1.125, -2.375, 4.375})
            painter.drawTexture({0, 0, 56, 49}, texture)
            painter.popClippingRect()
            painter.end()

            // Keep the command stream identical while selecting the general sampler.
            painter.useScanlineFills = index == 0
            expect renderer.draw(ref painter)
            outputs[index] = cpu.surfaceImage()
        }

        Swag.require(Slice.equals(outputs[0].pixels.toSlice(), outputs[1].pixels.toSlice()))
        Swag.require(outputs[0].pixelColor(32, 24) != background)
    }
}

// A boundary on the fixed texel grid keeps the result of the original triangles.
#test
{
    const Samples = [20_u8, 193, 157, 36, 49, 224, 127, 71, 218, 183, 15, 97]
    let source = Image.create(4, 3, .Gray8, Samples)
    var cpu: RenderCpu
    cpu.begin(31, 43)
    let renderer: IRenderer = ref cpu
    var texture = cpu.addBorrowedImage(ref source)
    defer renderer.end()
    defer renderer.removeTexture(ref texture)
    for position in [0.25_f32, 0.505859375_f32]
    {
        var outputs: [2] Image
        for index in outputs.count
        {
            var painter = Painter.createScanline(ref cpu)
            painter.begin()
            painter.clear(Color.fromArgb(Argb.White))
            painter.setColorMaskColor()
            painter.setInterpolationMode(.Pixel)
            painter.pushClippingRect({3, 5, 15, 24})
            painter.setTransform(Math.Transform2{12, 0, 0, 16, position, 4})
            painter.drawTexture({0, 0, 1, 1}, texture)
            painter.popClippingRect()
            painter.end()
            painter.useScanlineFills = index == 0
            expect renderer.draw(ref painter)
            outputs[index] = cpu.surfaceImage()
        }

        Swag.require(Slice.equals(outputs[0].pixels.toSlice(), outputs[1].pixels.toSlice()))
    }
}

// A magnified rectangle can reuse rows and columns beyond the small local buffers.
#test
{
    const Samples = [20_u8, 193, 157, 36, 49, 224, 127, 71, 218, 183, 15, 97]
    let source = Image.create(4, 3, .Gray8, Samples)
    let white  = Color.fromArgb(Argb.White)
    var cpu: RenderCpu
    cpu.begin(351, 281)
    let renderer: IRenderer = ref cpu
    var texture = cpu.addBorrowedImage(ref source)
    defer renderer.end()
    defer renderer.removeTexture(ref texture)
    var outputs: [2] Image
    for index in outputs.count
    {
        var painter = Painter.createScanline(ref cpu)
        painter.begin()
        painter.clear(white)
        painter.setColorMaskColor()
        painter.setInterpolationMode(.Pixel)
        painter.setTransform(Math.Transform2.createTranslation(9, 11))
        painter.drawTexture({0, 0, 312, 252}, texture)
        painter.end()
        painter.useScanlineFills = index == 0
        expect renderer.draw(ref painter)
        outputs[index] = cpu.surfaceImage()
    }

    Swag.require(Slice.equals(outputs[0].pixels.toSlice(), outputs[1].pixels.toSlice()))
    Swag.require(outputs[0].pixelColor(80, 40) != white)
}
