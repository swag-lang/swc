#global namespace Png
#global #[Swag.StrictSafety]

using Core, Core.Errors

internal struct FilterRowLayout
{
    rowBytes, pixelBytes, swap16: u32
}

private struct FilterRowsPush
{
    source, filters: Gpu.Canvas.ConstElements!{u32}
    target: Gpu.Canvas.Elements!{u32}
    layout: FilterRowLayout
    rows, outputBytes, gridWidth: u32
}

private func pngFilterByte(source: Gpu.Canvas.ConstElements!{u32}, offset: u32)->u32
    => (source[offset / 4] >> ((offset & 3) * 8)) & 255

private func filterPngByte(push: FilterRowsPush, output: u32)->u32
{
    let outputStride = push.layout.rowBytes + 1
    let row = output / outputStride
    let column = output % outputStride
    let filter = pngFilterByte(push.filters, row)
    if not column
    {
        return filter
    }

    // The byte permutation commutes with the predictors because an entire
    // 16-bit pixel has even size. The input image stores its bottom row first.
    let x = push.layout.swap16 ? ((column - 1) ^ 1) : column - 1
    let at = (push.rows - 1 - row) * push.layout.rowBytes + x
    let value = pngFilterByte(push.source, at)
    if filter == cast(u32, Filter.None)
    {
        return value
    }

    var left, above, aboveLeft: u32
    if x >= push.layout.pixelBytes
    {
        left = pngFilterByte(push.source, at - push.layout.pixelBytes)
    }

    if row
    {
        above = pngFilterByte(push.source, at + push.layout.rowBytes)
        if x >= push.layout.pixelBytes
        {
            aboveLeft = pngFilterByte(push.source, at + push.layout.rowBytes - push.layout.pixelBytes)
        }
    }

    var predictor: u32
    switch filter
    {
    case cast(u32, Filter.Sub):     predictor = left
    case cast(u32, Filter.Up):      predictor = above
    case cast(u32, Filter.Average): predictor = (left + above) / 2
    case cast(u32, Filter.Paeth):   predictor = cast(u32, paethScalar(cast(s32, left), cast(s32, above), cast(s32, aboveLeft)))
    default:                       predictor = 0
    }

    return (value + 256 - predictor) & 255
}

#[Swag.Shader.Compute(64, 1)]
private func filterPngRows(push: FilterRowsPush)
{
    let thread = Swag.Shader.globalInvocationId()
    if thread.x >= push.gridWidth
    {
        return
    }

    let offset = (thread.y * push.gridWidth + thread.x) * 4
    if offset >= push.outputBytes
    {
        return
    }

    var word: u32
    for lane in 4_u32
    {
        if offset + lane < push.outputBytes
        {
            word |= filterPngByte(push, offset + lane) << (lane * 8)
        }
    }

    push.target[offset / 4] = word
}

private func checkFilterRowLayout(layout: FilterRowLayout, sourceBytes, rows: u64) fail
{
    if sourceBytes > ImageMapStorageBytes or rows > ImageMapStorageBytes or
       (cast(u64, layout.rowBytes) + 1) * rows > ImageMapStorageBytes
    {
        fail ImageProcessingError{"PNG scanline filters exceed the GPU storage limit"}
    }

    if not rows or not layout.pixelBytes or layout.pixelBytes > layout.rowBytes or
       layout.rowBytes % layout.pixelBytes or sourceBytes != cast(u64, layout.rowBytes) * rows or
       (layout.swap16 and (layout.pixelBytes & 1))
    {
        fail InvalidFormatError{"invalid PNG filter row layout"}
    }
}

