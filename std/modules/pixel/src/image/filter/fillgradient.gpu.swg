#global #[Swag.StrictSafety]

using Core

private struct GradientRowPush
{
    row:        Gpu.Canvas.ConstElements!{u32}
    pixels:     Gpu.Canvas.Elements!{u32}
    rowBytes:   u32
    bytes:      u32
    gridWidth:  u32
}

private struct GradientCornerPush
{
    rows:          Gpu.Canvas.ConstElements!{u32}
    factors:       Gpu.Canvas.ConstElements!{f32}
    pixels:        Gpu.Canvas.Elements!{u32}
    width, height: u32
}

private struct GradientPalettePush
{
    columns:       Gpu.Canvas.ConstElements!{u32}
    palette:       Gpu.Canvas.ConstElements!{u32}
    pixels:        Gpu.Canvas.Elements!{u32}
    width, height: u32
    pairCount:     u32
}

#[Swag.Shader.Compute(8, 8)]
private func repeatGradientRow(push: GradientRowPush)
{
    let cell = Swag.Shader.globalInvocationId()
    if cell.x >= push.gridWidth
    {
        return
    }

    let word = cell.y * push.gridWidth + cell.x
    let at = word * 4
    if at >= push.bytes
    {
        return
    }

    if push.rowBytes % 4 == 0
    {
        push.pixels[word] = push.row[word % (push.rowBytes / 4)]
        return
    }

    // One writer per whole storage word, including words straddling a row boundary.
    var packed: u32
    for lane in 4_u32
    {
        if at + lane >= push.bytes
        {
            break
        }
        let source = (at + lane) % push.rowBytes
        let byte   = (push.row[source / 4] >> (8 * (source % 4))) & 255
        packed |= byte << (8 * lane)
    }
    push.pixels[word] = packed
}

private func interpolateGradientWord(lower, upper: u32, factor: f32)->u32
{
    var word: u32
    for channel in 4_u32
    {
        let shift = channel * 8
        let first = cast(f32, (lower >> shift) & 255)
        let last  = cast(f32, (upper >> shift) & 255)
        // The native byte Color.lerp contracts this multiply and add.
        let sample = cast(u32, Math.fma(factor, last - first, first))
        word |= sample << shift
    }
    return word
}

#[Swag.Shader.Compute(8, 8), Swag.Shader.StrictFloat32]
private func interpolateGradientCorners(push: GradientCornerPush)
{
    let cell = Swag.Shader.globalInvocationId()
    if cell.x >= push.width or cell.y >= push.height
    {
        return
    }

    let lower = push.rows[cell.x]
    let upper = push.rows[push.width + cell.x]
    push.pixels[cell.y * push.width + cell.x] = interpolateGradientWord(lower, upper, push.factors[cell.y])
}

#[Swag.Shader.Compute(8, 8)]
private func indexGradientPalette(push: GradientPalettePush)
{
    let cell = Swag.Shader.globalInvocationId()
    if cell.x >= push.width or cell.y >= push.height
    {
        return
    }

    let index = push.columns[cell.x]
    push.pixels[cell.y * push.width + cell.x] = push.palette[cell.y * push.pairCount + index]
}

private func supportsStrictGradient(device: Gpu.IDevice)->bool
{
    let caps = device.features()
    return caps.float32Rte and caps.float32DenormPreserve and caps.float32SignedZeroInfNanPreserve
}

public impl Image
{
    // Fills the horizontal gradient and returns the compute placement used.
    //
    // Cpu and Auto use the eager implementation. Gpu accepts all packed formats,
    // repeats the same natively encoded row and borrows a supplied hardware compute
    // device for this call. Failure preserves the input pixels.
    mtd fillGradient(color0, color1: Color, placement: Swag.ComputePlacement, device: maybe *Gpu.VulkanDevice = null)->Swag.ComputePlacement fail
        where lends me
        where waits
    {
        if placement != .Gpu
        {
            .fillGradient(color0, color1)
            return .Cpu
        }

        try .checkPixelMapCompute()
        if let borrowed = device
        {
            if not borrowed.hasHardwareCompute()
            {
                fail ImageProcessingError{"Image gradients need a hardware compute device"}
            }
            try .fillGradientRowOnDevice(color0, color1, borrowed)
        }
        else
        {
            let owned = try Gpu.VulkanDevice.open({requireHardwareCompute: true})
            defer Gpu.VulkanDevice.close(owned)
            try .fillGradientRowOnDevice(color0, color1, owned)
        }
        return .Gpu
    }

