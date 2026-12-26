//! Writes OpenEXR DWAA/DWAB chunks: quantized 8 by 8 DCT color planes, run-length alpha planes, and
//! Deflate-compressed planes for every other channel.
//
#global namespace Exr
#global #[Swag.StrictSafety]

using Core, Core.Errors, Core.Math

// Coded planes of one chunk.
private struct DwaEncodeScratch
{
    plain:        Array!{u8}
    runPlanes:    Array!{u8}
    averages:     Array!{u8}
    coefficients: Array!{u16}
    group:        Array!{u8}
}

// Tables shared by every chunk of a part.
struct DwaPlan
{
    toNonlinear: Array!{f32}     // Perceptual value of each half value.
    luma:        DwaTolerance
    chroma:      DwaTolerance
}

// Largest error of each coefficient, in the order of `inverseDwaBlock`.
private struct DwaTolerance
{
    values: [16] Simd.F32x4
}

// JPEG quantization tables, which give the relative visibility of each frequency.
private const LumaVisibility: [64] u8 = [
    16, 11, 10, 16, 24, 40, 51, 61, 12, 12, 14, 19, 26, 58, 60, 55,
    14, 13, 16, 24, 40, 57, 69, 56, 14, 17, 22, 29, 51, 87, 80, 62,
    18, 22, 37, 56, 68, 109, 103, 77, 24, 35, 55, 64, 81, 104, 113, 92,
    49, 64, 78, 87, 103, 121, 120, 101, 72, 92, 95, 98, 112, 100, 103, 99]
private const ChromaVisibility: [64] u8 = [
    17, 18, 24, 47, 99, 99, 99, 99, 18, 21, 26, 66, 99, 99, 99, 99,
    24, 26, 56, 99, 99, 99, 99, 99, 47, 66, 99, 99, 99, 99, 99, 99,
    99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99,
    99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99]

private func dwaTolerance(visibility: [64] u8, level: f32)->DwaTolerance
{
    var smallest = 255_u8
    for value in visibility
    {
        smallest = Math.min(smallest, value)
    }

    var result: DwaTolerance
    let lanes = Slice.asMutableBytes(result.values)
    for value, index in visibility
    {
        Slice.storeAt(lanes, ((index & 32) + (index & 7) * 4 + ((index >> 3) & 3)) * 4, level / 100000 * value / smallest)
    }

    return result
}

// Inverse of the map in `buildDwaLinearTable`: a gamma of 2.2 up to one, then a logarithm.
private func buildDwaNonlinearTable()->Array!{f32}
{
    var result: #returntype
    result.resize(65536)
    Slice.clear(result.toSlice())
    for code in 1_u64 until 0x7C00
    {
        let value  = halfToFloat(cast(u16, code))
        let mapped = value <= 1 ? Math.pow(value, 1 / 2.2_f32) : Math.log(value) / 2.2_f32 + 1
        let coded  = halfToFloat(floatToHalf(mapped))
        result[code] = coded
        result[code | 0x8000] = -coded
    }

    return result
}

// Rules of the reference library for channels that benefit from a specific coding.
private const DwaRules: [15] DwaRule = [
    {"R", .Dct, HalfSamples, 0, false}, {"R", .Dct, FloatSamples, 0, false},
    {"G", .Dct, HalfSamples, 1, false}, {"G", .Dct, FloatSamples, 1, false},
    {"B", .Dct, HalfSamples, 2, false}, {"B", .Dct, FloatSamples, 2, false},
    {"Y", .Dct, HalfSamples, -1, false}, {"Y", .Dct, FloatSamples, -1, false},
    {"BY", .Dct, HalfSamples, -1, false}, {"BY", .Dct, FloatSamples, -1, false},
    {"RY", .Dct, HalfSamples, -1, false}, {"RY", .Dct, FloatSamples, -1, false},
    {"A", .RunLength, 0, -1, false}, {"A", .RunLength, HalfSamples, -1, false}, {"A", .RunLength, FloatSamples, -1, false}]

// Prepares the shared state of a part.
func planDwa(plan: *DwaPlan, level: f32) fail
    where ends plan.toNonlinear
{
    if not (level >= 0 and level <= 100000)
    {
        fail BadParameterError{"OpenEXR DWA level must be from 0 to 100000"}
    }

    plan.toNonlinear = buildDwaNonlinearTable()
    plan.luma        = dwaTolerance(LumaVisibility, level)
    plan.chroma      = dwaTolerance(ChromaVisibility, level)
}

