#global #[Swag.StrictSafety]
#global namespace ImageStatistics

using Core, Core.Math, Core.Math.Simd

private struct HaarThumbnailPush
{
    source:              Gpu.Canvas.ConstElements!{u32}
    coordinates:         Gpu.Canvas.ConstElements!{U32x4}
    target:              Gpu.Canvas.Elements!{f32}
    imageWidth, imageHeight: u32
    size, blueFirst:      u32
}

private func readHaarGray(push: HaarThumbnailPush, x, y: u32)->f32
{
    let packed = push.source[(push.imageHeight - 1 - y) * push.imageWidth + x]
    let low = cast(u8, packed & 255)
    let green = cast(u8, (packed >> 8) & 255)
    let high = cast(u8, (packed >> 16) & 255)
    let red = push.blueFirst != 0 ? high : low
    let blue = push.blueFirst != 0 ? low : high
    let color = Color.fromArgb(255_u8, red, green, blue)
    return color.grayscaleValue()
}

#[Swag.Shader.Compute(8, 8), Swag.Shader.StrictFloat32]
private func haarThumbnailShader(push: HaarThumbnailPush)
{
    let at = Swag.Shader.globalInvocationId()
    if at.x >= push.size or at.y >= push.size
    {
        return
    }

    let x = push.coordinates[at.x]
    let y = push.coordinates[push.size + at.y]
    let gray00 = readHaarGray(push, x.x, y.x)
    let gray10 = readHaarGray(push, x.y, y.x)
    let gray01 = readHaarGray(push, x.x, y.y)
    let gray11 = readHaarGray(push, x.y, y.y)
    push.target[at.y * push.size + at.x] = haarBilinear(gray00, gray10, gray01, gray11,
                                                        cast #bit(f32, x.z), cast #bit(f32, y.z))
}

private struct HaarLevelPush
{
    source:                       Gpu.Canvas.ConstElements!{f32}
    target:                       Gpu.Canvas.Elements!{f32}
    size, active, vertical:       u32
}

#[Swag.Shader.Compute(8, 8), Swag.Shader.StrictFloat32]
private func haarLevelShader(push: HaarLevelPush)
{
    let at = Swag.Shader.globalInvocationId()
    if at.x >= push.active or at.y >= push.active
    {
        return
    }

    let vertical = push.vertical != 0
    let axis = vertical ? at.y : at.x
    let half = push.active / 2
    let first = (axis % half) * 2
    let origin = vertical ? first * push.size + at.x : at.y * push.size + first
    let stride = vertical ? push.size : 1
    push.target[at.y * push.size + at.x] = haarPair(push.source[origin], push.source[origin + stride], axis >= half)
}

private func haarCoordinateWords(at, extent: s32, scale: f32)->U32x4
{
    let coordinate = haarSampleAxis(at, extent, scale)
    return [cast(u32, coordinate.first), cast(u32, coordinate.second), cast #bit(u32, coordinate.fraction), 0]
}

private func checkHaarGpu(image: *const Image, windowSize: u32)->u32 fail
{
    try image.checkStraightColorCompute()
    if windowSize < 32 or not Math.isPowerOf2(windowSize)
    {
        fail ImageProcessingError{"The Haar window must be a power of two and at least 32"}
    }

    let size = haarThumbnailSize(image.width, image.height, windowSize)
    if cast(u64, size) * size * #sizeof(f32) > ImageMapStorageBytes
    {
        fail ImageProcessingError{"The Haar coefficient buffer exceeds the supported storage range"}
    }
    return size
}

// Extracts a grayscale thumbnail and its Haar coefficients on the selected processor.
// Gpu supports straight RGBA8 and BGRA8 and requires a device with strict float32 controls.
// The thumbnail and all detail bands stay on the device until the coefficients are requested.
// Cpu and Auto use the native implementation and require no graphics driver.
public func extractHaarFeatures(image: Image, placement: Swag.ComputePlacement, windowSize: u32 = 128,
                                device: maybe *Gpu.VulkanDevice = null)->struct { features: HaarFeatures, placement: Swag.ComputePlacement } fail
    where waits
{
    if placement != .Gpu
    {
        return {extractHaarFeatures(image, windowSize), .Cpu}
    }

    discard try checkHaarGpu(ref image, windowSize)
    if let borrowed = device
    {
        if not borrowed.hasHardwareCompute()
        {
            fail ImageProcessingError{"Haar features need a hardware compute device"}
        }
        return {try extractHaarFeaturesGpu(ref image, windowSize, borrowed), .Gpu}
    }

    let owned = try Gpu.VulkanDevice.open({requireHardwareCompute: true})
    defer Gpu.VulkanDevice.close(owned)
    return {try extractHaarFeaturesGpu(ref image, windowSize, owned), .Gpu}
}

internal func extractHaarFeaturesGpu(image: *const Image, windowSize: u32, device: Gpu.IDevice)->HaarFeatures fail
    where waits
{
    let size = try checkHaarGpu(image, windowSize)
    let caps = device.features()
    if not (caps.float32Rte and caps.float32DenormPreserve and caps.float32SignedZeroInfNanPreserve)
    {
        fail ImageProcessingError{"GPU Haar extraction requires strict float32 controls"}
    }

    let count = cast(u64, size) * size
    let coefficientBytes = count * #sizeof(f32)
    let scaleX = cast(f32, image.width) / cast(f32, size)
    let scaleY = cast(f32, image.height) / cast(f32, size)

    var coordinates: Array!{U32x4}
    coordinates.resize(cast(u64, size) * 2)
    for i in size
    {
        coordinates[i] = haarCoordinateWords(cast(s32, i), image.width, scaleX)
        coordinates[size + i] = haarCoordinateWords(cast(s32, i), image.height, scaleY)
    }

    let source = try createImageComputeBuffer(device, image.byteCount, image.pixels.toSlice())
    defer releaseImageComputeBuffer(device, source)
    let axes = try createImageComputeBuffer(device, coordinates.count * #sizeof(U32x4), Slice.asBytes(coordinates.toSlice()))
    defer releaseImageComputeBuffer(device, axes)
    let bands = try createImageComputeBuffer(device, coefficientBytes)
    defer releaseImageComputeBuffer(device, bands)
    let scratch = try createImageComputeBuffer(device, coefficientBytes)
    defer releaseImageComputeBuffer(device, scratch)

    var recording: Gpu.ResidentCompute
    try recording.open(device)
    defer catch recording.close()

    let thumbnail = HaarThumbnailPush{source: try Gpu.Canvas.ConstElements!{u32}.fromDescriptor(source.descriptor),
                                      coordinates: try Gpu.Canvas.ConstElements!{U32x4}.fromDescriptor(axes.descriptor),
                                      target: try Gpu.Canvas.Elements!{f32}.fromDescriptor(bands.descriptor),
                                      imageWidth: cast(u32, image.width), imageHeight: cast(u32, image.height),
                                      size: size, blueFirst: image.pixelFormat == .BGRA8 ? 1_u32 : 0_u32}
    try recording.dispatch(haarThumbnailShader, thumbnail,
                           [Gpu.ComputeAccess.read(source.handle), Gpu.ComputeAccess.read(axes.handle), Gpu.ComputeAccess.write(bands.handle)],
                           size, size)

    let bandInput = try Gpu.Canvas.ConstElements!{f32}.fromDescriptor(bands.descriptor)
    let scratchInput = try Gpu.Canvas.ConstElements!{f32}.fromDescriptor(scratch.descriptor)
    let scratchOutput = try Gpu.Canvas.Elements!{f32}.fromDescriptor(scratch.descriptor)
    let across = [Gpu.ComputeAccess.read(bands.handle), Gpu.ComputeAccess.write(scratch.handle)]
    let down = [Gpu.ComputeAccess.read(scratch.handle), Gpu.ComputeAccess.write(bands.handle)]
    var active = size
    var features: HaarFeatures = {size: cast(s32, size)}
    while active > 1
    {
        try recording.dispatch(haarLevelShader, HaarLevelPush{bandInput, scratchOutput, size, active, 0}, across, active, active)
        try recording.dispatch(haarLevelShader, HaarLevelPush{scratchInput, thumbnail.target, size, active, 1}, down, active, active)
        active /= 2
        features.levels += 1
    }

    features.coefficients.resize(count)
    try recording.observeBuffer(bands.handle, 0, Slice.asMutableBytes(features.coefficients.toSlice()))
    return #move features
}
