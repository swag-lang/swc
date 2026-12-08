#global if #command == Swag.CompilerCommand.Test
#global private

using Swag, Core

private struct ClipRecordingResult
{
    elapsedUs:    u64
    clipCommands: u64
    commandCount: u64
}

private func recordClippedStateBatch(painter: *Painter)->ClipRecordingResult
{
    const CycleCount = 4096

    painter.begin()
    painter.setColorMaskFull()
    painter.clear(Argb.Black)
    painter.setClippingRect({8, 8, 48, 48})

    var watch: Time.Stopwatch
    watch.restart()
    for CycleCount
    {
        painter.pushState()
        painter.translateTransform(0.125, 0)
        painter.popState()
    }

    var result: #returntype
    result.elapsedUs = watch.elapsedMicroseconds()
    painter.fillRect({0, 0, 64, 64}, Argb.Red)
    painter.end()

    for command in painter.commandBuffer where command.op is .SetClippingRect
    {
        result.clipCommands += 1
    }

    result.commandCount = painter.commandBuffer.count
    return result
}

private func hashImage(image: *Image)->u64
{
    var hash = 14695981039346656037_u64
    for y in image.height
    {
        for x in image.width
        {
            hash = (hash ^ cast(u64, image.pixelColor(cast(s32, x), cast(s32, y)).argb)) * #wrap 1099511628211_u64
        }
    }

    return hash
}

#[Swag.TestTag("functional.pixel.clip.recording")]
#test
{
    var painter: Painter
    for 3
    {
        discard recordClippedStateBatch(ref painter)
    }

    var result: ClipRecordingResult
    for sample in 7
    {
        result = recordClippedStateBatch(ref painter)
        Console.println("clip-record sample=", sample, " elapsed_us=", result.elapsedUs, " clips=", result.clipCommands, " commands=", result.commandCount)
    }

    Swag.require(result.clipCommands == 1)
    var image = renderCpu(64, 64, ref painter)
    Swag.require(image.isValid())
    Swag.require(image.pixelColor(8, 8) == Color.fromArgb(Argb.Red))
    Swag.require(image.pixelColor(7, 8) == Color.fromArgb(Argb.Black))
    Swag.require(image.pixelColor(55, 55) == Color.fromArgb(Argb.Red))
    Swag.require(image.pixelColor(56, 55) == Color.fromArgb(Argb.Black))
    Swag.require(hashImage(ref image) == 2547736932302283557_u64)
}
