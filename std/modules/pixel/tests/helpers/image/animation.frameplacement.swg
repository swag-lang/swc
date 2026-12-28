#global private

using Core

internal const FrameReplacementFormats = [".apng", ".webp"]

private func setReplacementFixturePixel(image: *Image, x, y: u64, pixel: u32)
{
    Slice.storeAt(image.pixels.toSlice(), y * cast(u64, image.rowStride) + x * 4, pixel)
}

private func setApngFixtureDisposal(bytes: [..] u8)
{
    var offset = 8_u64
    var index: u32
    while offset + 12 <= bytes.count
    {
        let length = cast(u64, Math.readBigEndian!{u32}(bytes, offset))
        let start = offset + 8
        let end = start + length
        if Slice.equals(bytes[offset + 4 until start], "fcTL")
        {
            if index == 1
            {
                bytes[start + 24] = 2    // Restore the canvas before frame 1.
            }
            else if index == 2
            {
                bytes[start + 24] = 1    // Clear frame 2 before frame 3.
                bytes[start + 25] = 1    // Blend frame 2 over the restored canvas.
            }

            Math.writeBigEndian(bytes, end, Hash.Crc32.compute(bytes[offset + 4 until end]))
            index += 1
        }

        offset = end + 4
    }
    Swag.require(index == 5)
}

private func setWebpFixtureDisposal(bytes: [..] u8)
{
    var offset = 12_u64
    var index: u32
    while offset + 8 <= bytes.count
    {
        let length = cast(u64, Math.readLittleEndian!{u32}(bytes, offset + 4))
        let start = offset + 8
        let kind = bytes[offset until offset + 4]
        if Slice.equals(kind, "ANIM")
        {
            Math.writeLittleEndian(bytes, start, 0x913495BF_u32)
        }
        else if Slice.equals(kind, "ANMF")
        {
            if index == 1 or index == 2
            {
                bytes[start + 15] |= 1   // Clear the frame rectangle before the next frame.
            }

            if index == 2
            {
                bytes[start + 15] &= ~2_u8
            }

            index += 1
        }

        offset = start + length + (length & 1)
    }
    Swag.require(index == 5)
}

internal func frameReplacementAnimationFixture(extension: string, format: PixelFormat = .RGBA8)->Array!{u8} fail
{
    var base = Image.create(29, 13, .RGBA8)
    for ref sample, index in base.pixels.toSlice()
    {
        deref sample = cast(u8, (index * 47 + index / 317 + (index % 7) * 67) & 255)
    }

    var first = base
    setReplacementFixturePixel(ref first, 3, 5, 0x00C05937)
    var second = first
    setReplacementFixturePixel(ref second, 4, 6, 0x42DB347F)
    var third = second
    setReplacementFixturePixel(ref third, 2, 4, 0x00CB8434)
    var replacement = third
    replacement.fill(Color.fromArgb(212, 31, 69, 195))
    let frames = [ref base, ref first, ref second, ref third, ref replacement]

    let path = makeTempImagePath(extension, prefix: "frame-replace-placement-")
    defer discard catch File.delete(path)
    if extension == ".webp"
    {
        var writer = try Webp.AnimationWriter.create(path, base.width, base.height, {cropChangedFrames: true})
        for frame in frames
        {
            try writer.addFrame(deref frame, 17)
        }
        try writer.end()

        var file = try File.readAllBytes(path)
        setWebpFixtureDisposal(file.toSlice())
        return file
    }

    var writer = try Png.AnimationWriter.create(path, base.width, base.height, {pixelFormat: format, png: {interlace: true}})
    for frame in frames
    {
        let converted = frame.convertedTo(format)
        try writer.addFrame(converted, 17)
    }
    try writer.end()
    var file = try File.readAllBytes(path)
    setApngFixtureDisposal(file.toSlice())
    return file
}

internal func checkFrameReplacementParity(fileName: string, file: [..] const u8,
                                          replacementDevice: maybe Gpu.IDevice = null,
                                          statsDevice: maybe *Gpu.CpuDevice = null) fail
    where waits
{
    var cpu = try ImageReader.decode(fileName, file, {frameReplacePlacement: .Cpu})
    var gpu = try ImageReader.decode(fileName, file, {frameReplacePlacement: .Gpu})
    Swag.require(gpu.info.frames.count == 5)
    Swag.require(gpu.info.frames[1].width < gpu.info.canvasWidth and gpu.info.frames[1].height < gpu.info.canvasHeight)
    Swag.require(gpu.info.frames[1].blend == .Replace and gpu.info.frames[2].blend == .Over)
    Swag.require(gpu.info.frames[1].disposal == (fileName == "test.webp" ? ImageDisposal.Background : .Previous))
    Swag.require(gpu.info.frames[2].disposal == .Background)

    // Start with a forward read through the disposal transitions, then seek back
    // and jump to a full replacement that can restart PNG replay.
    for index, step in [0_u32, 1, 2, 3, 4, 0, 4, 2, 3, 1, 4, 4]
    {
        var before: u64
        if let device = statsDevice
        {
            before = device.stats().dispatches
        }
        let native = try cpu.read(index)
        let actual = replacementDevice ?
                     try gpu.readFrame(index, composeAnimation: true, replacementDevice: replacementDevice) :
                     try gpu.read(index)
        assertExpandedStorage(ref actual, ref native)
        Swag.require(actual.metadata.count == native.metadata.count)
        if let device = statsDevice
        {
            if step == 2 or step == 11
            {
                Swag.require(device.stats().dispatches == before)
            }
        }
    }
}
