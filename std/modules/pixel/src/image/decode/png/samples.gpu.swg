#global #[Swag.StrictSafety]
#global namespace Png

using Core, Core.Errors

internal struct SampleConversion
{
    sourceChannels, sampleBits: u32
    hasKey: bool
    key:    [3] u32
}

private struct SampleConversionPush
{
    source: Gpu.Canvas.ConstElements!{u32}
    target: Gpu.Canvas.Elements!{u32}
    samples, gridWidth: u32
    sourceChannels, targetChannels, sampleBits: u32
    key: [3] u32
}

private func readPngSample(push: SampleConversionPush, index: u32)->u32
{
    let samplesPerWord = 32 / push.sampleBits
    let word = push.source[index / samplesPerWord]
    let value = word >> ((index % samplesPerWord) * push.sampleBits)
    if push.sampleBits == 16
    {
        return ((value & 255) << 8) | ((value >> 8) & 255)
    }

    return value & 255
}

private func keyedPngSample(push: SampleConversionPush, index: u32)->u32
{
    let at = (index / push.targetChannels) * push.sourceChannels
    let channel = index % push.targetChannels
    if channel < push.sourceChannels
    {
        return readPngSample(push, at + channel)
    }

    for color in push.sourceChannels
    {
        if readPngSample(push, at + color) != push.key[color]
        {
            return (1_u32 << push.sampleBits) - 1
        }
    }

    return 0
}

#[Swag.Shader.Compute(8, 8)]
private func convertPngSamples(push: SampleConversionPush)
{
    let cell = Swag.Shader.globalInvocationId()
    if cell.x >= push.gridWidth
    {
        return
    }

    let word = cell.y * push.gridWidth + cell.x
    let lanes = 32 / push.sampleBits
    let start = word * lanes
    if start >= push.samples
    {
        return
    }

    if push.sourceChannels == push.targetChannels
    {
        // Both halfwords are big-endian in the filtered scanlines.
        let input = push.source[word]
        push.target[word] = ((input & 0x00FF00FF) << 8) | ((input & 0xFF00FF00) >> 8)
        return
    }

    var result: u32
    for lane in lanes
    {
        let index = start + lane
        if index < push.samples
        {
            result |= keyedPngSample(push, index) << (lane * push.sampleBits)
        }
    }
    push.target[word] = result
}

private func checkSampleConversion(result: *const Image, sourceSize: u64, conversion: SampleConversion) fail
{
    if sourceSize > ImageMapStorageBytes or result.byteCount > ImageMapStorageBytes
    {
        fail ImageProcessingError{"PNG sample conversion exceeds the GPU storage limit"}
    }

    let keyedChannels = conversion.sourceChannels == 1 or conversion.sourceChannels == 3
    let supported = conversion.hasKey ? keyedChannels : conversion.sampleBits == 16
    let channels = conversion.sourceChannels + cast(u32, conversion.hasKey)
    let pixelCount = cast(u64, result.width) * cast(u64, result.height)
    if not pixelCount or not supported or
       channels != result.pixelFormat.channels() or
       conversion.sampleBits != result.pixelFormat.bitDepth() or
       sourceSize != pixelCount * conversion.sourceChannels * (conversion.sampleBits / 8)
    {
        fail InvalidFormatError{"invalid PNG sample conversion layout"}
    }
}

internal func convertSamplesOnDevice(result: *Image, source: [..] const u8, conversion: SampleConversion, device: Gpu.IDevice) fail
    where lends result
    where waits
{
    try checkSampleConversion(result, source.count, conversion)
    try result.checkPixelMapCompute()

    let aligned = source.count & ~3_u64
    let input = try createImageComputeBuffer(device, (source.count + 3) & ~3_u64, source[until aligned])
    defer releaseImageComputeBuffer(device, input)
    if aligned < source.count
    {
        var tail: [4] u8
        Slice.copy(tail[until source.count - aligned], source[aligned to])
        try device.writeBuffer(input.handle, aligned, tail)
    }

    let words = cast(u32, (result.byteCount + 3) / 4)
    let gridWidth = Math.min(words, 4096_u32)
    let rows = (words + gridWidth - 1) / gridWidth
    let push = SampleConversionPush{source: try Gpu.Canvas.ConstElements!{u32}.fromDescriptor(input.descriptor),
                                    samples: cast(u32, result.byteCount) / (conversion.sampleBits / 8), gridWidth: gridWidth,
                                    sourceChannels: conversion.sourceChannels, targetChannels: cast(u32, result.pixelFormat.channels()),
                                    sampleBits: conversion.sampleBits, key: conversion.key}
    let bind = func|push|(target: Gpu.Canvas.Elements!{u32})->SampleConversionPush
    {
        var record = push
        record.target = target
        return record
    }

    try result.writePackedCompute(Swag.Shader.of!{SampleConversionPush}(convertPngSamples), bind, gridWidth, rows, device)
}

impl Decoder
{
    mtd renderSamplesOnHardware(result: *Image, sourceSize: u64, hasKey: bool) fail
        where lends result
        where ends result.pixels
        where waits
    {
        let is16Bit = .header.bitDepth == 16
        var conversion = SampleConversion{sourceChannels: cast(u32, .inChannels), sampleBits: is16Bit ? 16 : 8, hasKey: hasKey}
        if hasKey
        {
            let key = .safeTRNSData()
            if is16Bit
            {
                for channel in conversion.sourceChannels
                {
                    conversion.key[channel] = Math.readBigEndian!{u16}(key, channel * 2)
                }
            }
            else if conversion.sourceChannels == 1
            {
                conversion.key[0] = .grayTransparency8Key()
            }
            else
            {
                conversion.key = [cast(u32, key[1]), cast(u32, key[3]), cast(u32, key[5])]
            }
        }

        try checkSampleConversion(result, sourceSize, conversion)
        var source: Array!{u8}
        source.resize(sourceSize)
        if not .defilterImage(source.toSlice())
        {
            fail InvalidFormatError{"invalid PNG row filter"}
        }

        let device = try Gpu.VulkanDevice.open({requireHardwareCompute: true})
        defer Gpu.VulkanDevice.close(device)
        result.allocPixels()
        try convertSamplesOnDevice(result, source.toSlice(), conversion, device)
    }
}
