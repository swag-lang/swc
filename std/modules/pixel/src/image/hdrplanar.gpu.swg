#global #[Swag.StrictSafety]

using Core, Core.Errors, Core.Math.Simd

// Keep the device view of the prepared tables in one storage buffer.
private const DisplaySlopeAt = CurveSteps + 1
private const DisplayBytesAt = DisplaySlopeAt + CurveSteps + 1
private const DisplayGainAt = DisplayBytesAt + LightSteps + 1
private const DisplayThresholdsAt = DisplayGainAt + GainSteps + 1
private const DisplayMaxMagnitude = 0x477FE000_u32     // 65504

// Each path has at most six binary32 roundings along a term of the interpolated matrix
// product, even with separate multiply/adds. The difference between paths is bounded by
// 64 unit roundoffs times the sum of absolute contributions. This allowance includes rounding
// the bound itself. The absolute term covers underflows even when a gain and a matrix coefficient
// both amplify them by nearly 65536.
private const DisplayRounding = 0.000003814697265625_f32    // 2^-18
private const DisplayUnderflow = 1.262177448353619e-29_f32  // 2^-96

private struct HdrDisplayPush
{
    coded: Gpu.Canvas.ConstElements!{U32x4}
    table: Gpu.Canvas.ConstElements!{u32}
    target: Gpu.Canvas.Elements!{u32}
    pixels, gridWidth, outputWords: u32
    alphaMaximum: u32
    red, green, blue, luminance: F32x4
}

private func displayTableFloat(table: Gpu.Canvas.ConstElements!{u32}, index: u32)->f32
{
    return cast #bit(f32, table[index])
}

private func displayLight(table: Gpu.Canvas.ConstElements!{u32}, coded: u32)->f32
{
    let position = cast #bit(f32, coded) * cast(f32, CurveSteps)
    let step = cast(u32, position)
    let base = displayTableFloat(table, step)
    let slope = displayTableFloat(table, DisplaySlopeAt + step)
    return base + slope * (position - cast(f32, step))
}

private func displayByte(table: Gpu.Canvas.ConstElements!{u32}, light: f32)->u32
{
    let index = cast(u32, Math.saturate(light) * cast(f32, LightSteps) + 0.5_f32)
    return table[DisplayBytesAt + index]
}

// The exact CPU thresholds decide the gain. The GPU square root only proposes an index.
private func displayGainIndex(table: Gpu.Canvas.ConstElements!{u32}, luminance: f32)->u32
{
    let bits = cast #bit(u32, luminance) & 0x7FFFFFFF
    if bits < table[DisplayThresholdsAt + 1]
    {
        return 0
    }
    if bits >= table[DisplayThresholdsAt + GainSteps]
    {
        return GainSteps
    }

    let root = Math.sqrt(luminance) * cast(f32, GainSteps) + 0.5_f32
    let guess = cast(u32, Math.min(root, cast(f32, GainSteps - 1)))
    if bits >= table[DisplayThresholdsAt + guess] and bits < table[DisplayThresholdsAt + guess + 1]
    {
        return guess
    }

    var first = 0_u32
    var last = GainSteps
    while first + 1 < last
    {
        let middle = (first + last) / 2
        if bits < table[DisplayThresholdsAt + middle]
        {
            last = middle
        }
        else
        {
            first = middle
        }
    }
    return first
}

private func displayGainRange(table: Gpu.Canvas.ConstElements!{u32}, luminance: f32, index: u32)->F32x2
{
    // Interpolation, products and sums are nonnegative here. The same rounding allowance
    // encloses the native luminance, including any multiply-add contraction.
    let radius = luminance * DisplayRounding + DisplayUnderflow
    let low = cast #bit(u32, Math.max(luminance - radius, 0))
    let high = cast #bit(u32, luminance + radius)
    var first = index
    var last = index
    // Normally the allowance covers at most one neighboring gain. Use the full endpoint
    // if the enclosed luminance extends beyond that neighbor.
    if index > 0 and low < table[DisplayThresholdsAt + index]
    {
        first = low >= table[DisplayThresholdsAt + index - 1] ? index - 1 : 0
    }
    if index < GainSteps and high >= table[DisplayThresholdsAt + index + 1]
    {
        last = index + 1 == GainSteps or high < table[DisplayThresholdsAt + index + 2] ? index + 1 : GainSteps
    }
    return [displayTableFloat(table, DisplayGainAt + first), displayTableFloat(table, DisplayGainAt + last)]
}

