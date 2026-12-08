#global if #command == Swag.CompilerCommand.Test

using Swag, Core

#[Swag.TestTag("bench.blend-state-restore")]
#test
{
    const Iterations = 5_000
    var painter: Painter
    let color = Color.fromArgb(255_u8, 41_u8, 129_u8, 203_u8)
    painter.begin()
    var watch: Time.Stopwatch
    watch.start()
    for iteration in Iterations
    {
        painter.pushState()
        painter.translateTransform(1 + cast(f32, iteration & 1), 0)
        painter.setBlendingMode(.Alpha)
        painter.fillRect({0, 0, 1, 1}, color)
        painter.popState()
    }

    watch.stop()
    painter.end()

    var blendCommands = 0_u64
    for command in painter.commandBuffer
    {
        if command.op is .SetBlendingMode
        {
            blendCommands += 1
        }
    }

    Console.printf("blend-restore elapsed-us=%us commands=% blend-commands=% vertices=%\n",
                   watch.elapsedMicroseconds(),
                   painter.commandBuffer.count,
                   blendCommands,
                   painter.vertexBuffer.count)
    Swag.require(blendCommands == 1, "repeated blend modes were recorded within one submission")
}

#test
{
    const Width  = 32
    const Height = 8
    let background = Color.fromArgb(Argb.Black)
    let source     = Color.fromArgb(128_u8, 120_u8, 60_u8, 20_u8)
    var painter: Painter
    painter.begin()
    painter.setColorMaskFull()
    painter.clear(background)
    for index in 8
    {
        painter.pushState()
        painter.translateTransform(cast(f32, index * 4), 0)
        painter.setBlendingMode(.Alpha)
        painter.fillRect({0, 2, 3, 3}, source)
        painter.popState()
    }

    painter.end()
    let image = renderCpu(Width, Height, ref painter)
    assertPixel(image, 3, 3, background)
    assertPixel(image, 1, 3, Color.fromArgb(255_u8, 60_u8, 30_u8, 10_u8))
    assertPixel(image, 29, 3, Color.fromArgb(255_u8, 60_u8, 30_u8, 10_u8))

    var hash = 14695981039346656037_u64
    for byte in image.pixels
    {
        hash = (hash ^ cast(u64, byte)) * #wrap 1099511628211
    }

    Console.printf("blend-restore cpu-byte-hash=%\n", hash)
    Swag.require(hash == 9880965098524643077_u64, "blend-state recording changed CPU pixels")
}

#test
{
    var painter: Painter
    painter.begin()
    painter.setBlendingMode(.Alpha)
    painter.setShaderParam(cast(ShaderParamHandle, 17), 0_s32)
    painter.setBlendingMode(.Alpha)
    painter.end()

    var sawShaderParam = false
    var restoredBlendAfterParam = false
    for command in painter.commandBuffer
    {
        if sawShaderParam and command.op is .SetBlendingMode
        {
            restoredBlendAfterParam = true
            break
        }

        if command.op is .SetShaderParam
        {
            sawShaderParam = true
        }
    }

    Swag.require(restoredBlendAfterParam, "blend mode was not restored after shader parameter mutation")
}

#[Swag.TestTag("bench.blend-state-layer-record")]
#test
{
    const Iterations = 1_000
    var target:  RenderTarget
    var painter: Painter
    painter.begin()
    var watch: Time.Stopwatch
    watch.start()
    for iteration in Iterations
    {
        discard iteration
        painter.bindRenderTarget(ref target, true)
        painter.unbindRenderTarget()
    }

    watch.stop()
    painter.end()
    var blendCommands = 0_u64
    for command in painter.commandBuffer
    {
        if command.op is .SetBlendingMode
        {
            blendCommands += 1
        }
    }

    Console.printf("blend-layer-record elapsed-us=%us commands=% blend-commands=%\n",
                   watch.elapsedMicroseconds(),
                   painter.commandBuffer.count,
                   blendCommands)
    Swag.require(blendCommands == 2_001, "render-target transitions lost blend-state restores")
}
