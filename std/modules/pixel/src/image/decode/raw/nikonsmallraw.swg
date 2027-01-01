//! Role: Develops a camera-white-balanced Nikon D4S small NEF without a stored preview.
//! Format: 12-bit packed YCbCr 4:2:2 with a Nikon transfer curve.

#global #[Swag.StrictSafety]
#global namespace Raw

using Swag, Core, Core.Errors

private func buildNikonSmallRawRamp()->[3073] u8
{
    // Nikon's small NEF transfer is characterized in LibRaw 0.21.4 src/utils/open.cpp.
    const Curve = [-0.0579342238397656_f64, 3.28163551282665, -8.43136004842678, 10.3533181861023]
    var result: #returntype
    for index in result.count
    {
        let x       = cast(f64, index) / 3072.0
        let optical = Math.max(0.0, 1.0 - Math.exp(-x * (Curve[0] + x * (Curve[1] + x * (Curve[2] + x * Curve[3])))))
        let linear  = cast(f32, cast(u32, optical * 16383.0)) / 16383.0
        result[index] = Color.fromLinear({linear, 0, 0, 1}).r
    }

    return result
}

private const NikonSmallRawRamp = #run buildNikonSmallRawRamp()

private struct NikonSmallRawChroma
{
    singleProduct: f32
    doubleProduct: f64
}

// What each sample gives, made for the first image: the program does not hold these 144 KB.
private struct NikonSmallRawTables
{
    luma: [4096] f32
    cb:   [4096] NikonSmallRawChroma
    cr:   [4096] NikonSmallRawChroma
}

private var g_NikonSmallRawTables: Swag.Once!{NikonSmallRawTables}

private func nikonSmallRawTables()->*const NikonSmallRawTables
{
    return g_NikonSmallRawTables.get(func()->NikonSmallRawTables => buildNikonSmallRawTables())
}

private func buildNikonSmallRawTables()->NikonSmallRawTables
{
    var result: #returntype
    for index in result.luma.count
    {
        let component = (cast(f32, index) - 1280.0) / 1536.0 - 0.5
        result.luma[index] = Math.min(cast(f32, index) / 2549.0, 1.0)
        result.cb[index]   = {0.34414_f32 * component, 1.77200_f64 * cast(f64, component)}
        result.cr[index]   = {1.40200_f32 * component, 0.71414_f64 * cast(f64, component)}
    }

    return result
}

private struct NikonSmallRawPair
{
    firstLuma, secondLuma, cb, cr: u32
}

#[Swag.Inline]
private func readNikonSmallRawPair(source: [..] const u8)->NikonSmallRawPair
{
    let luma   = cast(u32, Tiff.rd16(source, 0, true)) | (cast(u32, source[2]) << 16)
    let chroma = cast(u32, Tiff.rd16(source, 3, true)) | (cast(u32, source[5]) << 16)
    return {luma & 4095, luma >> 12, chroma & 4095, chroma >> 12}
}

#[Swag.Inline]
private func nikonSmallRawIndex(value: f32)->u32 => cast(u32, Math.saturate(value) * 3072.0)

#[Swag.Inline]
private func writeNikonSmallRawPixel(tables: *const NikonSmallRawTables, target: [..] u8, luminance, chromaBlue, chromaRed: u32)
{
    let y = tables.luma[luminance]
    if y > 0.803
    {
        let mono = NikonSmallRawRamp[nikonSmallRawIndex(y)]
        target[0] = mono
        target[1] = mono
        target[2] = mono
        return
    }

    // Preserve the coefficient precision used to characterize the separate color channels.
    let cb    = ref tables.cb[chromaBlue]
    let cr    = ref tables.cr[chromaRed]
    let red   = y + cr.singleProduct
    let green = cast(f32, cast(f64, y - cb.singleProduct) - cr.doubleProduct)
    let blue  = cast(f32, cast(f64, y) + cb.doubleProduct)
    target[0] = NikonSmallRawRamp[nikonSmallRawIndex(red)]
    target[1] = NikonSmallRawRamp[nikonSmallRawIndex(green)]
    target[2] = NikonSmallRawRamp[nikonSmallRawIndex(blue)]
}