private func validDisplayByte(table: Gpu.Canvas.ConstElements!{u32}, byte: u32, low, high: f32)->bool
{
    return displayByte(table, low) + 1 >= byte and displayByte(table, high) <= byte + 1
}

private func displayPixel!{Hlg: bool}(push: HdrDisplayPush, at: u32)->u32
{
    let pixel = push.coded[at]
    let r = displayLight(push.table, pixel.x)
    let g = displayLight(push.table, pixel.y)
    let b = displayLight(push.table, pixel.z)
    var factor = 1_f32
    var gains: F32x2 = [1, 1]
    #static if Hlg
    {
        let luminance = r * push.luminance.x + g * push.luminance.y + b * push.luminance.z
        let index = displayGainIndex(push.table, luminance)
        factor = displayTableFloat(push.table, DisplayGainAt + index)
        gains = displayGainRange(push.table, luminance, index)
    }

    let rgb = (r * factor) * push.red + (g * factor) * push.green + (b * factor) * push.blue
    let red = displayByte(push.table, rgb.x)
    let green = displayByte(push.table, rgb.y)
    let blue = displayByte(push.table, rgb.z)

    // Bound the native result before clipping and byte lookup. Gain multiplies the same
    // primary sum even though the eager path applies it separately to each component.
    let light = r * push.red + g * push.green + b * push.blue
    let absolute = r * Math.abs(push.red) + g * Math.abs(push.green) + b * Math.abs(push.blue)
    let radius = absolute * (gains.y * DisplayRounding) + DisplayUnderflow
    let low = Math.min(light * gains.x, light * gains.y) - radius
    let high = Math.max(light * gains.x, light * gains.y) + radius
    if not (validDisplayByte(push.table, red, low.x, high.x) and validDisplayByte(push.table, green, low.y, high.y) and
            validDisplayByte(push.table, blue, low.z, high.z))
    {
        discard Swag.Shader.atomicOr(ref push.target[push.outputWords], 1)
    }
    return red | (green << 8) | (blue << 16)
}

#[Swag.Shader.Compute(8, 8), Swag.Shader.StrictFloat32]
private func convertHdrDisplayShader!{Hlg: bool}(push: HdrDisplayPush)
{
    let cell = Swag.Shader.globalInvocationId()
    if cell.x >= push.gridWidth
    {
        return
    }

    let at = cell.y * push.gridWidth + cell.x
    let withAlpha = push.alphaMaximum != 0
    let group = withAlpha ? 1_u32 : 4_u32
    let first = at * group
    if first >= push.pixels
    {
        return
    }

    var colors: [4] u32
    for lane in group where first + lane < push.pixels
    {
        colors[lane] = displayPixel!{Hlg}(push, first + lane)
    }
    if withAlpha
    {
        let code = Math.min(push.coded[first].w, push.alphaMaximum)
        let alpha = (255 * code + push.alphaMaximum / 2) / push.alphaMaximum
        push.target[at] = colors[0] | (alpha << 24)
        return
    }

    // One writer owns three whole words for each group of four packed RGB pixels.
    let word = at * 3
    push.target[word] = colors[0] | (colors[1] << 24)
    if first + 1 < push.pixels
    {
        push.target[word + 1] = (colors[1] >> 8) | (colors[2] << 16)
    }
    if first + 2 < push.pixels
    {
        push.target[word + 2] = (colors[2] >> 16) | (colors[3] << 8)
    }
}

