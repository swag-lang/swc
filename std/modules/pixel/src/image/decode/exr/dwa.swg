//! Reconstructs OpenEXR DWAA/DWAB chunks: 8 by 8 DCT color planes, run-length alpha planes, and
//! Deflate-compressed planes for every other channel.
//
#global namespace Exr
#global #[Swag.StrictSafety]

using Core, Core.Errors, Core.Math

const DwaaCompression = 8_u8
const DwabCompression = 9_u8

private const DwaHeaderBytes = 88_u64
const DwaBlockSamples        = 64_u64
private const DwaHuffman     = 0_u64
private const DwaDeflate     = 1_u64

// Order of the coded coefficients. Positions are transposed: rows of the coded block run along the vectors.
private const DwaZigZag: [64] u8 = [
    0, 8, 1, 2, 9, 16, 24, 17, 10, 3, 4, 11, 18, 25, 32, 40,
    33, 26, 19, 12, 5, 6, 13, 20, 27, 34, 41, 48, 56, 49, 42, 35,
    28, 21, 14, 7, 15, 22, 29, 36, 43, 50, 57, 58, 51, 44, 37, 30,
    23, 31, 38, 45, 52, 59, 60, 53, 46, 39, 47, 54, 61, 62, 55, 63]

struct DwaScratch
{
    coefficients: Array!{u16}     // Run-length coded AC coefficients of every DCT channel.
    averages:     Array!{u8}      // One half-float DC coefficient per block and channel.
    runs:         Array!{u8}
    runPlanes:    Array!{u8}
    plainPlanes:  Array!{u8}
}

enum DwaScheme: u8
{
    Plain
    Dct
    RunLength
}

struct DwaRule
{
    suffix:     string
    scheme:     DwaScheme
    pixelType:  u32
    color:      s32     // Position in an RGB triplet, or -1.
    ignoreCase: bool
}

// Files written before channel rules were stored match these names for half and float samples.
private struct DwaLegacyRule
{
    suffix: string
    color:  s32
}

private const DwaLegacyRules: [12] DwaLegacyRule = [
    {"r", 0}, {"red", 0},
    {"g", 1}, {"grn", 1}, {"green", 1},
    {"b", 2}, {"blu", 2}, {"blue", 2},
    {"y", -1}, {"by", -1}, {"ry", -1}, {"a", -1}]

struct DwaPlane
{
    location:    ChunkPlane     // Place of the samples in the decoded chunk.
    scheme:      DwaScheme
    decoded:     bool
    planeOffset: u64     // Offset of the channel among the planes that share its scheme.
}

// The channels of one layer that rules place in an RGB triplet, or -1.
struct DwaTriplet
{
    members: [3] s64
}

private struct DwaHeader
{
    version:                         u64
    plainRawBytes, plainPackedBytes: u64
    acPackedBytes, dcPackedBytes:    u64
    runPackedBytes, runCodedBytes, runRawBytes: u64
    acCount, dcCount:                u64
    acCoder:                         u64
}

private struct DwaDctStream
{
    coefficients: [..] const u16
    cursor:       u64
    averages:     [..] const u8
    average:      u64
}

#[Swag.Inline]
func isDwa(compression: u8)->bool => compression == DwaaCompression or compression == DwabCompression

// Maps the perceptual half values of a DCT plane back to linear half values: a 2.2 power up to
// one, then an exponential that continues its slope.
func buildDwaLinearTable()->Array!{u16}
{
    const Base     = 9.02501329156_f32
    const Infinity = 0x7C00_u64
    var result: #returntype
    result.resize(65536)
    Slice.clear(result.toSlice())
    var saturated = false
    for code in 1 until Infinity
    {
        var linear = Infinity
        if not saturated
        {
            let value = halfToFloat(cast(u16, code))
            let exact = value <= 1 ? Math.pow(cast(f64, value), cast(f64, 2.2_f32)) : Math.pow(cast(f64, Base), cast(f64, value - 1))
            linear    = floatToHalf(cast(f32, exact))
            saturated = linear == Infinity
        }

        result[code] = cast(u16, linear)
        result[code | 0x8000] = cast(u16, linear | 0x8000)
    }

    return result
}

