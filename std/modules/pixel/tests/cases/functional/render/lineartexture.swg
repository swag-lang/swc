#global private

using Core

impl Painter
{
    // Keep the vertex order and paint state while submitting the two triangles separately.
    mtd splitFirstRectangle()
    {
        for index in .commandBuffer.count
        {
            let command = .commandBuffer[index]
            if command.op is .DrawTriangles and command.drawTriangles.count >= 6
            {
                let triangles = command.drawTriangles
                .commandBuffer[index].op = .DrawTriangles{triangles.start, 3, triangles.bbMin, triangles.bbMax}
                var second: Command
                second.op = .DrawTriangles{triangles.start + 3, 3, triangles.bbMin, triangles.bbMax}
                .commandBuffer.insertAt(index + 1, second)
                if triangles.count > 6
                {
                    var rest: Command
                    rest.op = .DrawTriangles{triangles.start + 6, triangles.count - 6, triangles.bbMin, triangles.bbMax}
                    .commandBuffer.insertAt(index + 2, rest)
                }

                return
            }
        }

        Swag.require(false)
    }
}

// A fractional scale, clipped edge and translucent texels all keep their triangle result.
#test
{
    const Width  = 13
    const Height = 9
    var rgba: [Width * Height * 4] u8
    for i in rgba.count
    {
        rgba[i] = cast(u8, (i * 43 + i / 3 * 7) & 255)
    }

    let picture = Image.create(Width, Height, .RGBA8, rgba)
    for format in [PixelFormat.RGBA8, .BGRA8, .RGB8, .BGR8, .Gray8]
    {
        let source = picture.convertedTo(format)
        for canvasWidth in [77_s32, 221]
        {
            var cpu: RenderCpu
            cpu.begin(canvasWidth, 61)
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
                painter.clear(Color.fromArgb(177_u8, 41, 81, 146))
                painter.setColorMaskColor()
                painter.setInterpolationMode(.Linear)
                painter.pushClippingRect({3, 5, cast(f32, canvasWidth - 12), 51})
                painter.setTransform(Math.Transform2{1.25, 0, 0, 1.125, -2.375, 4.375})
                painter.drawTexture({0, 0, cast(f32, canvasWidth - 21), 49}, texture)
                painter.popClippingRect()
                painter.end()
                if index != 0
                {
                    painter.splitFirstRectangle()
                }

                expect renderer.draw(ref painter)
                outputs[index] = cpu.surfaceImage()
            }

            Swag.require(Slice.equals(outputs[0].pixels.toSlice(), outputs[1].pixels.toSlice()))
            Swag.require(outputs[0].pixelColor(32, 24).a == 177)
        }
    }
}

// Packed fringe and affine samples keep the clipped scalar coverage and colors.
#test
{
    const Width  = 13
    const Height = 9
    var rgba: [Width * Height * 4] u8
    for i in rgba.count
    {
        rgba[i] = cast(u8, (i * 43 + i / 3 * 7) & 255)
    }

    let picture    = Image.create(Width, Height, .RGBA8, rgba)
    let background = Color.fromArgb(177_u8, 41, 81, 146)
    for affine in [false, true]
    {
        let row = affine ? 26_s32 : 4_s32
        for format in [PixelFormat.RGBA8, .BGRA8, .RGB8, .BGR8, .Gray8]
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
                painter.setInterpolationMode(.Linear)
                painter.setTransform(affine ? Math.Transform2{0.91, 0.42, -0.33, 1.08, 11.375, -2.625} :
                                     Math.Transform2{1.25, 0, 0, 1.125, -2.375, 4.375})
                if index == 0
                {
                    painter.pushClippingSurfaceRect({0, cast(f32, row), 77, 1})
                    painter.drawTexture({0, 0, 56, 49}, texture)
                    painter.popClippingRect()
                }
                else
                {
                    for column in 77
                    {
                        painter.pushClippingSurfaceRect({cast(f32, column), cast(f32, row), 1, 1})
                        painter.drawTexture({0, 0, 56, 49}, texture)
                        painter.popClippingRect()
                    }
                }

                painter.end()
                expect renderer.draw(ref painter)
                outputs[index] = cpu.surfaceImage()
            }

            Swag.require(Slice.equals(outputs[0].pixels.toSlice(), outputs[1].pixels.toSlice()))
            Swag.require(outputs[0].pixelColor(32, row) != background)
        }
    }
}