// Rounds nonnegative values toward zero to half values, saturating at the largest finite one.
#[Swag.Inline]
private func floorDwaHalves(value: Simd.F32x4)->Simd.U32x4
{
    let bits   = cast #bit(Simd.U32x4, value)
    let normal = (bits - Simd.splat(0x3800_0000_u32)) >> 13
    let tiny   = cast #bit(Simd.U32x4, Simd.truncateToS32(value * Simd.splat(16777216.0_f32)))
    let result = Simd.select(value < Simd.splat(6.103515625e-05_f32), tiny, normal)
    return Simd.select(value >= Simd.splat(65504.0_f32), Simd.splat(0x7BFF_u32), result)
}

// Finds the half value with the fewest set bits above `floor` and up to `ceiling`, which entropy
// coding favors. The one nearest to `source` wins among equals. `source` lies in the same range.
#[Swag.Inline]
private func fewestDwaBits(source, floor, ceiling: u32)->u32
{
    // The source keeps its bits down to the first one where the floor differs.
    let lowShift = 31 - Math.leadingZeros(source ^ floor)
    let low      = (source >> lowShift) << lowShift
    if source == ceiling or low == source
    {
        return low
    }

    // Values above need the bits shared with the ceiling and one more.
    let highShift = 31 - Math.leadingZeros(source ^ ceiling)
    let shared    = (source >> highShift) << highShift
    if shared == source
    {
        return low
    }

    let high     = shared + (1_u32 << (32 - Math.leadingZeros(source - shared)))
    let lowBits  = Math.countOnes(low)
    let highBits = Math.countOnes(high)
    return highBits < lowBits or highBits == lowBits and high - source < source - low ? high : low
}

// One dimension of the forward DCT over four parallel lines, whose eight vectors start at `first`.
#[Swag.Inline]
private func forwardDwaLines(block: [..] Simd.F32x4, first: u64)
{
    let v = block[first until first + 8]
    const A = Simd.splat(3.535534e-01_f32)
    const B = Simd.splat(4.903926e-01_f32)
    const C = Simd.splat(4.619398e-01_f32)
    const D = Simd.splat(4.157348e-01_f32)
    const E = Simd.splat(2.777851e-01_f32)
    const F = Simd.splat(1.913417e-01_f32)
    const G = Simd.splat(9.754516e-02_f32)
    let sum0  = v[0] + v[7]
    let sum1  = v[1] + v[6]
    let sum2  = v[2] + v[5]
    let sum3  = v[3] + v[4]
    let diff0 = v[0] - v[7]
    let diff1 = v[1] - v[6]
    let diff2 = v[2] - v[5]
    let diff3 = v[3] - v[4]
    let outer = sum0 + sum3
    let inner = sum1 + sum2
    v[0] = (outer + inner) * A
    v[4] = (outer - inner) * A
    v[2] = (sum0 - sum3) * C + (sum1 - sum2) * F
    v[6] = (sum0 - sum3) * F - (sum1 - sum2) * C
    v[1] = (diff0 * B + diff1 * D) + (diff2 * E + diff3 * G)
    v[3] = (diff0 * D - diff1 * G) - (diff2 * B + diff3 * E)
    v[5] = (diff0 * E - diff1 * B) + (diff2 * G + diff3 * D)
    v[7] = (diff0 * G - diff1 * E) + (diff2 * D - diff3 * B)
}

// The input has the left four columns of each row in its first half and the right four columns in
// its second half. The result has the layout that `inverseDwaBlock` reads.
private func forwardDwaBlock(samples: *[16] Simd.F32x4)
{
    let block: [..] Simd.F32x4 = deref samples
    forwardDwaLines(block, 0)
    forwardDwaLines(block, 8)
    var turned: [16] Simd.F32x4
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
                turned[part * 8 + half * 4 + lane] = cast #bit(Simd.F32x4, lanes[lane])
            }
        }
    }

    for slot in turned.count
    {
        block[slot] = turned[slot]
    }

    forwardDwaLines(block, 0)
    forwardDwaLines(block, 8)
}

// Mirrors a position past the last sample of an incomplete block.
#[Swag.Inline]
private func mirrorDwa(position, count: u64)->u64
{
    if position < count
    {
        return position
    }

    let beyond = position - count
    return beyond < count ? count - 1 - beyond : count - 1
}

