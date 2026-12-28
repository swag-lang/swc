//! Format: Sony camera sensor mosaics in TIFF strips and tiles.
//! Role: Reads supported Bayer samples and preserves their stored sensor geometry.

#global #[Swag.StrictSafety]
#global namespace Raw

using Swag, Core, Core.Errors

// Owns Sony Bayer samples in their camera-linearized numeric range.
public struct SonySensor
{
    public
    {
        width, height: s32             // Stored sensor dimensions, including any border samples.
        bits:          u32             // Nominal number of bits from the raw IFD.
        orientation:   u32             // EXIF orientation. The samples retain their stored orientation.
        cfa:           [4] u8          // Top-left, top-right, bottom-left and bottom-right: 0 red, 1 green, 2 blue, 3 emerald.
        samples:       Array!{u16}     // Native-endian unsigned values, top row first.
    }
}

// Loads a supported Bayer mosaic from a Sony ARW, SR2 or SRF file.
// The result applies the recorded tone curve to ARW2 samples.
// A request with `decodePixels: false` returns the sensor dimensions and CFA without allocating samples.
// File and image limits in [[Pixel.DecodeOptions]] apply.
// Fails with a file access error, `InvalidFormatError` for malformed data, or
// `UnsupportedFormatError` for unsupported storage or limits.
public func loadSonySensor(fileName: string, options: DecodeOptions = {})->SonySensor fail
{
    const Format: ImageFormat = {"Sony sensor", ".arw;.sr2;.srf"}
    if not Format.matches(fileName)
    {
        fail UnsupportedFormatError{"no matching Sony sensor decoder"}
    }

    var file = try File.MappedFile.open(fileName)
    let size = try file.size()
    try checkInputSize(size, options)
    let region = try file.map(0, size)
    return try decodeSonySensor(region.bytes(), options)
}

internal struct SonyDecodeCancelledError
{
    using base: Swag.BaseError
}

internal struct SonySensorLayout
{
    data:                                        ByteRange
    tiles:                                       DngSensorBlocks
    width, height, bits, orientation, directory: u32
    cfa:                                         [4] u8
    curveBounds:                                 [4] u32
    srfSeed:                                     u32
    uncompressed, classic, bigEndianWords, srf:  bool
}

internal func isSonyArw(reader: *const Reader, root: *const Directory)->bool fail
{
    return not root.dngVersion and Utf8.startsWith(try readTiffRawText(reader, root.make), "SONY", .Latin1NoCase)
}

private func isSonyCfa(reader: *const Reader, directory: *const Directory)->bool fail
{
    if try reader.scalar(directory.photometric) != 32803 or try reader.scalar(directory.subfileType)
    {
        return false
    }

    let compression = try reader.scalar(directory.compression)
    return compression == 32767 or compression == 7 or compression == 1
}

private func findSonyCfa(reader: *Reader, root: *const Directory)->u32 fail
{
    if try isSonyCfa(reader, root)
    {
        return reader.read32(4)
    }

    let offsets = try reader.values(root.subDirectories)
    if offsets.count > 1024
    {
        fail UnsupportedFormatError{"Sony ARW SubIFDs exceed the reader limit"}
    }

    var selected: u32
    for index in offsets.count
    {
        let address = reader.valueAt(offsets, index)
        if not address or address == selected
        {
            continue
        }

        let directory = try reader.readDirectory(address)
        if try isSonyCfa(reader, ref directory)
        {
            if selected
            {
                fail UnsupportedFormatError{"Sony ARW has multiple full-resolution mosaics"}
            }

            selected = address
        }
    }

    if not selected
    {
        fail UnsupportedFormatError{"Sony ARW has no supported Bayer sensor directory"}
    }

    return selected
}