#[Swag.StrictFloat]
private func nativeDisplayGainIndex(bits: u32)->u32
{
    let root = Math.sqrt(cast #bit(f32, bits)) * cast(f32, GainSteps) + 0.5_f32
    return cast(u32, Math.min(root, cast(f32, GainSteps)))
}

// Each entry is the first binary32 luminance that reaches this gain step on the CPU.
// The index is monotonic on [0, 1], and saturates at the last step above 1.
internal func makeDisplayGainThresholds()->Array!{u32}
{
    var thresholds: Array!{u32}
    thresholds.resize(GainSteps + 1)
    for step in 1 until GainSteps + 1
    {
        var first = thresholds[step - 1]
        var last = 0x3F800000_u32
        while first < last
        {
            let middle = first + (last - first) / 2
            if nativeDisplayGainIndex(middle) < step
            {
                first = middle + 1
            }
            else
            {
                last = middle
            }
        }
        thresholds[step] = first
    }
    return #move thresholds
}

private func stageHdrDisplay(view: *const HdrPlanarView)->Array!{U32x4}
{
    let width = cast(u64, view.width)
    var coded: Array!{U32x4}
    coded.resize(width * cast(u64, view.height))
    let bands = Swag.partsOf(coded.toSlice(), width * RowsPerBand)
    parallel for |view, bands, width| band in bands.count()
    {
        var rows = CodedRows.create(view)
        let pixels = bands[band]
        let count = cast(s32, pixels.count / width)
        for row in count
        {
            let y = view.height - 1 - cast(s32, band * RowsPerBand) - row
            view.codedRow(y, ref rows)
            var opacity: [..] const u16 = []
            if let alpha = view.alpha
            {
                let origin = cast(u64, y) * view.alphaStride
                opacity = alpha[origin until origin + width]
            }
            let target = pixels[cast(u64, row) * width to]
            for x in width
            {
                target[x] = [cast #bit(u32, rows.red[x]), cast #bit(u32, rows.green[x]),
                             cast #bit(u32, rows.blue[x]), opacity.count ? cast(u32, opacity[x]) : 0]
            }
        }
    }
    return #move coded
}

private func validDisplayMagnitude(value: f32)->bool
{
    return (cast #bit(u32, value) & 0x7FFFFFFF) <= DisplayMaxMagnitude
}

private func validDisplayNonnegative(value: f32, maximum: u32)->bool
{
    let bits = cast #bit(u32, value)
    return bits <= maximum or bits == 0x80000000
}

private func checkDisplayGpuView(view: *const HdrPlanarView) fail
{
    if cast(u64, view.width) * cast(u64, view.height) > ImageMapStorageBytes / #sizeof(U32x4)
    {
        fail ImageProcessingError{"HDR display exceeds the packed compute storage limit"}
    }
    for i in 4
    {
        if not validDisplayNonnegative(view.primaries.x[i], 0x3F800000) or
           not validDisplayNonnegative(view.primaries.y[i], 0x3F800000)
        {
            fail InvalidFormatError{"GPU HDR display requires finite primary and white coordinates in [0, 1]"}
        }
    }
}

private func appendDisplayFloats(table: *Array!{u32}, values: [..] const f32, monotone = false) fail
    where ends table
{
    var previous = 0_f32
    for value in values
    {
        if not validDisplayNonnegative(value, DisplayMaxMagnitude) or (monotone and value < previous)
        {
            fail InvalidFormatError{"GPU HDR display requires finite, nonnegative tables and ordered gains"}
        }
        table.add(cast #bit(u32, value))
        previous = value
    }
}

private func displayTableBytes(tables: *const DisplayTables, thresholds: [..] const u32)->Array!{u32} fail
{
    for column in tables.matrix
    {
        if not (validDisplayMagnitude(column.x) and validDisplayMagnitude(column.y) and validDisplayMagnitude(column.z))
        {
            fail InvalidFormatError{"GPU HDR display requires a finite, bounded primary matrix"}
        }
    }
    let light = tables.luminance
    if not tables.gain.isEmpty() and
       not (validDisplayNonnegative(light.x, DisplayMaxMagnitude) and
            validDisplayNonnegative(light.y, DisplayMaxMagnitude) and
            validDisplayNonnegative(light.z, DisplayMaxMagnitude))
    {
        fail InvalidFormatError{"GPU HLG display requires finite, nonnegative primary luminance"}
    }

    var result: Array!{u32}
    try appendDisplayFloats(ref result, tables.curve.toSlice())
    try appendDisplayFloats(ref result, tables.slope.toSlice())
    for item in tables.bytes.toSlice()
    {
        result.add(cast(u32, item))
    }
    if not tables.gain.isEmpty()
    {
        try appendDisplayFloats(ref result, tables.gain.toSlice(), monotone: true)
        result.add(thresholds)
    }
    return #move result
}

public impl HdrDisplay
{
    // Converts a picture to packed sRGB with the selected processor and returns the placement used.
    //
    // Cpu and Auto use the native path. Gpu keeps coded row preparation and chroma upsampling on
    // CPU, then computes transfer interpolation, HLG gain, the color matrix and packing on the device.
    // The device needs strict binary32 controls. Coded storage uses 16 bytes per visible pixel and
    // must fit in one compute buffer. Primary coordinates must be finite in [0, 1] and the prepared
    // matrix and tables finite with magnitudes at most 65504. Tables and HLG luminance weights are
    // nonnegative, and the gain table is ordered. Alpha matches the CPU exactly. The GPU checks
    // that differences in float contraction and gain indexing can change each RGB byte by at most
    // one. Both paths clip the linear result to [0, 1] before the same sRGB lookup.
    // Compatible destination storage and metadata survive. A picture outside the verified byte
    // bound fails with [[Pixel.ImageProcessingError]] and leaves the destination unchanged.
    mtd convertToImage(view: *const HdrPlanarView, target: *Image, placement: Swag.ComputePlacement,
                       device: maybe *Gpu.VulkanDevice = null)->Swag.ComputePlacement fail
        where ends .tables.bytes
        where ends .tables.curve
        where ends .tables.gain
        where ends .tables.slope
        where ends .gainThresholds
        where ends target
        where lends target
        where target apart from view
        where waits
    {
        if not view.isValidLayout()
        {
            fail InvalidFormatError{"HDR planar view has an invalid layout"}
        }
        if placement != .Gpu
        {
            try .convertToImage(view, target)
            return .Cpu
        }

        try checkDisplayGpuView(view)
        if let borrowed = device
        {
            if not borrowed.hasHardwareCompute()
            {
                fail ImageProcessingError{"HDR display conversion needs a hardware compute device"}
            }
            try .convertDisplayImageGpu(view, target, borrowed)
        }
        else
        {
            let owned = try Gpu.VulkanDevice.open({requireHardwareCompute: true})
            defer Gpu.VulkanDevice.close(owned)
            try .convertDisplayImageGpu(view, target, owned)
        }
        return .Gpu
    }
}

internal impl HdrDisplay
{
    mtd convertDisplayImageGpu(view: *const HdrPlanarView, target: *Image, device: Gpu.IDevice) fail
        where ends .tables.bytes
        where ends .tables.curve
        where ends .tables.gain
        where ends .tables.slope
        where ends .gainThresholds
        where ends target
        where lends target
        where target apart from view
        where waits
    {
        var result = try .displayImageGpu(view, device)
        if target.isValid() and target.width == result.width and target.height == result.height and
           target.pixelFormat == result.pixelFormat and target.alphaMode == result.alphaMode
        {
            Slice.copy(target.pixels.toSlice(), result.pixels.toSlice())
        }
        else
        {
            deref target = #move result
        }
    }

    private mtd displayImageGpu(view: *const HdrPlanarView, device: Gpu.IDevice)->Image fail
        where ends .tables.bytes
        where ends .tables.curve
        where ends .tables.gain
        where ends .tables.slope
        where ends .gainThresholds
        where waits
    {
        if not view.isValidLayout()
        {
            fail InvalidFormatError{"HDR planar view has an invalid layout"}
        }
        try checkDisplayGpuView(view)
        let caps = device.features()
        if not (caps.float32Rte and caps.float32DenormPreserve and caps.float32SignedZeroInfNanPreserve)
        {
            fail ImageProcessingError{"GPU HDR display needs strict 32-bit floating-point controls"}
        }
        let count = cast(u64, view.width) * cast(u64, view.height)
        let hlg = view.transfer == .Hlg
        let tableWords = hlg ? DisplayThresholdsAt + GainSteps + 1 : DisplayGainAt
        if count * #sizeof(U32x4) > caps.maxStorageBufferBytes or tableWords * 4 > caps.maxStorageBufferBytes
        {
            fail ImageProcessingError{"HDR display exceeds the device's compute storage limit"}
        }

        try .tables.prepare(view.transfer, view.primaries)
        if hlg and .gainThresholds.isEmpty()
        {
            .gainThresholds = makeDisplayGainThresholds()
        }
        let contents = try displayTableBytes(ref .tables, .gainThresholds.toSlice())
        let table = try createImageComputeBuffer(device, contents.count * 4, Slice.asBytes(contents.toSlice()), .Storage)
        defer releaseImageComputeBuffer(device, table)
        let alpha = view.alpha != null
        let coded = stageHdrDisplay(view)
        var result = Image.describe(view.width, view.height, alpha ? .RGBA8 : .RGB8)
        let bytes = result.byteCount
        let padded = (bytes + 3) & ~3_u64
        // The extra device word begins at zero and reports a failed byte bound.
        result.pixels.resize(padded + 4)
        let chunks = cast(u32, alpha ? count : (count + 3) / 4)
        let gridWidth = Math.min(chunks, 4096_u32)
        let gridHeight = (chunks + gridWidth - 1) / gridWidth
        let red = .tables.matrix[0]
        let green = .tables.matrix[1]
        let blue = .tables.matrix[2]
        let light = .tables.luminance
        var args = HdrDisplayPush{table: try Gpu.Canvas.ConstElements!{u32}.fromDescriptor(table.descriptor),
                                  pixels: cast(u32, count), gridWidth: gridWidth, outputWords: cast(u32, padded / 4),
                                  alphaMaximum: alpha ? (1_u32 << view.alphaBitDepth) - 1 : 0,
                                  red: [red.x, red.y, red.z, 0], green: [green.x, green.y, green.z, 0],
                                  blue: [blue.x, blue.y, blue.z, 0], luminance: [light.x, light.y, light.z, 0]}
        let bind = func|ref args|(input: Gpu.Canvas.ConstElements!{U32x4}, output: Gpu.Canvas.Elements!{u32})->HdrDisplayPush
        {
            var push = args
            push.coded = input
            push.target = output
            return push
        }
        var context: Gpu.ComputeContext
        try context.open(device)
        defer context.close()
        let shader = hlg ? Swag.Shader.of!{HdrDisplayPush, .Compute}(convertHdrDisplayShader!{true}) :
                           Swag.Shader.of!{HdrDisplayPush, .Compute}(convertHdrDisplayShader!{false})
        try context.dispatchTransformBytes(shader, Slice.asBytes(coded.toSlice()), result.pixels.toSlice(), bind, gridWidth, gridHeight)
        if Slice.loadAt!{u32}(result.pixels.toSlice(), padded) != 0
        {
            fail ImageProcessingError{"GPU HDR display cannot guarantee native RGB bytes within one unit for this picture"}
        }
        result.pixels.resize(bytes)
        return #move result
    }
}