// A constant straight color can keep its RGB channels while interpolating coverage.
#test
{
    const Width  = 13
    const Height = 9
    var rgba: [Width * Height * 4] u8
    for i in Width * Height
    {
        let weights = [0_u8, 1, 127, 254, 255]
        rgba[i * 4]     = 28
        rgba[i * 4 + 1] = 77
        rgba[i * 4 + 2] = 169
        rgba[i * 4 + 3] = weights[i % weights.count]
    }

    let picture    = Image.create(Width, Height, .RGBA8, rgba)
    let background = Color.fromArgb(177_u8, 41, 81, 146)
    for format in [PixelFormat.RGBA8, .BGRA8]
    {
        let source = picture.convertedTo(format)
        #static if not Core.BIG_ENDIAN
        {
            Swag.require(CpuTexture.borrowedUniformRgb(ref source) == 0xFF1C_4DA9_u32)
            var uneven = picture.convertedTo(format)
            uneven.pixels[uneven.byteCount - 4] ^= 1
            Swag.require(CpuTexture.borrowedUniformRgb(ref uneven) == 0)
        }

        var cpu: RenderCpu
        cpu.begin(77, 61)
        let renderer: IRenderer = ref cpu
        var borrowed = cpu.addBorrowedImage(ref source)
        var owned    = renderer.addImage(source)
        defer renderer.end()
        defer renderer.removeTexture(ref borrowed)
        defer renderer.removeTexture(ref owned)

        // Exercise both the cached and per-destination-row sampling paths.
        for height in [7.0_f32, 49.0_f32]
        {
            var outputs: [2] Image
            for index in outputs.count
            {
                var painter = Painter.createScanline(ref cpu)
                painter.begin()
                painter.setColorMaskFull()
                painter.clear(background)
                painter.setColorMaskColor()
                painter.setInterpolationMode(.Linear)
                painter.pushClippingRect({3, 5, 65, 51})
                painter.setTransform(Math.Transform2{1.25, 0, 0, 1.125, -2.375, 4.375})
                painter.drawTexture({0, 0, 56, height}, index == 0 ? borrowed : owned)
                painter.popClippingRect()
                painter.end()
                expect renderer.draw(ref painter)
                outputs[index] = cpu.surfaceImage()
            }

            Swag.require(Slice.equals(outputs[0].pixels.toSlice(), outputs[1].pixels.toSlice()))
            Swag.require(outputs[0].pixelColor(32, 8) != background)
        }
    }
}

// At these sizes, the coordinate of the first texel rounds to just below zero, and its weight to a whole one.
// The picture drawn at its own size must still come out unchanged, but for the two truncations of a filter.
#test
{
    for size in [41_s32, 47, 55, 61]
    {
        for format in [Pixel.PixelFormat.Gray8, .BGR8, .RGBA8, .BGRA8]
        {
            var source = Image.create(size, size, format)
            let hasAlpha = source.bytesPerPixel == 4
            for index in source.pixels.count
            {
                source.pixels[index] = hasAlpha and index % 4 == 3 ? 255 : cast(u8, (index * 37 + index / 91) & 127)
            }

            var cpu:      RenderCpu
            let renderer: IRenderer = ref cpu
            renderer.init()
            var texture = renderer.addImage(source)
            defer renderer.removeTexture(ref texture)
            var target = renderer.createRenderTarget(size + 4, size + 4)
            defer renderer.deleteRenderTarget(ref target)

            var painter = Painter.create(renderer)
            painter.begin()
            painter.useScanlineFills = true
            painter.bindRenderTarget(ref target)
            painter.clear(Color.fromArgb(Argb.Black))
            painter.setInterpolationMode(.Linear)
            painter.drawTexture({2, 2, size, size}, texture)
            painter.unbindRenderTarget()
            painter.end()
            expect renderer.draw(ref painter)

            let image = renderer.readRenderTarget(ref target, 0, 0, size + 4, size + 4)
            for y in size
            {
                for x in size
                {
                    let drawn    = image.pixelColor(x + 2, y + 2)
                    let expected = source.pixelColor(x, y)
                    Swag.require(Math.abs(cast(s32, drawn.r) - cast(s32, expected.r)) <= 2)
                    Swag.require(Math.abs(cast(s32, drawn.g) - cast(s32, expected.g)) <= 2)
                    Swag.require(Math.abs(cast(s32, drawn.b) - cast(s32, expected.b)) <= 2)
                }
            }
        }
    }
}