// Fills whole rows of an image, stored from the bottom one. The first of them is the row `last - 1` from the top.
private func renderNikonSmallRawRows(output: [..] u8, cols, width, height, step: u32, encoded: [..] const u8, last: u32) fail
{
    let stride = cast(u64, cols) * 3
    let count  = cast(u32, output.count / stride)
    let tables = nikonSmallRawTables()
    for row in last - count until last
    {
        if Swag.isCancelled()
        {
            fail NikonDecodeCancelledError{"Nikon small RAW preview was cancelled"}
        }

        let offsetY = row * step
        let sourceY = offsetY + Math.min(step, height - offsetY) / 2
        let source  = encoded[cast(u64, sourceY) * width * 3 to]
        var target  = output[cast(u64, last - row - 1) * stride to]
        if step == 1
        {
            let pairs = cols / 2
            var pair  = readNikonSmallRawPair(source)
            for index in pairs
            {
                let next = index + 1 < pairs ? readNikonSmallRawPair(source[(index + 1) * 6 to]) : pair
                writeNikonSmallRawPixel(tables, target, pair.firstLuma, pair.cb, pair.cr)
                writeNikonSmallRawPixel(tables, target[3 to], pair.secondLuma, (pair.cb + next.cb) / 2, (pair.cr + next.cr) / 2)
                pair   = next
                target = target[6 to]
            }
        }
        else
        {
            for col in cols
            {
                let offset = col * step
                let x      = offset + Math.min(step, width - offset) / 2
                let pair   = readNikonSmallRawPair(source[(x / 2) * 6 to])
                if x & 1
                {
                    let next = x + 1 < width ? readNikonSmallRawPair(source[(x / 2 + 1) * 6 to]) : pair
                    writeNikonSmallRawPixel(tables, target, pair.secondLuma, (pair.cb + next.cb) / 2, (pair.cr + next.cr) / 2)
                }
                else
                {
                    writeNikonSmallRawPixel(tables, target, pair.firstLuma, pair.cb, pair.cr)
                }

                target = target[3 to]
            }
        }
    }
}

private func renderNikonSmallRaw(result: *Image, width, height, step: u32, encoded: [..] const u8) fail
{
    result.allocPixels()
    let rows  = cast(u32, result.height)
    let cols  = cast(u32, result.width)
    let lanes = Math.min(Swag.workerCount(), cast(u32, cast(u64, cols) * rows / 250_000), rows)
    if lanes <= 1 or cast(u64, cols) * rows < 1_000_000
    {
        try renderNikonSmallRawRows(result.pixels.toSlice(), cols, width, height, step, encoded, rows)
        return
    }

    var parts = Swag.lanesOf(result.pixels.toSlice(), cast(u64, result.rowStride), lanes)
    let mine  = parts.take()
    var group: Swag.TaskGroup
    for lane in 1 until parts.count()
    {
        let part = parts.take()
        let last = rows - cast(u32, parts.firstRow(lane))
        group.spawn(func|part, cols, width, height, step, encoded, last|() fail
        {
            try renderNikonSmallRawRows(part, cols, width, height, step, encoded, last)
        })
    }

    try renderNikonSmallRawRows(mine, cols, width, height, step, encoded, rows)
    try group.join()
}

internal func developNikonSmallRaw(reader: *Reader, root: *const Directory, options: DecodeOptions, rasterSide: u32, progress: SensorPreviewProgress)->Preview fail
{
    var note = try readNikonMakerNote(reader, root)
    if not note.bytes.count
    {
        fail UnsupportedFormatError{"Nikon small RAW needs camera metadata"}
    }

    let noteFields = try DngSensorIfd.open(ref note, note.read32(4))
    if try nikonCompressionKind(ref noteFields) != 8 or try noteFields.integer(0x001E) != 1
    {
        fail UnsupportedFormatError{"Nikon small RAW needs the D4S sRGB storage mode"}
    }

    let directory = try findNikonCfa(reader, root)
    let sensor    = try DngSensorIfd.open(reader, directory)
    if try sensor.integer(258) != 12 or
       try sensor.integer(259) != 34713 or
       try sensor.integer(277, 1) != 1 or
       try sensor.integer(284, 1) != 1 or
       try sensor.integer(317, 1) != 1 or
       try sensor.integer(339, 1) != 1
    {
        fail UnsupportedFormatError{"Nikon small RAW requires packed 12-bit YCbCr"}
    }

    let width  = try sensor.integer(256)
    let height = try sensor.integer(257)
    let offset = try sensor.integer(273)
    let size   = try sensor.integer(279)
    let area   = cast(u64, width) * height
    if width < 2 or
       width & 1 or
       width > 65_535 or
       not height or
       height > 65_535 or
       size != area * 3 or
       offset < reader.headerBytes or
       try sensor.integer(278, height) < height
    {
        fail InvalidFormatError{"Nikon small RAW has an invalid full-height strip"}
    }

    let encoded     = try reader.checkedRange(offset, size)
    let found       = try reader.orientationOf(deref root)
    let orientation = found ? found : 1
    let longer      = Math.max(width, height)
    let step        = rasterSide ? Math.max(longer / rasterSide, 1_u32) : 1_u32
    let cols        = cast(s32, (width + step - 1) / step)
    let rows        = cast(s32, (height + step - 1) / step)
    try options.checkImage(cols, rows, .RGB8)
    var result = Preview{orientation: orientation, encodedBytes: size, format: .Developed}
    result.image.init(cols, rows, .RGB8)
    if not options.decodePixels
    {
        return #move result
    }

    if let publish = progress.onReady where progress.side and step == 1 and area >= progress.minFullPixels and not Swag.isCancelled()
    {
        let reducedStep = longer / progress.side
        if reducedStep > 1
        {
            var early: Image
            early.init(cast(s32, (width + reducedStep - 1) / reducedStep), cast(s32, (height + reducedStep - 1) / reducedStep), .RGB8)
            try renderNikonSmallRaw(ref early, width, height, reducedStep, encoded)
            publish(ref early, orientation)
        }
    }

    try renderNikonSmallRaw(ref result.image, width, height, step, encoded)
    return #move result
}
