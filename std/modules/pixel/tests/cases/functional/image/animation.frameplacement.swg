#global private

using Core, Core.Errors

#test
{
    let device = expect Gpu.CpuDevice.open({checkShaders: true})
    defer Gpu.CpuDevice.close(device)
    for extension in FrameCompositionFormats
    {
        for repeatedOver in [false, true]
        {
            let bytes = expect frameCompositionAnimationFixture(extension, repeatedOver: repeatedOver)
            let before = device.stats().dispatches
            let name = extension == ".webp" ? "test.webp" : "test.apng"
            expect checkFrameCompositionParity(name, bytes.toSlice(), device, device, repeatedOver)
            Swag.require(device.stats().dispatches > before)
        }
    }
}

#test
{
    let file = expect frameCompositionAnimationFixture(".apng")
    let bytes = file.toSlice()
    var probe = expect ImageReader.decode("test.apng", bytes, {frameCompositionPlacement: .Gpu, decodePixels: false})
    let info = expect probe.read(3)
    Swag.require(info.width == 29 and info.height == 13 and not info.pixels.count)

    var cpu = expect ImageReader.decode("test.apng", bytes, {frameCompositionPlacement: .Cpu})
    var strict = expect ImageReader.decode("test.apng", bytes, {frameCompositionPlacement: .Gpu})
    let expected = expect cpu.readFrame(1, composeAnimation: false)
    let raw = expect strict.readFrame(1, composeAnimation: false)
    assertExpandedStorage(ref raw, ref expected)
}

#test
{
    let file = expect frameCompositionAnimationFixture(".apng", .RGBA16)
    var automatic = expect ImageReader.decode("test.apng", file.toSlice())
    let native = expect automatic.read(1)
    Swag.require(native.pixelFormat == .RGBA16 and native.isValid())

    var strict = expect ImageReader.decode("test.apng", file.toSlice(), {frameCompositionPlacement: .Gpu})
    var failure: Swag.Error
    discard catch strict.read(1) into failure
    Swag.require(failure.value() is ImageProcessingError)
}

#test
{
    let device = expect Gpu.CpuDevice.open({checkShaders: true})
    defer Gpu.CpuDevice.close(device)
    var replacement = FrameCompositionDevice{borrowed: device}
    var animation: ImageReader
    animation.canvas = Image.create(5, 3, .RGBA8)
    animation.canvas.fill(Color.fromArgb(99, 23, 167, 107))
    var expected = animation.canvas

    let source = Image.create(2, 1, .BGRA8, [39_u8, 41, 97, 0, 217, 171, 33, 71])
    let descriptor = ImageFrameInfo{x: 1, y: 1, width: 2, height: 1, pixelFormat: .BGRA8}
    expected.mix(source, 1, 1, .Copy)
    expect animation.composeFrameOnGpu(descriptor, ref source, ref replacement)
    assertExpandedStorage(ref animation.canvas, ref expected)

    var over = descriptor
    over.blend = .Over
    var unopened: FrameCompositionDevice
    var failure: Swag.Error
    discard catch animation.composeFrameOnGpu(over, ref source, ref unopened) into failure
    Swag.require(failure.value() is ImageProcessingError and not unopened.owned)
    assertExpandedStorage(ref animation.canvas, ref expected)
}

#test
{
    let device = expect Gpu.CpuDevice.open({checkShaders: true})
    defer Gpu.CpuDevice.close(device)
    expect verifyAnimationAlphaGrid(device)
}
