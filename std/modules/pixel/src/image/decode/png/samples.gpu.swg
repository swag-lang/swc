#global #[Swag.StrictSafety]
#global namespace Png

using Core, Core.Errors

internal struct SampleConversion
{
    sourceChannels, sampleBits, packedDepth: u32
    hasKey, adam7: bool
    key:    [3] u32
}

private struct SampleConversionPush
{
    source: Gpu.Canvas.ConstElements!{u32}
    target: Gpu.Canvas.Elements!{u32}
    samples, gridWidth: u32
    sourceChannels, targetChannels, sampleBits: u32
    key: [3] u32
    packedRows: PackedPngRows
}

private func readPngSample(push: SampleConversionPush, index: u32)->u32
{
    if push.packedRows.pixelBits
    {
        let bits = push.packedRows.pixelBits < 8 ? push.packedRows.pixelBits : push.sampleBits
        let value = readPngStoredSample(push.source, push.packedRows, index / push.sourceChannels, index % push.sourceChannels, bits)
        return bits < 8 ? value * (255 / ((1_u32 << bits) - 1)) : value
    }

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

    if not push.packedRows.pixelBits and push.sourceChannels == push.targetChannels and push.sampleBits == 16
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

private func samplePngLayout(width, height: u32, conversion: SampleConversion)->PackedPngLayout
{
    if conversion.packedDepth
    {
        return packedPngLayout(width, height, conversion.packedDepth, conversion.adam7)
    }

    if conversion.adam7
    {
        return packedPngLayout(width, height, conversion.sampleBits * conversion.sourceChannels, true)
    }

    return {}
}

private func checkSampleConversion(result: *const Image, sourceSize: u64, conversion: SampleConversion, layout: PackedPngLayout) fail
{
    if sourceSize > ImageMapStorageBytes or result.byteCount > ImageMapStorageBytes
    {
        fail ImageProcessingError{"PNG sample conversion exceeds the GPU storage limit"}
    }

    let packed = conversion.packedDepth != 0
    let keyedChannels = conversion.sourceChannels == 1 or conversion.sourceChannels == 3
    let supported = packed ? (conversion.sourceChannels == 1 and conversion.sampleBits == 8 and
                              supportedPngPackedDepth(conversion.packedDepth)) :
                    conversion.hasKey ? keyedChannels : conversion.sampleBits == 16
    let channels = conversion.sourceChannels + cast(u32, conversion.hasKey)
    let width = cast(u32, result.width)
    let height = cast(u32, result.height)
    let count = layout.rows.pixelBits ? layout.count :
                cast(u64, width) * height * conversion.sourceChannels * (conversion.sampleBits / 8)
    if not width or not result.height or not supported or
       channels != result.pixelFormat.channels() or
       conversion.sampleBits != result.pixelFormat.bitDepth() or
       sourceSize != count
    {
        fail InvalidFormatError{"invalid PNG sample conversion layout"}
    }
}

internal func convertSamplesOnDevice(result: *Image, source: [..] const u8, conversion: SampleConversion, device: Gpu.IDevice) fail
    where lends result
    where waits
{
    try result.checkPixelMapCompute()
    let packed = samplePngLayout(cast(u32, result.width), cast(u32, result.height), conversion)
    try checkSampleConversion(result, source.count, conversion, packed)

    let input = try uploadPngSamples(device, source)
    defer releaseImageComputeBuffer(device, input)

    let words = cast(u32, (result.byteCount + 3) / 4)
    let gridWidth = Math.min(words, 4096_u32)
    let rows = (words + gridWidth - 1) / gridWidth
    var push = SampleConversionPush{source: try Gpu.Canvas.ConstElements!{u32}.fromDescriptor(input.descriptor),
                                    samples: cast(u32, result.byteCount) / (conversion.sampleBits / 8), gridWidth: gridWidth,
                                    sourceChannels: conversion.sourceChannels, targetChannels: cast(u32, result.pixelFormat.channels()),
                                    sampleBits: conversion.sampleBits, key: conversion.key,
                                    packedRows: packed.rows}
    let bind = func|ref push|(target: Gpu.Canvas.Elements!{u32})->SampleConversionPush
    {
        var record = push
        record.target = target
        return record
    }

    try result.writePackedCompute(Swag.Shader.of!{SampleConversionPush}(convertPngSamples), bind, gridWidth, rows, device)
}

impl Decoder
{
    mtd renderSamplesOnHardware(result: *Image, sampleBytes: u64, hasKey: bool, packedDepth: u32) fail
        where lends result
        where ends result.pixels
        where waits
    {
        let is16Bit = .header.bitDepth == 16
        let adam7 = .header.interlaceMethod == .Adam7
        var conversion = SampleConversion{sourceChannels: cast(u32, .inChannels), sampleBits: is16Bit ? 16 : 8,
                                          packedDepth: packedDepth, hasKey: hasKey, adam7: adam7}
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

        let packed = samplePngLayout(.header.width, .header.height, conversion)
        let sourceSize = packed.rows.pixelBits ? packed.count : sampleBytes
        try checkSampleConversion(result, sourceSize, conversion, packed)
        var source: Array!{u8}
        source.resize(sourceSize)
        if packed.rows.pixelBits
        {
            try defilterPackedPng(.dcmpBuf.toSlice(), source.toSlice(), packed.rows, .header.height)
        }
        else if not .defilterImage(source.toSlice())
        {
            fail InvalidFormatError{"invalid PNG row filter"}
        }

        let device = try Gpu.VulkanDevice.open({requireHardwareCompute: true})
        defer Gpu.VulkanDevice.close(device)
        result.allocPixels()
        try convertSamplesOnDevice(result, source.toSlice(), conversion, device)
    }
}