private func readDwaRules(source: [..] const u8, rules: *Array!{DwaRule}) fail
{
    const Schemes: [3] DwaScheme = [.Plain, .Dct, .RunLength]
    var offset: u64
    while offset < source.count
    {
        let suffix = try readText(source, ref offset)
        if source.count - offset < 2
        {
            fail InvalidFormatError{"OpenEXR DWA channel rule is truncated"}
        }

        let flags  = source[offset]
        let scheme = (flags >> 2) & 3
        let color  = cast(s32, flags >> 4) - 1
        let type   = source[offset + 1]
        if scheme > 2 or color > 2 or type > 2
        {
            fail InvalidFormatError{"OpenEXR DWA channel rule is invalid"}
        }

        rules.add({suffix, Schemes[scheme], type, color, (flags & 1) != 0})
        offset += 2
    }
}

private func addLegacyDwaRules(rules: *Array!{DwaRule})
{
    for ref rule in DwaLegacyRules
    {
        let scheme = rule.suffix == "a" ? DwaScheme.RunLength : DwaScheme.Dct
        for type in 1_u32 to 2
        {
            rules.add({rule.suffix, scheme, type, rule.color, true})
        }
    }

    rules.add({"a", DwaScheme.RunLength, 0, -1, true})
}

func classifyDwaPlanes(channels: [..] const Channel, locations: [..] const ChunkPlane, rules: [..] const DwaRule, triplets: *Array!{DwaTriplet})->Array!{DwaPlane}
    where ends triplets
{
    var result:      #returntype
    var layers:      HashTable!{string, u64}
    var schemeBytes: [3] u64
    for index in channels.count
    {
        let name   = channels[index].name
        let suffix = dwaSuffix(name)
        var plane: DwaPlane = {location: locations[index]}
        var color  = -1
        for ref rule in rules where rule.pixelType == channels[index].pixelType
        {
            // A later matching rule replaces the scheme but keeps an earlier color position.
            if rule.ignoreCase ? Latin1.compare(suffix, rule.suffix, ignoreCase: true) == 0 : suffix == rule.suffix
            {
                plane.scheme = rule.scheme
                if rule.color >= 0
                {
                    color = rule.color
                }
            }
        }

        if color >= 0
        {
            let prefix = cast(string, name[until name.count - suffix.count])
            var layer  = triplets.count
            if let found = layers.tryFind(prefix)
            {
                layer = found.value
            }
            else
            {
                layers.add(prefix, layer)
                triplets.add({[-1, -1, -1]})
            }

            triplets[layer].members[color] = cast(s64, index)
        }

        let slot = cast(u64, plane.scheme)
        plane.planeOffset = schemeBytes[slot]
        schemeBytes[slot] += plane.location.sampleBytes * plane.location.width * plane.location.rows
        result.add(plane)
    }

    return result
}

// Place of a coded coefficient among the lanes that `inverseDwaBlock` reads.
#[Swag.Inline]
func dwaSlot(position: u64)->u64
{
    let index = cast(u64, DwaZigZag[position])
    return (index & 4) * 8 + (index >> 3) * 4 + (index & 3)
}

// The part of a channel name after its last dot, which channel rules match.
func dwaSuffix(name: string)->string
{
    var start = name.count
    while start and name[start - 1] != '.'
    {
        start -= 1
    }

    return cast(string, name[start to])
}

// Expands one coefficient, whose magnitude is almost always a normal half value.
#[Swag.Inline]
private func dwaCoefficient(value: u16)->f32
{
    if (value & 0x7C00) == 0 or (value & 0x7C00) == 0x7C00
    {
        return halfToFloat(value)
    }

    return cast #bit(f32, ((cast(u32, value) & 0x8000) << 16) | (((cast(u32, value) & 0x7FFF) << 13) + 0x3800_0000))
}