private func loadDwaBlock(source: [..] const u8, plane: ChunkPlane, x, y: u64, toNonlinear: [..] const f32, block: *[16] Simd.F32x4)
{
    let lanes = Slice.asMutableBytes(deref block)
    if plane.sampleBytes == 2 and x + 8 <= plane.width and y + 8 <= plane.rows
    {
        for row in 8_u64
        {
            let start = plane.offset + (y + row) * plane.stride + x * 2
            let line  = source[start until start + 16]
            for column in 4_u64
            {
                Slice.storeAt(lanes, (row * 4 + column) * 4, toNonlinear[Math.readLittleEndian!{u16}(line, column * 2)])
                Slice.storeAt(lanes, (row * 4 + column + 32) * 4, toNonlinear[Math.readLittleEndian!{u16}(line, column * 2 + 8)])
            }
        }

        return
    }

    for row in 8_u64
    {
        let line = source[plane.offset + mirrorDwa(y + row, plane.rows) * plane.stride to]
        for column in 8_u64
        {
            let sample = mirrorDwa(x + column, plane.width) * plane.sampleBytes
            var code: u16
            if plane.sampleBytes == 2
            {
                code = Math.readLittleEndian!{u16}(line, sample)
            }
            else
            {
                // Finite values beyond the half range saturate instead of becoming infinite.
                let value = readF32(line, sample)
                code = floatToHalf(Math.abs(value) < Swag.F32.Inf ? Math.clamp(value, -65504, 65504) : value)
            }

            Slice.storeAt(lanes, ((column & 4) * 8 + row * 4 + (column & 3)) * 4, toNonlinear[code])
        }
    }
}