internal func filterRowsOnDevice(source, filters: [..] const u8, layout: FilterRowLayout, device: Gpu.IDevice)->Array!{u8} fail
    where waits
{
    try checkFilterRowLayout(layout, source.count, filters.count)
    let input = try uploadPngSamples(device, source)
    defer releaseImageComputeBuffer(device, input)
    let choices = try uploadPngSamples(device, filters)
    defer releaseImageComputeBuffer(device, choices)

    let bytes = cast(u32, source.count + filters.count)
    let words = (bytes + 3) / 4
    let gridWidth = Math.min(words, 4096_u32)
    let gridHeight = (words + gridWidth - 1) / gridWidth
    let push = FilterRowsPush{source: try Gpu.Canvas.ConstElements!{u32}.fromDescriptor(input.descriptor),
                              filters: try Gpu.Canvas.ConstElements!{u32}.fromDescriptor(choices.descriptor),
                              layout: layout, rows: cast(u32, filters.count), outputBytes: bytes, gridWidth: gridWidth}
    let bind = func|push|(target: Gpu.Canvas.Elements!{u32})->FilterRowsPush
    {
        var record = push
        record.target = target
        return record
    }

    var output: Array!{u8}
    output.resize(cast(u64, words) * 4)
    var compute: Gpu.ComputeContext
    try compute.open(device)
    defer compute.close()
    try compute.dispatchWriteBytes(Swag.Shader.of!{FilterRowsPush}(filterPngRows), output.toSlice(), bind, gridWidth, gridHeight)
    output.resize(bytes)
    return output
}

impl Encoder
{
    mtd encodeGpuImage(result: *ConcatBuffer, image: Image, borrowed: maybe Gpu.IDevice) fail
        where ends result.firstBucket
        where ends .bufferToCompress
        where ends .indexed
        where ends .indexImage
        where waits
    {
        let paletted = try .prepareImage(image)
        if paletted or .ihdr.interlaceMethod or .swapRB
        {
            fail UnsupportedFormatError{"GPU PNG filtering requires noninterlaced, nonpaletted Gray, GrayAlpha, RGB or RGBA samples"}
        }

        try .prepareScanlines(image)
        let layout = FilterRowLayout{rowBytes: .subimage[0].scanlineWidth - 1,
                                     pixelBytes: .bytesPerPixel, swap16: cast(u32, .encodeFlags.toBigEndian)}
        let rows = cast(u64, image.height)
        let stride = cast(u64, layout.rowBytes)
        try checkFilterRowLayout(layout, image.pixels.count, rows)

        // Preserve the native adaptive scores and tie order, including for
        // native-endian 16-bit samples. Upload a single selector per row.
        var filters: Array!{u8}
        filters.resize(rows)
        if .encodeFlags.filterChoice != .Disabled
        {
            var zero: Array!{u8}
            zero.resize(stride)
            let source = image.pixels.toSlice()
            for row in rows
            {
                let start = (rows - 1 - row) * stride
                let current = source[start until start + stride]
                let previous = row ? source[start + stride until start + 2 * stride] : zero.toSlice()
                filters[row] = cast(u8, .getBestFilter(current, previous))
            }
        }

        let source = image.pixels.toSlice()
        if let device = borrowed
        {
            .bufferToCompress = #move try filterRowsOnDevice(source, filters.toSlice(), layout, device)
        }
        else
        {
            let device = try Gpu.VulkanDevice.open({requireHardwareCompute: true})
            defer Gpu.VulkanDevice.close(device)
            .bufferToCompress = #move try filterRowsOnDevice(source, filters.toSlice(), layout, device)
        }

        let deferHeader = try .prepareOutput(result, image)
        try .finishIDat(result, deferHeader)
        try writeChunk(result, TypeIEnd, [])
    }
}

internal func encodeWithFilterDevice(image: Image, options: EncodeOptions, device: maybe Gpu.IDevice)->ConcatBuffer fail
    where result from nothing
    where waits
{
    if not image.isValid()
    {
        fail InvalidFormatError{"invalid image"}
    }

    var encoder: Encoder
    encoder.userOptions = options
    var result: ConcatBuffer
    if image.alphaMode == .Premultiplied
    {
        let straight = image.convertedAlphaTo(.Straight)
        try encoder.encodeGpuImage(ref result, straight, device)
    }
    else
    {
        try encoder.encodeGpuImage(ref result, image, device)
    }

    return result
}

// Encodes an image as PNG using `options.filterPlacement`. Forced GPU applies
// the native-selected scanline predictors and emits 16-bit samples in network
// byte order. It requires a hardware compute device and noninterlaced, nonpaletted
// Gray, GrayAlpha, RGB or RGBA images with 8- or 16-bit samples. Auto and Cpu use
// the native encoder.
// File chunks, metadata, filter selection, and compression are prepared on the CPU.
public func encodeWithPlacement(image: Image, options: EncodeOptions = {})->ConcatBuffer fail
    where result from nothing
    where waits
{
    if options.filterPlacement == .Gpu
    {
        return try encodeWithFilterDevice(image, options, null)
    }

    return try encode(image, options)
}