// Rounds to the nearest half value, ties to even, and saturates finite overflow to infinity.
#[Swag.Inline]
func dwaHalves(value: Simd.F32x4)->Simd.U32x4
{
    const Denormal = Simd.splat(0.5_f32)
    let bits      = cast #bit(Simd.U32x4, value)
    let sign      = (bits >> 16) & 0x8000_u32
    let magnitude = bits & 0x7FFF_FFFF_u32
    let ordered   = cast #bit(Simd.S32x4, magnitude)
    let odd       = (magnitude >> 13) & 1_u32
    let normal    = (magnitude + (odd + 0x0FFF_u32) - Simd.splat(0x3800_0000_u32)) >> 13

    // Adding one half aligns the significand on the smallest subnormal step.
    let subnormal = cast #bit(Simd.U32x4, cast #bit(Simd.F32x4, magnitude) + Denormal) - Simd.splat(0x3F00_0000_u32)
    var result    = Simd.select(ordered < Simd.splat(0x3880_0000_s32), subnormal, normal)
    result = Simd.select(ordered >= Simd.splat(0x477F_F000_s32), Simd.splat(0x7C00_u32), result)
    result = Simd.select(ordered > Simd.splat(0x7F80_0000_s32), Simd.splat(0x7E00_u32), result)
    return result | sign
}

// One dimension of the inverse DCT over four parallel lines, whose eight vectors start at `first`.
#[Swag.Inline]
private func inverseDwaLines(block: [..] Simd.F32x4, first: u64)
{
    let v = block[first until first + 8]
    const A = Simd.splat(3.535536e-01_f32)
    const B = Simd.splat(4.903927e-01_f32)
    const C = Simd.splat(4.619398e-01_f32)
    const D = Simd.splat(4.157349e-01_f32)
    const E = Simd.splat(2.777855e-01_f32)
    const F = Simd.splat(1.913422e-01_f32)
    const G = Simd.splat(9.754573e-02_f32)

    let odd0  = (v[1] * B + v[3] * D) + (v[5] * E + v[7] * G)
    let odd1  = (v[1] * D - v[3] * G) - (v[5] * B + v[7] * E)
    let odd2  = (v[1] * E - v[3] * B) + (v[5] * G + v[7] * D)
    let odd3  = (v[1] * G - v[3] * E) + (v[5] * D - v[7] * B)
    let sum   = (v[0] + v[4]) * A
    let diff  = (v[0] - v[4]) * A
    let outer = v[2] * C + v[6] * F
    let inner = v[2] * F - v[6] * C
    let even0 = sum + outer
    let even1 = diff + inner
    let even2 = diff - inner
    let even3 = sum - outer
    v[0] = even0 + odd0
    v[1] = even1 + odd1
    v[2] = even2 + odd2
    v[3] = even3 + odd3
    v[4] = even3 - odd3
    v[5] = even2 - odd2
    v[6] = even1 - odd1
    v[7] = even0 - odd0
}

// Coefficients arrive transposed, so both passes run over vector lanes. The first half of `block`
// covers coefficient rows 0 to 3, the second half rows 4 to 7. The result has the left four
// columns of each row in the first half and the right four columns in the second half.
private func inverseDwaBlock(block: [..] Simd.F32x4, lowRowsOnly: bool)
{
    inverseDwaLines(block, 0)
    if not lowRowsOnly
    {
        inverseDwaLines(block, 8)
    }

    // Line position p of the upper and lower halves becomes column p of the image.
    var columns: [16] Simd.F32x4
    for half in 2_u64
    {
        for part in 2_u64
        {
            let source = half * 8 + part * 4
            var lanes: [4] Simd.U32x4
            for lane in 4_u64
            {
                lanes[lane] = cast #bit(Simd.U32x4, block[source + lane])
            }

            Simd.transpose4x4(ref lanes)
            for lane in 4_u64
            {
                columns[part * 8 + half * 4 + lane] = cast #bit(Simd.F32x4, lanes[lane])
            }
        }
    }

    for slot in columns.count
    {
        block[slot] = columns[slot]
    }

    inverseDwaLines(block, 0)
    inverseDwaLines(block, 8)
}