private impl DwaEncodeScratch
{
    // Appends the coefficients of one block and returns its quantized average.
    mtd addBlock(block: *const ([16] Simd.F32x4), tolerance: *const DwaTolerance)->u16
        where ends .coefficients
    {
        var coded: [64] u16
        for group in 16_u64
        {
            let magnitude = Math.abs((deref block)[group])
            let limit     = tolerance.values[group]
            let large     = magnitude >= limit
            if not Simd.anyTrue(large)
            {
                continue
            }

            // The nearest half value stays available when the tolerance is finer than half precision.
            let one               = Simd.splat(1_u32)
            let nearest           = dwaHalves(magnitude)
            let sources:  [4] u32 = cast([4] u32, nearest)
            let floors:   [4] u32 = cast([4] u32, Math.min(floorDwaHalves(Math.max(magnitude - limit, Simd.splat(0.0_f32))), Math.max(nearest, one) - one))
            let ceilings: [4] u32 = cast([4] u32, Math.max(floorDwaHalves(magnitude + limit), nearest))
            let signs:    [4] u32 = cast([4] u32, (cast #bit(Simd.U32x4, (deref block)[group]) >> 16) & 0x8000_u32)
            let kept:     [4] u32 = cast([4] u32, cast #bit(Simd.U32x4, Simd.select(large, one, Simd.splat(0_u32))))
            for lane in 4_u64 where kept[lane] and sources[lane]
            {
                coded[group * 4 + lane] = cast(u16, fewestDwaBits(sources[lane], floors[lane], ceilings[lane]) | signs[lane])
            }
        }

        .coefficients.reserve(.coefficients.count + DwaBlockSamples)
        var position = 1_u64
        while position < DwaBlockSamples
        {
            let value = coded[dwaSlot(position)]
            var end   = position + 1
            if not value
            {
                while end < DwaBlockSamples and not coded[dwaSlot(end)]
                {
                    end += 1
                }
            }

            // Runs of zeros take the place of values that no coefficient reaches.
            let run = end - position
            .coefficients.add(run == 1 ? value : (end == DwaBlockSamples ? 0xFF00 : 0xFF00 | cast(u16, run)))
            position = end
        }

        return coded[0]
    }

    // Encodes one plane, or three planes through the BT.709 luma and chroma transform.
    mtd addPlanes(source: [..] const u8, planes: [..] const DwaPlane, plan: *const DwaPlan)
        where ends .averages
        where ends .coefficients
    {
        let width   = planes[0].location.width
        let rows    = planes[0].location.rows
        let blocksX = (width + 7) / 8
        let blocks  = blocksX * ((rows + 7) / 8)
        let first   = .averages.count
        .averages.resize(first + planes.count * blocks * 2)
        for index in blocks
        {
            var samples: [3] [16] Simd.F32x4
            for component in planes.count
            {
                loadDwaBlock(source, planes[component].location, index % blocksX * 8, index / blocksX * 8, plan.toNonlinear.toSlice(), ref samples[component])
            }

            if planes.count == 3
            {
                for slot in 16_u64
                {
                    let red   = samples[0][slot]
                    let green = samples[1][slot]
                    let blue  = samples[2][slot]
                    samples[0][slot] = red * 0.2126_f32 + green * 0.7152_f32 + blue * 0.0722_f32
                    samples[1][slot] = red * -0.1146_f32 - green * 0.3854_f32 + blue * 0.5_f32
                    samples[2][slot] = red * 0.5_f32 - green * 0.4542_f32 - blue * 0.0458_f32
                }
            }

            for component in planes.count
            {
                let block: *[16] Simd.F32x4 = ref samples[component]
                forwardDwaBlock(block)
                let average = .addBlock(block, component ? ref plan.chroma : ref plan.luma)
                Math.writeLittleEndian(.averages.toSlice(), first + (component * blocks + index) * 2, average)
            }
        }
    }
}

private func addU64(output: *Array!{u8}, value: u64)
    where ends output
{
    let start = output.count
    output.resize(start + 8)
    Math.writeLittleEndian(output.toSlice(), start, value)
}

// Compresses one chunk. `channels` follow the order of `locations`.
func encodeDwa(source: [..] const u8, locations: [..] const ChunkPlane, rows: u64, channels: [..] const Channel, plan: *const DwaPlan, zlib: *Compress.ZLib, huffman: *PizEncodeScratch, level: Compress.Deflate.CompressionLevel)->Array!{u8} fail
    where result from nothing
    where ends huffman
    where ends zlib
{
    var work: DwaEncodeScratch

    // Each chunk lists the rules that its channels follow, which are matched by the end of a name.
    var ruleBytes: Array!{u8}
    var rules:     Array!{DwaRule}
    for ref rule in DwaRules
    {
        var used = false
        for ref channel in channels where channel.pixelType == rule.pixelType
        {
            used = used or dwaSuffix(channel.name) == rule.suffix
        }

        if used
        {
            rules.add(rule)
            ruleBytes.add(cast([..] const u8, rule.suffix))
            ruleBytes.add(0_u8)
            ruleBytes.add((cast(u8, rule.scheme == .Dct ? 1 : 2) << 2) | (cast(u8, rule.color + 1) << 4))
            ruleBytes.add(cast(u8, rule.pixelType))
        }
    }

    var chunkPlanes: Array!{ChunkPlane}
    for ref location in locations
    {
        var plane = deref location
        plane.rows = rows
        chunkPlanes.add(plane)
    }

    var triplets: Array!{DwaTriplet}
    var planes = classifyDwaPlanes(channels, chunkPlanes.toSlice(), rules.toSlice(), ref triplets)
    for ref layer in triplets
    {
        let members = layer.members
        if members[0] < 0 or members[1] < 0 or members[2] < 0
        {
            continue
        }

        var triplet: [3] DwaPlane
        for index in 3_u64
        {
            triplet[index] = planes[cast(u64, members[index])]
            planes[cast(u64, members[index])].decoded = true
        }

        work.addPlanes(source, triplet, plan)
    }

    for ref plane in planes where not plane.decoded
    {
        let location = ref plane.location
        let input    = source[location.offset to]
        switch plane.scheme
        {
        case .Dct:
            let single: [1] DwaPlane = [plane]
            work.addPlanes(source, single, plan)

        case .RunLength:

            // Each byte of the sample has its own plane.
            for byte in location.sampleBytes
            {
                for row in rows
                {
                    for column in location.width
                    {
                        work.runPlanes.add(input[row * location.stride + column * location.sampleBytes + byte])
                    }
                }
            }

        case .Plain:
            for row in rows
            {
                work.plain.add(input[row * location.stride until row * location.stride + location.width * location.sampleBytes])
            }
        }
    }

    // The packed groups follow one another: plain planes, AC, DC, then run-length planes.
    var output:   #returntype
    var groups:   [4] Array!{u8}
    var runBytes: u64
    if not work.plain.isEmpty()
    {
        groups[0] = try zlib.compress(work.plain.toSlice(), level)
    }

    if not work.coefficients.isEmpty()
    {
        encodePizHuffman(work.coefficients.toSlice(), huffman, ref groups[1])
    }

    if not work.averages.isEmpty()
    {
        applyZipPredictor(work.averages.toSlice(), ref work.group)
        groups[2] = try zlib.compress(work.group.toSlice(), level)
    }

    if not work.runPlanes.isEmpty()
    {
        encodeRle(work.runPlanes.toSlice(), ref work.group)
        runBytes  = work.group.count
        groups[3] = try zlib.compress(work.group.toSlice(), level)
    }

    let header: [11] u64 = [
        2, work.plain.count, groups[0].count, groups[1].count, groups[2].count, groups[3].count,
        runBytes, work.runPlanes.count, work.coefficients.count, work.averages.count / 2, 0]
    for field in header
    {
        addU64(ref output, field)
    }

    let ruleSize = ruleBytes.count + 2
    output.add(cast(u8, ruleSize & 0xFF))
    output.add(cast(u8, ruleSize >> 8))
    output.add(ruleBytes.toSlice())
    for ref group in groups
    {
        output.add(group.toSlice())
    }

    return output
}