private func inspectSonySrfSensor(reader: *const Reader, root: *const Directory)->SonySensorLayout fail
{
    let fields = try DngSensorIfd.open(reader, reader.read32(4))
    let depths = try fields.field(258)
    if try fields.integer(256) != SonySrfWidth or
       try fields.integer(257) != SonySrfHeight or
       depths.kind != 3 or
       depths.count != 3 or
       try depths.readInteger(0) != 14 or
       try depths.readInteger(1) != 14 or
       try depths.readInteger(2) != 14
    {
        fail UnsupportedFormatError{"Sony SRF dimensions or word precision differ from the DSC-F828 profile"}
    }

    let orientation = try reader.orientationOf(deref root)
    return {data: {SonySrfOffset, SonySrfLength}, width: SonySrfWidth, height: SonySrfHeight,
            bits: 14, orientation: orientation ? orientation : 1, cfa: [3_u8, 0, 2, 1],
            srf: true, srfSeed: try readSonySrfKey(reader.bytes)}
}

internal func inspectSonySensor(reader: *Reader, root: *const Directory)->SonySensorLayout fail
{
    if not reader.littleEndian or not try isSonyArw(reader, root)
    {
        fail UnsupportedFormatError{"Sony sensor decoder needs a little-endian Sony RAW container"}
    }

    let model = try readTiffRawText(reader, root.model)
    if model == "DSC-F828"
    {
        return try inspectSonySrfSensor(reader, root)
    }

    let directory   = try findSonyCfa(reader, root)
    let fields      = try DngSensorIfd.open(reader, directory)
    let width       = try fields.integer(256)
    let height      = try fields.integer(257)
    let bits        = try fields.integer(258)
    let compression = try fields.integer(259)
    let classic     = compression == 32767 and bits == 12 and model == "DSLR-A330"
    if width < 2 or width > Swag.S32.Max / 2 or not height or height > Swag.S32.Max
    {
        fail InvalidFormatError{"Sony ARW sensor dimensions are out of range"}
    }

    if (bits != 14 and not classic) or
       try fields.integer(277, 1) != 1 or
       try fields.integer(284, 1) != 1 or
       try fields.integer(317, 1) != 1 or
       try fields.integer(339, 1) != 1
    {
        fail UnsupportedFormatError{"Sony ARW needs supported unsigned Bayer samples"}
    }

    var result = SonySensorLayout{width: width, height: height, bits: bits, directory: directory, cfa: try readTiffBayerPattern(ref fields)}
    result.orientation = try reader.orientationOf(deref root)
    if not result.orientation
    {
        let orientation = try fields.integer(274, 1)
        result.orientation = orientation >= 1 and orientation <= 8 ? orientation : 1
    }

    if compression == 7
    {
        let offsets = try fields.field(324)
        let lengths = try fields.field(325)
        result.tiles = try readDngSensorTiles(reader, ref fields, offsets, lengths, width, height, compression, bits)
        let tileWidth  = result.tiles.tileWidth
        let tileHeight = result.tiles.rows
        if (tileWidth | tileHeight) & 1 or width % tileWidth or height % tileHeight
        {
            fail UnsupportedFormatError{"Sony lossless ARW needs complete tiles of Bayer cells"}
        }

        return #move result
    }

    let offset = try fields.integer(273)
    let length = try fields.integer(279)
    if classic
    {
        // The DSLR-A330 includes eight additional sensor rows in its coded raster.
        if height & 1 or
           height > Swag.S32.Max - 8 or
           offset < reader.headerBytes or
           try fields.integer(278, height) != height or
           cast(u64, length) * 8 < cast(u64, width) * (height + 8) * 3
        {
            fail InvalidFormatError{"Sony ARW column strip has invalid geometry or size"}
        }

        discard try reader.checkedRange(offset, length)
        result.height  += 8
        result.data    = {offset, length}
        result.classic = true
        return #move result
    }

    result.uncompressed = compression == 1
    let count = cast(u64, width) * height
    if length != count * (result.uncompressed ? 2 : 1) or (not result.uncompressed and width & 31)
    {
        fail UnsupportedFormatError{"Sony ARW strip byte count disagrees with its layout"}
    }

    if offset < reader.headerBytes or try fields.integer(278, height) < height
    {
        fail InvalidFormatError{"Sony ARW needs a valid full-height sensor strip"}
    }

    discard try reader.checkedRange(offset, length)
    result.data = {offset, length}
    if result.uncompressed
    {
        // The DSC-R1 stores big-endian sensor words inside a little-endian TIFF.
        result.bigEndianWords = model == "DSC-R1"
        return #move result
    }

    let curve = try fields.field(0x7010)
    if curve.kind != 3 or curve.count != 4
    {
        fail UnsupportedFormatError{"Sony ARW2 needs four camera tone-curve knots"}
    }

    var previous: u32
    for index in 4_u32
    {
        let knot = (try curve.readInteger(index) >> 2) & 4095
        if knot < previous
        {
            fail InvalidFormatError{"Sony ARW2 tone-curve knots are out of order"}
        }

        result.curveBounds[index] = knot
        previous = knot
    }

    return #move result
}