private impl DwaDctStream
{
    // Reads one block, whose values take four bytes each, and returns the zigzag position of its last stored coefficient.
    #[Swag.Inline]
    mtd readBlock(block: [..] u8)->u64 fail
    {
        Slice.storeAt(block, 0, dwaCoefficient(Math.readLittleEndian!{u16}(.averages, .average * 2)))
        .average += 1
        var position = 1_u64
        var last: u64
        var cursor   = .cursor
        while position < DwaBlockSamples
        {
            if cursor == .coefficients.count
            {
                fail InvalidFormatError{"OpenEXR DWA coefficients are truncated"}
            }

            let value = .coefficients[cursor]
            cursor += 1
            if value >= 0xFF00
            {
                let run = cast(u64, value & 0xFF)
                position += run ? run : DwaBlockSamples
                continue
            }

            Slice.storeAt(block, dwaSlot(position) * 4, dwaCoefficient(value))
            last     = position
            position += 1
        }

        .cursor = cursor
        return last
    }
}

private func storeDwaBlock(block: [..] const Simd.F32x4, output: [..] u8, stride, sampleBytes, columns, rows: u64, toLinear: maybe [..] const u16)
{
    for row in rows
    {
        let packed = Simd.deinterleaveEven(cast #bit(Simd.U16x8, dwaHalves(block[row])), cast #bit(Simd.U16x8, dwaHalves(block[row + 8])))
        var samples: [8] u16
        Slice.storeAt(samples, 0, packed)
        if toLinear
        {
            for column in 8_u64
            {
                samples[column] = toLinear[samples[column]]
            }
        }

        let target = output[row * stride until row * stride + columns * sampleBytes]
        if sampleBytes == 2
        {
            if columns == 8
            {
                Slice.storeAt(target, 0, Slice.loadAt!{Simd.U16x8}(samples))
                continue
            }

            Slice.copy(target, Slice.asBytes(samples)[until columns * 2])
            continue
        }

        for column in columns
        {
            Slice.storeAt(target, column * 4, halfToFloat(samples[column]))
        }
    }
}

// Decodes one plane, or three planes that share the BT.709 luma and chroma transform.
private func decodeDwaPlanes(stream: *DwaDctStream, planes: [..] const DwaPlane, output: [..] u8, toLinear: maybe [..] const u16) fail
{
    let width   = planes[0].location.width
    let rows    = planes[0].location.rows
    let blocksX = (width + 7) / 8
    let blocksY = (rows + 7) / 8
    let blocks  = blocksX * blocksY
    let first   = stream.average
    if planes.count * blocks > stream.averages.count / 2 - first
    {
        fail InvalidFormatError{"OpenEXR DWA block averages are truncated"}
    }

    for blockIndex in blocks
    {
        var samples: [3] [16] Simd.F32x4
        for component in planes.count
        {
            let block: [..] Simd.F32x4 = samples[component]
            stream.average = first + component * blocks + blockIndex
            let last = try stream.readBlock(Slice.asMutableBytes(block))
            if not last
            {
                let average = Simd.splat(block[0][0] * 3.535536e-01 * 3.535536e-01)
                for slot in 16_u64
                {
                    block[slot] = average
                }
            }
            else
            {
                inverseDwaBlock(block, last < 10)
            }
        }

        if planes.count == 3
        {
            for slot in 16_u64
            {
                let luma = samples[0][slot]
                let blue = samples[1][slot]
                let red  = samples[2][slot]
                samples[0][slot] = luma + red * 1.5747_f32
                samples[1][slot] = (blue * -0.1873_f32 + luma) + red * -0.4682_f32
                samples[2][slot] = blue * 1.8556_f32 + luma
            }
        }

        let x       = blockIndex % blocksX * 8
        let y       = blockIndex / blocksX * 8
        let columns = Math.min(8_u64, width - x)
        let lines   = Math.min(8_u64, rows - y)
        for component in planes.count
        {
            let plane  = ref planes[component].location
            let target = output[plane.offset + y * plane.stride + x * plane.sampleBytes to]
            storeDwaBlock(samples[component], target, plane.stride, plane.sampleBytes, columns, lines, toLinear)
        }
    }

    stream.average = first + planes.count * blocks
}

private func inflateDwa(packed: [..] const u8, expected: u64, output: *Array!{u8}) fail
    where ends output
{
    output.clear()
    if not expected
    {
        if packed.count
        {
            fail InvalidFormatError{"OpenEXR DWA chunk stores data for an unused plane group"}
        }

        return
    }

    var zlib: Compress.ZLib
    try zlib.decompress(output, packed, expected, maxOutputSize: expected)
    if output.count != expected
    {
        fail InvalidFormatError{"OpenEXR DWA plane group has an invalid decoded size"}
    }
}

private func takeDwaGroup(packed: [..] const u8, offset: *u64, size: u64)->[..] const u8 fail
{
    let start = deref offset
    if size > packed.count - start
    {
        fail InvalidFormatError{"OpenEXR DWA chunk is truncated"}
    }

    deref offset = start + size
    return packed[start until start + size]
}

func decodeDwa(packed: [..] const u8, expected: u64, locations: [..] const ChunkPlane, channels: [..] const Channel, toLinear: [..] const u16, work: *DwaScratch, piz: *PizScratch, unpacked, reordered: *Array!{u8}) fail
    where ends piz
    where ends reordered
    where ends unpacked
    where ends work
{
    if packed.count < DwaHeaderBytes
    {
        fail InvalidFormatError{"OpenEXR DWA header is truncated"}
    }

    var fields: [11] u64
    for index in fields.count
    {
        fields[index] = Math.readLittleEndian!{u64}(packed, index * 8)
    }

    let header: DwaHeader = {fields[0], fields[1], fields[2], fields[3], fields[4], fields[5], fields[6], fields[7], fields[8], fields[9], fields[10]}
    if header.version > 2
    {
        fail UnsupportedFormatError{"OpenEXR DWA chunk version is not supported"}
    }

    var offset = DwaHeaderBytes
    var rules: Array!{DwaRule}
    if header.version == 2
    {
        let bytes = packed.count - offset >= 2 ? cast(u64, Math.readLittleEndian!{u16}(packed, offset)) : 0
        if bytes < 2 or bytes > packed.count - offset
        {
            fail InvalidFormatError{"OpenEXR DWA channel rules have an invalid size"}
        }

        try readDwaRules(packed[offset + 2 until offset + bytes], ref rules)
        offset += bytes
    }
    else
    {
        addLegacyDwaRules(ref rules)
    }

    // The packed groups follow one another: plain planes, AC, DC, then run-length planes.
    let plainGroup   = try takeDwaGroup(packed, ref offset, header.plainPackedBytes)
    let acGroup      = try takeDwaGroup(packed, ref offset, header.acPackedBytes)
    let averageGroup = try takeDwaGroup(packed, ref offset, header.dcPackedBytes)
    let runGroup     = try takeDwaGroup(packed, ref offset, header.runPackedBytes)

    var triplets:    Array!{DwaTriplet}
    var planes = classifyDwaPlanes(channels, locations, rules.toSlice(), ref triplets)
    var schemeBytes: [3] u64
    var blocks:      u64
    for ref plane in planes
    {
        let location = ref plane.location
        schemeBytes[cast(u64, plane.scheme)] += location.sampleBytes * location.width * location.rows
        if plane.scheme == .Dct
        {
            blocks += (location.width + 7) / 8 * ((location.rows + 7) / 8)
        }
    }

    if header.plainRawBytes != schemeBytes[cast(u64, DwaScheme.Plain)] or
       header.runRawBytes != schemeBytes[cast(u64, DwaScheme.RunLength)] or
       header.runCodedBytes > 2 * header.runRawBytes or
       header.dcCount != blocks or
       header.acCount > blocks * (DwaBlockSamples - 1)
    {
        fail InvalidFormatError{"OpenEXR DWA header disagrees with the image channels"}
    }

    try inflateDwa(plainGroup, header.plainRawBytes, ref work.plainPlanes)
    try inflateDwa(runGroup, header.runCodedBytes, ref work.runs)
    work.runPlanes.clear()
    if header.runRawBytes
    {
        try decodeRleScanline(work.runs.toSlice(), header.runRawBytes, ref work.runPlanes)
    }

    work.coefficients.resize(header.acCount)
    if header.acCount and header.acCoder == DwaHuffman
    {
        try decodePizHuffman(acGroup, work.coefficients.toSlice(), piz)
    }
    else if header.acCount and header.acCoder == DwaDeflate
    {
        try inflateDwa(acGroup, header.acCount * 2, unpacked)
        for index in header.acCount
        {
            work.coefficients[index] = Math.readLittleEndian!{u16}(unpacked.toSlice(), index * 2)
        }
    }
    else if header.acCount or acGroup.count
    {
        fail InvalidFormatError{"OpenEXR DWA coefficient coding is invalid"}
    }

    try inflateDwa(averageGroup, header.dcCount * 2, unpacked)
    undoZipPredictor(unpacked.toSlice(), ref work.averages)

    reordered.resizeUninitialized(expected)
    let output = reordered.toSlice()
    var stream: DwaDctStream = {coefficients: work.coefficients.toSlice(), averages: work.averages.toSlice()}

    // Complete RGB triplets of each layer come first.
    for ref layer in triplets
    {
        let members = layer.members
        if members[0] < 0 or members[1] < 0 or members[2] < 0
        {
            continue
        }

        let red   = cast(u64, members[0])
        let green = cast(u64, members[1])
        let blue  = cast(u64, members[2])
        if not sharesSampling(channels, red, green) or not sharesSampling(channels, red, blue)
        {
            continue
        }

        if planes[red].scheme != .Dct or planes[green].scheme != .Dct or planes[blue].scheme != .Dct
        {
            fail InvalidFormatError{"OpenEXR DWA color channels use different codings"}
        }

        let triplet: [3] DwaPlane = [planes[red], planes[green], planes[blue]]
        planes[red].decoded   = true
        planes[green].decoded = true
        planes[blue].decoded  = true
        try decodeDwaPlanes(ref stream, triplet, output, toLinear)
    }

    for index in planes.count where not planes[index].decoded
    {
        let plane    = planes[index]
        let location = plane.location
        let target   = output[location.offset to]
        switch plane.scheme
        {
        case .Dct:
            let single: [1] DwaPlane = [plane]
            try decodeDwaPlanes(ref stream, single, output, channels[index].pLinear ? null : toLinear)

        case .RunLength:

            // Each byte of the sample has its own plane.
            for row in location.rows
            {
                for byte in location.sampleBytes
                {
                    let start  = plane.planeOffset + (byte * location.rows + row) * location.width
                    let source = work.runPlanes.toSlice()[start until start + location.width]
                    for column in location.width
                    {
                        target[row * location.stride + column * location.sampleBytes + byte] = source[column]
                    }
                }
            }

        case .Plain:
            let bytes = location.width * location.sampleBytes
            for row in location.rows
            {
                let start = plane.planeOffset + row * bytes
                Slice.copy(target[row * location.stride until row * location.stride + bytes], work.plainPlanes.toSlice()[start until start + bytes])
            }
        }
    }
}