    // Fills the four-corner gradient and returns the compute placement used.
    //
    // Cpu and Auto use the eager implementation. Gpu supports straight RGBA8 and BGRA8.
    // The device interpolates the native horizontal rows using strict float controls or
    // looks up the same colors in a bounded palette. The lookup is used only when its
    // transfer is at most 8 MiB and half the result size. Failure preserves the input pixels.
    mtd fillGradient(topLeft, topRight, bottomLeft, bottomRight: Color, placement: Swag.ComputePlacement,
                     device: maybe *Gpu.VulkanDevice = null)->Swag.ComputePlacement fail
        where lends me
        where waits
    {
        if placement != .Gpu
        {
            .fillGradient(topLeft, topRight, bottomLeft, bottomRight)
            return .Cpu
        }

        try .checkStraightColorCompute()
        let corners = FillGradient4Context{topLeft, topRight, bottomLeft, bottomRight}
        if let borrowed = device
        {
            if not borrowed.hasHardwareCompute()
            {
                fail ImageProcessingError{"Image gradients need a hardware compute device"}
            }
            try .fillGradientCornersOnDevice(ref corners, borrowed)
        }
        else
        {
            let owned = try Gpu.VulkanDevice.open({requireHardwareCompute: true})
            defer Gpu.VulkanDevice.close(owned)
            try .fillGradientCornersOnDevice(ref corners, owned)
        }
        return .Gpu
    }
}

impl Image
{
    internal mtd fillGradientRowGpu(color0, color1: Color, device: Gpu.IDevice) fail
        where lends me
        where waits
    {
        try .checkPixelMapCompute()
        try .fillGradientRowOnDevice(color0, color1, device)
    }

    internal mtd fillGradientCornersGpu(corners: *const FillGradient4Context, device: Gpu.IDevice) fail
        where lends me
        where waits
    {
        try .checkStraightColorCompute()
        try .fillGradientCornersOnDevice(corners, device)
    }

    private mtd fillGradientRowOnDevice(color0, color1: Color, device: Gpu.IDevice) fail
        where lends me
        where waits
    {
        var row = .createSimilar(.width, 1)
        row.clear()
        row.fillGradient(color0, color1)
        let rowBytes = row.byteCount
        row.pixels.resize((rowBytes + 3) & ~3_u64)
        let input = try createImageComputeBuffer(device, row.pixels.count, row.pixels.toSlice())
        defer releaseImageComputeBuffer(device, input)

        let words = cast(u32, (.byteCount + 3) / 4)
        let inputView = try Gpu.Canvas.ConstElements!{u32}.fromDescriptor(input.descriptor)
        let push = GradientRowPush{row: inputView, rowBytes: cast(u32, rowBytes), bytes: cast(u32, .byteCount),
                                   gridWidth: Math.min(words, 4096_u32)}
        let rows = (words + push.gridWidth - 1) / push.gridWidth
        let bind = func|push|(pixels: Gpu.Canvas.Elements!{u32})->GradientRowPush
        {
            var args = push
            args.pixels = pixels
            return args
        }

        try .writePackedCompute(Swag.Shader.of!{GradientRowPush}(repeatGradientRow), bind, push.gridWidth, rows, device)
    }

    private mtd fillGradientCornersOnDevice(corners: *const FillGradient4Context, device: Gpu.IDevice) fail
        where lends me
        where waits
    {
        if .height == 1 or (corners.topLeft.argb == corners.bottomLeft.argb and corners.topRight.argb == corners.bottomRight.argb)
        {
            try .fillGradientRowOnDevice(corners.bottomLeft, corners.bottomRight, device)
            return
        }

        var lower = .createSimilar(.width, 1)
        lower.fillGradient(corners.bottomLeft, corners.bottomRight)
        var upper = .createSimilar(.width, 1)
        upper.fillGradient(corners.topLeft, corners.topRight)
        if supportsStrictGradient(device)
        {
            try .fillStrictGradient(ref lower, ref upper, device)
        }
        else
        {
            try .fillPaletteGradient(ref lower, ref upper, device)
        }
    }