private struct SonyCurve
{
    knots: [4] Math.Simd.U16x8
}

private func buildSonyCurve(bounds: *const ([4] u32))->SonyCurve
{
    using Math.Simd
    return {knots: [splat(cast(u16, (deref bounds)[0])), splat(cast(u16, (deref bounds)[1])),
                    splat(cast(u16, (deref bounds)[2])), splat(cast(u16, (deref bounds)[3]))]}
}

private func buildSonyInsertion()->[256] Math.Simd.U8x16
{
    var result: #returntype
    for top in 16
    {
        for low in 16
        {
            var indices: [16] u8
            var delta:   u8
            for position in 16
            {
                if position == top or position == low
                {
                    indices[position] = 128
                }
                else
                {
                    indices[position] = delta
                    delta += 1
                }
            }

            result[top * 16 + low] = cast(Math.Simd.U8x16, indices)
        }
    }

    return result
}

private const SonyInsertions = #run buildSonyInsertion()

private struct SonyPacket
{
    first, second: Math.Simd.U16x8
}

#[Swag.Inline]
private func linearizeSonyValues(values: Math.Simd.U16x8, curve: *const SonyCurve)->Math.Simd.U16x8
{
    using Math.Simd

    // Each successive knot doubles the slope of the camera's linearization.
    let sample = values << 1
    return sample + subSaturating(sample, curve.knots[0]) + (subSaturating(sample, curve.knots[1]) << 1) +
           (subSaturating(sample, curve.knots[2]) << 2) + (subSaturating(sample, curve.knots[3]) << 3)
}

