#global #[Swag.StrictSafety]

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

        Slice.fill(source.pixels.toSlice()[0 until cast(u64, source.rowStride * factor)], 0_u8)

        var cpu: RenderCpu
        cpu.begin(width, height)
        defer cpu.IRenderer.end()
        var texture = cpu.IRenderer.addImage(source)
        defer cpu.IRenderer.removeTexture(ref texture)
        var target = cpu.IRenderer.createRenderTarget(width, height)
        defer cpu.IRenderer.deleteRenderTarget(ref target)

        func renderPass(cpu: *RenderCpu, target: *RenderTarget, texture: Texture, width, height, factor: s32, general: bool)->Image
            where ends cpu
        {
            var painter: Painter
            painter.begin()
            painter.bindRenderTarget(target)
            painter.setColorMaskFull()
            painter.setBlendingMode(.Copy)
            painter.setResolveShader(factor)

            // A full-size scissor preserves the picture while selecting the general path.
            if general
            {
                painter.setClippingRect({0, 0, width, height})
            }

            painter.drawTexture({0, 0, width, height}, {0, 0, width * factor, height * factor}, texture)
            painter.resetClippingRect()
            painter.setDefaultShader()
            painter.unbindRenderTarget()
            painter.end()
            expect cpu.IRenderer.draw(ref painter)
            return cpu.IRenderer.readRenderTarget(target, 0, 0, width, height)
        }

        var images: [2] Image
        for general, index in [false, true]
        {
            images[index] = renderPass(ref cpu, ref target, texture, width, height, factor, general)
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

                let offset = cast(u64, y) * cast(u64, source.rowStride) + cast(u64, x) * 4
                let pixel  = source.pixels.toSlice()[offset until offset + 4]
                pixel[0] = color.b
                pixel[1] = color.g
                pixel[2] = color.r
                pixel[3] = color.a
            }
        }

        var cpu: RenderCpu
        var texture = cpu.IRenderer.addImage(source)
        defer cpu.IRenderer.removeTexture(ref texture)
        var target = cpu.IRenderer.createRenderTarget(width, Height)
        defer cpu.IRenderer.deleteRenderTarget(ref target)

        func renderPass(cpu: *RenderCpu, target: *RenderTarget, texture: Texture, width, height: s32, general: bool)->Image
            where ends cpu
        {
            var painter: Painter
            painter.begin()
            painter.bindRenderTarget(target)
            painter.setResolveShader(2)
            painter.setColorMaskFull()
            painter.setBlendingMode(.Copy)
            let rect = Math.Rectangle{0, 0, width, height}

            // A full-target scissor preserves every pixel but selects the general shader.
            if general
            {
                painter.setClippingRect(rect)
            }

            painter.drawTexture(rect, {0, 0, width * 2, height * 2}, texture)
            painter.setDefaultShader()
            painter.unbindRenderTarget()
            painter.end()
            expect cpu.IRenderer.draw(ref painter)
            return cpu.IRenderer.readRenderTarget(target, 0, 0, width, height)
        }

        var images: [2] Image
        for general, index in [false, true]
        {
            images[index] = renderPass(ref cpu, ref target, texture, width, Height, general)
        }

        for value, index in images[0].pixels
        {
            Swag.require(value == images[1].pixels[index])
        }
    }
}