    private mtd fillStrictGradient(lower, upper: *const Image, device: Gpu.IDevice) fail
        where lends me
        where waits
    {
        let rowBytes = lower.byteCount
        let rows = try createImageComputeBuffer(device, rowBytes * 2, lower.pixels.toSlice())
        defer releaseImageComputeBuffer(device, rows)
        try device.writeBuffer(rows.handle, rowBytes, upper.pixels.toSlice())

        var factors: Array!{f32}
        factors.resize(.height)
        for y in .height
        {
            factors[y] = imageGradientFactor(y, .height)
        }
        let weights = Slice.asBytes(factors.toSlice())
        let input = try createImageComputeBuffer(device, weights.count, weights)
        defer releaseImageComputeBuffer(device, input)

        let push = GradientCornerPush{rows: try Gpu.Canvas.ConstElements!{u32}.fromDescriptor(rows.descriptor),
                                      factors: try Gpu.Canvas.ConstElements!{f32}.fromDescriptor(input.descriptor),
                                      width: cast(u32, .width), height: cast(u32, .height)}
        let bind = func|push|(pixels: Gpu.Canvas.Elements!{u32})->GradientCornerPush
        {
            var args = push
            args.pixels = pixels
            return args
        }

        try .writePackedCompute(Swag.Shader.of!{GradientCornerPush}(interpolateGradientCorners), bind, push.width, push.height, device)
    }

    private mtd fillPaletteGradient(lower, upper: *const Image, device: Gpu.IDevice) fail
        where lends me
        where waits
    {
        let budget = Math.min(.byteCount / 2, 8_u64 * 1024 * 1024)
        let columnBytes = cast(u64, .width) * 4
        if columnBytes >= budget
        {
            fail ImageProcessingError{"This four-corner gradient needs strict 32-bit floating-point controls"}
        }
        let pairBudget = (budget - columnBytes) / (cast(u64, .height) * 4)

        var columns: Array!{u32}
        var pairs: Array!{struct { bottom, top: u32 }}
        columns.resize(.width)
        let low  = lower.pixels.toSlice()
        let high = upper.pixels.toSlice()
        for x in .width
        {
            let pair = {bottom: Slice.loadAt!{u32}(low, 4 * x), top: Slice.loadAt!{u32}(high, 4 * x)}
            if pairs.isEmpty() or pair.bottom != pairs[pairs.count - 1].bottom or pair.top != pairs[pairs.count - 1].top
            {
                if pairs.count == pairBudget
                {
                    fail ImageProcessingError{"This four-corner gradient needs strict 32-bit floating-point controls"}
                }
                pairs.add(pair)
            }
            columns[x] = cast(u32, pairs.count - 1)
        }

        let pairCount = pairs.count
        var palette: Array!{u32}
        palette.resize(cast(u64, .height) * pairCount)
        for row in .height
        {
            let factor = imageGradientFactor(row, .height)
            let start = cast(u64, row) * pairCount
            for pair, index in pairs
            {
                palette[start + index] = interpolateGradientWord(pair.bottom, pair.top, factor)
            }
        }

        let indices = try createImageComputeBuffer(device, columnBytes, Slice.asBytes(columns.toSlice()))
        defer releaseImageComputeBuffer(device, indices)
        let table = try createImageComputeBuffer(device, palette.count * 4, Slice.asBytes(palette.toSlice()))
        defer releaseImageComputeBuffer(device, table)
        let push = GradientPalettePush{columns: try Gpu.Canvas.ConstElements!{u32}.fromDescriptor(indices.descriptor),
                                       palette: try Gpu.Canvas.ConstElements!{u32}.fromDescriptor(table.descriptor),
                                       width: cast(u32, .width), height: cast(u32, .height), pairCount: cast(u32, pairCount)}
        let bind = func|push|(pixels: Gpu.Canvas.Elements!{u32})->GradientPalettePush
        {
            var args = push
            args.pixels = pixels
            return args
        }

        try .writePackedCompute(Swag.Shader.of!{GradientPalettePush}(indexGradientPalette), bind, push.width, push.height, device)
    }

    internal mtd writePackedCompute!{P}(shader: *const Swag.Shader.Code, bind: func||(Gpu.Canvas.Elements!{u32})->P,
                                   width, height: u32, device: Gpu.IDevice) fail
        where lends me
        where waits
    {
        var compute: Gpu.ComputeContext
        try compute.open(device)
        defer compute.close()
        let bytes = .pixels.toSlice()
        if bytes.count % 4 == 0
        {
            try compute.dispatchWriteBytes(shader, bytes, bind, width, height)
            return
        }

        var padded: Array!{u32}
        padded.resize((bytes.count + 3) / 4)
        let result = Slice.asMutableBytes(padded.toSlice())
        try compute.dispatchWriteBytes(shader, result, bind, width, height)
        Slice.copy(bytes, result[until bytes.count])
    }
}
