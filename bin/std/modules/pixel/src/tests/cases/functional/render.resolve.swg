#global if #command == Swag.CompilerCommand.Test
#global private

using Swag, Core

// Full-target resolves must agree with the general shader, including translucent samples,
// transparent blocks, non-power-of-two factors and the first and last source rows.
func checkResolve(width, height: s32)
{
    for factor in 1 to 8
    {
        var source = Image.create(width * factor, height * factor, .BGRA8)
        for ref value, index in source.pixels
        {
            deref value = cast(u8, (index * 37 + index / 11) % 256)
        }

        Memory.clear(source.pixels.storage(), cast(u64, source.rowStride * factor))

        var cpu: RenderCpu
        cpu.begin(width, height)
        let renderer: IRenderer = ref cpu
        defer renderer.end()
        var texture = renderer.addImage(source)
        defer renderer.removeTexture(ref texture)
        var target = renderer.createRenderTarget(width, height)
        defer renderer.deleteRenderTarget(ref target)

        var images: [2] Image
        for pass in 2
        {
            var painter = Painter.create(renderer)
            painter.begin()
            painter.bindRenderTarget(ref target)
            painter.setColorMaskFull()
            painter.setBlendingMode(.Copy)
            painter.setResolveShader(factor)

            // A full-size scissor preserves the picture while selecting the general path.
            if pass
            {
                painter.setClippingRect({0, 0, width, height})
            }

            painter.drawTexture({0, 0, width, height}, {0, 0, width * factor, height * factor}, texture)
            painter.resetClippingRect()
            painter.setDefaultShader()
            painter.unbindRenderTarget()
            painter.end()
            expect renderer.draw(ref painter)
            images[pass] = renderer.readRenderTarget(ref target, 0, 0, width, height)
        }

        for value, index in images[0].pixels
        {
            Swag.require(value == images[1].pixels[index])
        }
    }
}

#test
{
    checkResolve(13, 7)
}

// Cross the work threshold with two full bands and a partial final band.
#[Swag.TestTag("parallel")]
#test
{
    let workers = Swag.workerCount()
    Swag.setWorkerCount(4)
    defer Swag.setWorkerCount(workers)
    checkResolve(128, 35)
}

// Repeated 2x2 blocks must keep the general resolve's exact rounding and alpha conversion.
// Mixed blocks between repeated runs also exercise replacement of the remembered result.
#test
{
    Swag.startWorkers()
    const Height = 65_s32
    for width in [17_s32, 257]
    {
        var source = Image.create(width * 2, Height * 2, .BGRA8)
        const Colors = [0x00000000_u32, 0x01010101, 0x7F351C59, 0x80804020,
                        0xFE417DAD, 0xFF416987, 0xFFFFFFFF, 0x00010203]
        for y in source.height
        {
            for x in source.width
            {
                let index = cast(u64, (x / 6 + y / 2)) % Colors.count
                var color = Color.fromArgb(Colors[index])
                if x / 2 % 7 == 0
                {
                    color.g = cast(u8, (x * 11 + y * 13) % 256)
                }

                let pixel = source.pixels.storage() + cast(u64, y) * cast(u64, source.rowStride) + cast(u64, x) * 4
                pixel[0] = color.b
                pixel[1] = color.g
                pixel[2] = color.r
                pixel[3] = color.a
            }
        }

        var cpu:      RenderCpu
        let renderer: IRenderer = ref cpu
        var texture = renderer.addImage(source)
        defer renderer.removeTexture(ref texture)
        var target = renderer.createRenderTarget(width, Height)
        defer renderer.deleteRenderTarget(ref target)
        var images: [2] Image
        for general, index in [false, true]
        {
            var painter = Painter.create(renderer)
            painter.begin()
            painter.bindRenderTarget(ref target)
            painter.setResolveShader(2)
            painter.setColorMaskFull()
            painter.setBlendingMode(.Copy)
            let rect = Math.Rectangle{0, 0, width, Height}

            // A full-target scissor preserves every pixel but selects the general shader.
            if general
            {
                painter.setClippingRect(rect)
            }

            painter.drawTexture(rect, {0, 0, source.width, source.height}, texture)
            painter.setDefaultShader()
            painter.unbindRenderTarget()
            painter.end()
            expect renderer.draw(ref painter)
            images[index] = renderer.readRenderTarget(ref target, 0, 0, width, Height)
        }

        for value, index in images[0].pixels
        {
            Swag.require(value == images[1].pixels[index])
        }
    }
}
