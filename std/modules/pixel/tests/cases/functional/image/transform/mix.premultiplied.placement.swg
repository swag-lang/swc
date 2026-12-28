#global private

using Core

#test
{
    let device = expect Gpu.CpuDevice.open({checkShaders: true})
    defer Gpu.CpuDevice.close(device)
    expect verifyPremultipliedAlphaPairs(device)
    expect verifyPremultipliedMix(device)
}

#test
{
    let base = premultipliedMixInput(.RGBA8, 17, 9, 0x7AC12D01)
    let overlay = premultipliedMixInput(.BGRA8, 9, 7, 0x190E47B)
    let straight = byteMixTestImage(.RGBA8, 9, 7, 0x92194AD)
    let reference = base.mixed(overlay, -2, 1, .SourceOver)
    let automatic = expect base.mixed(overlay, -2, 1, .SourceOver, .Auto)
    Swag.require(automatic.placement == .Cpu)
    assertExpandedStorage(ref automatic.image, ref reference)

    var result = base
    requireError(try result.mix(straight, 1, 0, .SourceOver, .Gpu), ImageProcessingError)
    requireError(try result.mix(overlay, 1, 0, .Copy, .Gpu), ImageProcessingError)
    assertExpandedStorage(ref result, ref base)
    requireError(try straight.mixed(base, 0, 0, .SourceOver, .Gpu), ImageProcessingError)

    var wide = Image.create(9, 5, .RGBA16, alphaMode: .Premultiplied)
    Slice.fill(wide.pixels.toSlice(), 0_u8)
    let before = wide
    requireError(try wide.mix(before, 0, 0, .SourceOver, .Gpu), ImageProcessingError)
    assertExpandedStorage(ref wide, ref before)
}
