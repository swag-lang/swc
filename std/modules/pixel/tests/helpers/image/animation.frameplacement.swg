#global private

using Core

internal const FrameCompositionFormats = [".apng", ".webp"]

private func setReplacementFixturePixel(image: *Image, x, y: u64, pixel: u32)
{
    Slice.storeAt(image.pixels.toSlice(), y * cast(u64, image.rowStride) + x * 4, pixel)
}

private func setApngFixtureDisposal(bytes: [..] u8, repeatedOver: bool)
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
                bytes[start + 24] = repeatedOver ? 0_u8 : 1_u8
                bytes[start + 25] = 1    // Blend frame 2 over the restored canvas.
            }
            else if repeatedOver and index == 3
            {
                bytes[start + 25] = 1
            }

            Math.writeBigEndian(bytes, end, Hash.Crc32.compute(bytes[offset + 4 until end]))
            index += 1
        }

        offset = end + 4
    }
    Swag.require(index == 5)
}

private func setWebpFixtureDisposal(bytes: [..] u8, repeatedOver: bool)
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
            if index == 1 or (index == 2 and not repeatedOver)
            {
                bytes[start + 15] |= 1   // Clear the frame rectangle before the next frame.
            }

            if index == 2 or (index == 3 and repeatedOver)
            {
                bytes[start + 15] &= ~2_u8
            }

            index += 1
        }

        offset = start + length + (length & 1)
    }
    Swag.require(index == 5)
}

internal func frameCompositionAnimationFixture(extension: string, format: PixelFormat = .RGBA8, repeatedOver = false)->Array!{u8} fail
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
    if repeatedOver
    {
        setReplacementFixturePixel(ref third, 4, 6, 0xB67A5221)
    }
    else
    {
        setReplacementFixturePixel(ref third, 2, 4, 0x00CB8434)
    }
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
        setWebpFixtureDisposal(file.toSlice(), repeatedOver)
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
    setApngFixtureDisposal(file.toSlice(), repeatedOver)
    return file
}

internal func checkFrameCompositionParity(fileName: string, file: [..] const u8,
                                          compositionDevice: maybe Gpu.IDevice = null,
                                          statsDevice: maybe *Gpu.CpuDevice = null, repeatedOver = false) fail
    where waits
{
    var cpu = try ImageReader.decode(fileName, file, {frameCompositionPlacement: .Cpu})
    var gpu = try ImageReader.decode(fileName, file, {frameCompositionPlacement: .Gpu})
    Swag.require(gpu.info.frames.count == 5)
    Swag.require(gpu.info.frames[1].width < gpu.info.canvasWidth and gpu.info.frames[1].height < gpu.info.canvasHeight)
    Swag.require(gpu.info.frames[1].blend == .Replace and gpu.info.frames[2].blend == .Over)
    Swag.require(gpu.info.frames[1].disposal == (fileName == "test.webp" ? ImageDisposal.Background : .Previous))
    Swag.require(gpu.info.frames[2].disposal == (repeatedOver ? ImageDisposal.Keep : .Background))
    Swag.require(gpu.info.frames[3].blend == (repeatedOver ? ImageBlend.Over : .Replace))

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
        let actual = compositionDevice ?
                     try gpu.readFrame(index, composeAnimation: true, compositionDevice: compositionDevice) :
                     try gpu.read(index)
        assertExpandedStorage(ref actual, ref native)
        Swag.require(actual.metadata.count == native.metadata.count)
        if let device = statsDevice
        {
            if step == 2 or step == 3
            {
                Swag.require(device.stats().dispatches == before + 1)
            }
            else if step == 11
            {
                Swag.require(device.stats().dispatches == before)
            }
        }
    }
}

// Exercise every source/destination alpha pair. The native canvas composes
// whole four-pixel SIMD groups here, independently of the shader's scalar path.
internal func verifyAnimationAlphaGrid(device: Gpu.IDevice) fail
    where waits
{
    var gpu: ImageReader
    gpu.canvas = Image.create(261, 259, .RGBA8)
    gpu.canvas.fill(Color.fromArgb(61, 43, 217, 105))
    var source = Image.create(256, 256, .RGBA8)
    const X = 2
    const Y = 1
    let frame = ImageFrameInfo{x: X, y: Y, width: 256, height: 256, pixelFormat: .RGBA8, blend: .Over}
    let bottom = gpu.canvas.height - Y - frame.height
    let canvas = gpu.canvas.pixels.toSlice()
    let overlay = source.pixels.toSlice()
    for destinationAlpha in 256_u32
    {
        for sourceAlpha in 256_u32
        {
            let background = ((sourceAlpha * 19 + destinationAlpha * 13) & 255) |
                             ((sourceAlpha & 1 == 0 ? 255_u32 : 0_u32) << 8) |
                             ((destinationAlpha ^ 217) << 16) | (destinationAlpha << 24)
            let foreground = ((destinationAlpha * 101 + sourceAlpha * 11) & 255) |
                             ((sourceAlpha ^ 107) << 8) |
                             ((destinationAlpha & 1 == 1 ? 255_u32 : 0_u32) << 16) | (sourceAlpha << 24)
            let target = cast(u64, cast(u32, bottom) + destinationAlpha) * cast(u64, gpu.canvas.rowStride)
            let at = cast(u64, destinationAlpha) * cast(u64, source.rowStride)
            Slice.storeAt(canvas, target + (X + sourceAlpha) * 4, background)
            Slice.storeAt(overlay, at + sourceAlpha * 4, foreground)
        }
    }

    var cpu: ImageReader
    cpu.canvas = gpu.canvas
    var composition = FrameCompositionDevice{borrowed: device}
    try cpu.composite!{false}(frame, source, ref composition)
    try gpu.composeFrameOnGpu(frame, ref source, ref composition)
    assertExpandedStorage(ref gpu.canvas, ref cpu.canvas)
}