#[Swag.Inline]
private func unpackSonyPacket(packet: [..] const u8, curve: *const SonyCurve)->SonyPacket fail
{
    using Math.Simd

    let word  = Tiff.rd32(packet, 0, true)
    let top   = word & 2047
    let low   = (word >> 11) & 2047
    let topAt = (word >> 22) & 15
    let lowAt = (word >> 26) & 15
    if top < low or topAt == lowAt
    {
        fail InvalidFormatError{"Sony ARW2 packet has invalid extrema"}
    }

    const FirstBytes      = cast(U8x16, [3_u8, 4, 4, 5, 5, 6, 6, 7, 7, 8, 8, 9, 9, 10, 9, 10])
    const SecondBytes     = cast(U8x16, [10_u8, 11, 11, 12, 12, 13, 13, 14, 14, 15, 15, 128, 128, 128, 128, 128])
    const FirstShift      = cast(U16x8, [8_u16, 16, 32, 64, 128, 256, 512, 4])
    const SecondShift     = cast(U16x8, [8_u16, 16, 32, 64, 128, 256, 0, 0])
    const FirstPositions  = cast(U16x8, [0_u16, 1, 2, 3, 4, 5, 6, 7])
    const SecondPositions = cast(U16x8, [8_u16, 9, 10, 11, 12, 13, 14, 15])

    // Align each seven-bit residual with the high bits of its lane.
    let encoded    = Slice.loadAt!{U8x16}(packet, 0)
    let first      = (cast #bit(U16x8, shuffle(encoded, FirstBytes)) * FirstShift) >> 9
    let second     = (cast #bit(U16x8, shuffle(encoded, SecondBytes)) * SecondShift) >> 9
    let delta      = packUnsigned(cast #bit(S16x8, first), cast #bit(S16x8, second))
    let restored   = shuffle(delta, SonyInsertions[topAt * 16 + lowAt])
    let shift      = 25_u32 - cast(u32, Math.leadingZeros((top - low) | 64))
    let base       = splat(cast(u16, low))
    let limit      = splat(2047_u16)
    let maxAt      = splat(cast(u16, topAt))
    let maxValue   = splat(cast(u16, top))
    let rawLow     = Swag.min((widenLow(restored) << shift) + base, limit)
    let rawHigh    = Swag.min((widenHigh(restored) << shift) + base, limit)
    let valuesLow  = select(FirstPositions == maxAt, maxValue, rawLow)
    let valuesHigh = select(SecondPositions == maxAt, maxValue, rawHigh)
    return {linearizeSonyValues(valuesLow, curve), linearizeSonyValues(valuesHigh, curve)}
}

#[Swag.Inline]
private func unpackSonyRow(source: [..] const u8, target: [..] u16, width: u64, curve: *const SonyCurve) fail
{
    using Math.Simd
    for column in width / 32
    {
        let at   = column * 32
        let even = try unpackSonyPacket(source[at to], curve)
        let odd  = try unpackSonyPacket(source[at + 16 to], curve)
        Slice.storeAt(target, at, interleaveLow(even.first, odd.first))
        Slice.storeAt(target, at + 8, interleaveHigh(even.first, odd.first))
        Slice.storeAt(target, at + 16, interleaveLow(even.second, odd.second))
        Slice.storeAt(target, at + 24, interleaveHigh(even.second, odd.second))
    }
}

private func unpackSonyTileRun(bytes: [..] const u8, layout: *const SonySensorLayout, run: Swag.TileRun!{u16}) fail
{
    let tiles = ref layout.tiles
    for index in run.count()
    {
        let range  = tiles.ranges[run.first() + index]
        let source = bytes[range.offset until range.offset + range.length]
        try decodeSonyLosslessTile(run[index][0].buffer, source, layout.width, layout.bits, tiles.tileWidth, tiles.rows)
    }
}

private func unpackSonyTiles(bytes: [..] const u8, layout: *const SonySensorLayout, target: [..] u16) fail
{
    const MinParallelSamples = 1_000_000_u64
    const MaxWorkers         = 4_u32
    let count   = cast(u32, layout.tiles.ranges.count)
    let samples = cast(u64, layout.width) * layout.height
    let workers = Math.min(count, Math.min(MaxWorkers, Swag.workerCount()))
    let tiles   = Swag.tilesOf(target[until samples], layout.width, layout.tiles.tileWidth, layout.tiles.rows)
    if workers < 2 or samples < MinParallelSamples
    {
        try unpackSonyTileRun(bytes, layout, tiles.runs(1)[0])
        return
    }

    // Each tile resets JPEG prediction and writes a disjoint region of the output mosaic.
    var runs = tiles.runs(workers)
    var tasks: Swag.TaskGroup
    for _ in runs.count()
    {
        let run = runs.take()
        tasks.spawn(func|const bytes, layout, run|() fail
        {
            try unpackSonyTileRun(bytes, layout, run)
        })
    }

    try tasks.join()
}

private func unpackSonyRows(source: [..] const u8, target: [..] u16, width: u64, curve: *const SonyCurve, first, last: u32) fail
{
    for row in first until last
    {
        if Swag.isCancelled()
        {
            fail SonyDecodeCancelledError{"Sony ARW2 decoding was cancelled"}
        }

        let at = cast(u64, row) * width
        try unpackSonyRow(source[at to], target[cast(u64, row - first) * width to], width, curve)
    }
}

internal func unpackSonySensor(bytes: [..] const u8, layout: *const SonySensorLayout, target: [..] u16) fail
    where lends bytes
    where lends target
    where lends layout
{
    if layout.srf
    {
        let source = bytes[layout.data.offset until layout.data.offset + layout.data.length]
        try unpackSonySrfWords(source, layout.srfSeed, target[until source.count / 2])
        return
    }

    if layout.classic
    {
        let source = bytes[layout.data.offset until layout.data.offset + layout.data.length]
        try unpackSonyClassic(source, layout.width, layout.height, target[until cast(u64, layout.width) * layout.height])
        return
    }

    if layout.uncompressed
    {
        if Swag.isCancelled()
        {
            fail SonyDecodeCancelledError{"Sony ARW decoding was cancelled"}
        }

        let source = bytes[layout.data.offset until layout.data.offset + layout.data.length]
        if layout.bigEndianWords != (Math.bigEndianToNative(1_u16) == 1)
        {
            Dpx.swapSampleBytes!{16}(source, Slice.asMutableBytes(target), layout.data.length / 2)
        }
        else
        {
            Slice.copy(Slice.asMutableBytes(target)[until source.count], source)
        }

        return
    }

    if layout.tiles.ranges.count
    {
        try unpackSonyTiles(bytes, layout, target)
        return
    }

    const MinParallelSamples = 8_000_000_u64
    const MaxWorkers         = 4_u32
    let curve   = buildSonyCurve(ref layout.curveBounds)
    let profile = ref curve
    let source  = bytes[layout.data.offset until layout.data.offset + layout.data.length]
    let width   = cast(u64, layout.width)
    let height  = layout.height
    let workers = width * height >= MinParallelSamples ? Math.min(height, Math.min(MaxWorkers, Swag.workerCount())) : 1_u32
    if workers < 2
    {
        try unpackSonyRows(source, target, width, profile, 0, height)
        return
    }

    // The row bands share the read-only curve and write disjoint output ranges.
    var bands = Swag.lanesOf(target[until width * height], width, workers)
    var tasks: Swag.TaskGroup
    for lane in bands.count()
    {
        let band  = bands.take()
        let first = cast(u32, bands.firstRow(lane))
        let last  = first + cast(u32, band.count / width)
        tasks.spawn(func|source, band, width, profile, first, last|() fail
        {
            try unpackSonyRows(source, band, width, profile, first, last)
        })
    }

    try tasks.join()
}

// Collect the central Bayer cells of the reduced raster directly from its packed rows.
// A single raw row is reused, and rows outside those cells are never expanded.
internal func unpackReducedSonySensor(bytes: [..] const u8, sensor: *const SonySensorLayout, crop: *const DngSensorPreview, step, width, height: u32, target: [..] u16) fail
{
    let curve     = buildSonyCurve(ref sensor.curveBounds)
    let first     = bytes[sensor.data.offset until sensor.data.offset + sensor.data.length]
    let pitch     = cast(u64, sensor.width)
    var scratch: Array!{u16}
    let samples   = scratch.emplaceInitSlice(pitch)
    var output    = target
    let firstX    = crop.cropX + 2 * (step / 2)
    let lastX     = (width - 1) * step
    let lastCellX = crop.cropX + 2 * (lastX + Math.min(step, crop.width - lastX) / 2)
    for row in height
    {
        if Swag.isCancelled()
        {
            fail SonyDecodeCancelledError{"Sony ARW2 decoding was cancelled"}
        }

        let y       = row * step
        let cellY   = y + Math.min(step, crop.height - y) / 2
        let sourceY = crop.cropY + 2 * cellY
        for dy in 2_u32
        {
            let source = first[cast(u64, sourceY + dy) * pitch to]
            try unpackSonyRow(source, samples, pitch, ref curve)
            var sourceX = firstX
            for _ in width - 1
            {
                output[0] = samples[sourceX]
                output[1] = samples[sourceX + 1]
                output    = output[2 to]
                sourceX   += 2 * step
            }

            // A partial region at the right edge can select a different center.
            output[0] = samples[lastCellX]
            output[1] = samples[lastCellX + 1]
            output    = output[2 to]
        }
    }
}

internal func decodeSonySensor(bytes: [..] const u8, options: DecodeOptions)->SonySensor fail
{
    try checkInputSize(bytes.count, options)
    var reader = Reader{bytes: bytes}
    let root   = try reader.readExifRoot()
    let layout = try inspectSonySensor(ref reader, ref root)
    let width  = cast(s32, layout.width)
    let height = cast(s32, layout.height)
    try options.checkImage(width, height, .Gray16)
    var result = SonySensor{width, height, bits: layout.bits, orientation: layout.orientation, cfa: layout.cfa}
    if options.decodePixels
    {
        let count = cast(u64, layout.width) * layout.height
        result.samples.reserve(count)
        result.samples.resize(count)
        try unpackSonySensor(bytes, ref layout, result.samples.toSlice())
    }

    return #move result
}
