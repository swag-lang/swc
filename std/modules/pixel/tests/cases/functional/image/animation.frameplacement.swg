#global private

using Core, Core.Errors

#test
{
    let device = expect Gpu.CpuDevice.open({checkShaders: true})
    defer Gpu.CpuDevice.close(device)
    for extension in FrameReplacementFormats
    {
        let bytes = expect frameReplacementAnimationFixture(extension)
        let before = device.stats().dispatches
        let name = extension == ".webp" ? "test.webp" : "test.apng"
        expect checkFrameReplacementParity(name, bytes.toSlice(), device, device)
        Swag.require(device.stats().dispatches > before)
    }
}

#test
{
    let file = expect frameReplacementAnimationFixture(".apng")
    let bytes = file.toSlice()
    var probe = expect ImageReader.decode("test.apng", bytes, {frameReplacePlacement: .Gpu, decodePixels: false})
    let info = expect probe.read(3)
    Swag.require(info.width == 29 and info.height == 13 and not info.pixels.count)

    var cpu = expect ImageReader.decode("test.apng", bytes, {frameReplacePlacement: .Cpu})
    var strict = expect ImageReader.decode("test.apng", bytes, {frameReplacePlacement: .Gpu})
    let expected = expect cpu.readFrame(1, composeAnimation: false)
    let raw = expect strict.readFrame(1, composeAnimation: false)
    assertExpandedStorage(ref raw, ref expected)
}

#test
{
    let file = expect frameReplacementAnimationFixture(".apng", .RGBA16)
    var automatic = expect ImageReader.decode("test.apng", file.toSlice())
    let native = expect automatic.read(1)
    Swag.require(native.pixelFormat == .RGBA16 and native.isValid())

    var strict = expect ImageReader.decode("test.apng", file.toSlice(), {frameReplacePlacement: .Gpu})
    var failure: Swag.Error
    discard catch strict.read(1) into failure
    Swag.require(failure.value() is ImageProcessingError)
}

#test
{
    let device = expect Gpu.CpuDevice.open({checkShaders: true})
    defer Gpu.CpuDevice.close(device)
    var replacement = FrameReplacementDevice{borrowed: device}
    var animation: ImageReader
    animation.canvas = Image.create(5, 3, .RGBA8)
    animation.canvas.fill(Color.fromArgb(99, 23, 167, 107))
    var expected = animation.canvas

    let source = Image.create(2, 1, .BGRA8, [39_u8, 41, 97, 0, 217, 171, 33, 71])
    let descriptor = ImageFrameInfo{x: 1, y: 1, width: 2, height: 1, pixelFormat: .BGRA8}
    expected.mix(source, 1, 1, .Copy)
    expect animation.replaceFrameOnGpu(descriptor, ref source, ref replacement)
    assertExpandedStorage(ref animation.canvas, ref expected)
}
