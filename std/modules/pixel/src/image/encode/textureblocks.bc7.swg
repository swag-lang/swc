#global #[Swag.StrictSafety]

//! Format: BC7 block compression.
//! Supported: RGBA8 images, in modes 1, 3, 5, 6 and 7.
//! Role: This file fits one BC7 block per four-by-four texels, for textures cooked for a GPU.
//
// Every block is first fitted in mode 6, one line of RGBA colors with sixteen steps. A block it
// fits within `Bc7GoodError` is written so; the others try the modes that suit their content and
// keep the one of least squared error over the four channels:
//
// - an opaque block tries two lines of colors, one per subset of the texels, in mode 3 (seven bits
//   per channel, four steps) and mode 1 (six bits, eight steps);
// - a block whose alpha varies tries mode 5, a line of colors and a separate line of alpha, and
//   two lines of RGBA colors in mode 7.
//
// The subsets of the two-line modes are one of 64 fixed partitions. The texels are split in two
// clusters, the partitions that differ least from that split are shortlisted, and the shortlist is
// ranked by the error of the best continuous line through each subset, the variance off its
// principal axis. The best partition is fitted using the lines already found for its subsets.
//
// A line starts along the principal axis of its texels, its ends at their extreme projections;
// least squares then refit the endpoints to the chosen indices while that lowers the error.
//
// Ties and near ties between fits are frequent, and one rounding decides them: the floats of this
// file round after each operation, so an image gives the same blocks in every build configuration.

#global namespace TextureBlocks
#global #[Swag.StrictFloat]

using Core, Core.Math

// Interpolation weights of two-, three- and four-bit indices, out of 64.
const Bc7EncodeWeights2: [4] s32  = [0, 21, 43, 64]
const Bc7EncodeWeights3: [8] s32  = [0, 9, 18, 27, 37, 46, 55, 64]
const Bc7EncodeWeights4: [16] s32 = [0, 4, 9, 13, 17, 21, 26, 30, 34, 38, 43, 47, 51, 55, 60, 64]

// Squared error over a block, summed over its sixteen texels and four channels, below which the
// mode 6 fit is kept without trying another mode: under one and a half codes of error per
// channel, where the other modes rarely do better.
const Bc7GoodError = 16 * 4 * 2

// How the parity bits of the endpoints of a mode are stored.
enum Bc7Parity
{
    None       // No parity bit.
    Shared     // One bit for both endpoints of a subset.
    Unique     // One bit per endpoint.
}

// The endpoints of one subset of a block as stored: codes without their parity bits.
struct Bc7Endpoints
{
    low:     [4] s32
    high:    [4] s32
    lowBit:  s32
    highBit: s32
}

// One encoding of a block, the mode, the stored fields and the squared error they decode to.
struct Bc7Candidate
{
    mode:         s32
    partition:    s32
    subsets:      [2] Bc7Endpoints     // For mode 5, the colors in channels zero to two and alpha in channel three of the first.
    indices:      [16] s32
    alphaIndices: [16] s32     // The separate alpha indices of mode 5.
    error:        s32 = Swag.S32.Max
}

// The texels of a subset as a line: their mean, the principal axis of their spread, and the
// variance off that axis, the error of the best continuous line through them.
struct Bc7Line
{
    mean:     [4] f32
    axis:     [4] f32     // Zero when the texels are all equal.
    variance: f32
}

// The partition chosen for a two-subset mode, with the line of each subset.
struct Bc7Partition
{
    index: s32
    lines: [2] Bc7Line
}

// Texels of the second subset of each two-subset partition, one bit per texel.
const Bc7PartitionMasks = bc7PartitionMasks()

// Returns the texels of the second subset of each two-subset partition.
#[Swag.ConstExpr]
func bc7PartitionMasks()->[64] u16
{
    var result: [64] u16
    for partition in 64
    {
        let shape = BlockPartitions[0, partition]
        for texel in 16 where ((shape >> (texel * 2)) & 3) == 1
        {
            result[partition] |= cast(u16, 1 << texel)
        }
    }

    return result
}

// A split and its complement are equivalent, so the distance is at most eight.
// Reading each distance from its lowest bit preserves partition order on ties.
func closestPartitions(clusters: u16)->[8] s32
{
    var buckets: [9] u64
    for partition in 64
    {
        let differ = Math.countOnes(clusters ^ Bc7PartitionMasks[partition])
        buckets[Math.min(differ, 16 - differ)] |= 1_u64 << partition
    }

    var result: #returntype
    var slot = 0_u64
    for bucket in buckets
    {
        var remaining = bucket
        while remaining
        {
            result[slot] = cast(s32, Math.trailingZeros(remaining))
            slot         += 1
            if slot == result.count
            {
                return result
            }

            remaining &= remaining - 1
        }
    }

    return result
}

// Returns the texel whose index of subset `subset` of `partition` lacks its high bit: the first
// texel for the first subset, the one the partition table marks for the second.
#[Swag.Inline]
func bc7Anchor(partition, subset: s32)->s32
{
    if subset == 0
    {
        return 0
    }

    let anchors = cast(u32, (BlockPartitions[0, partition] >> 32) & 0xFFFE)
    return cast(s32, Math.trailingZeros(anchors))
}

// Returns the interpolation weights of indices of `bits` bits.
#[Swag.Inline]
func bc7EncodeWeights(bits: s32)->[..] const s32
{
    switch bits
    {
    case 2:  return Bc7EncodeWeights2
    case 3:  return Bc7EncodeWeights3
    default: return Bc7EncodeWeights4
    }
}

// Returns the eight-bit value an endpoint channel of `bits` bits decodes to, with parity bit
// `bit`, or none when it is negative.
#[Swag.Inline]
func expandBc7Code(code, bits, bit: s32)->s32
{
    let value    = bit >= 0 ? (code << 1) | bit : code
    let width    = bit >= 0 ? bits + 1 : bits
    let expanded = value << (8 - width)
    return expanded | (expanded >> width)
}

// Two consecutive decoded codes change places at their midpoint, always
// an integer or half integer. At the midpoint itself the lower code wins.
// Store the code and its decoded byte together for the endpoint error.
private func buildBc7Codes()->[4, 3, 511] u16
{
    var result: #returntype
    for bits in 5_s32 to 8
    {
        for bit in -1_s32 to 1
        {
            if bits == 8 and bit >= 0
            {
                continue
            }

            var code  = 0
            var value = expandBc7Code(code, bits, bit)
            for step in 0_s32 to 510
            {
                if code + 1 < (1 << bits)
                {
                    let next = expandBc7Code(code + 1, bits, bit)
                    if step > value + next
                    {
                        code  += 1
                        value = next
                    }
                }

                result[bits - 5, bit + 1, step] = cast(u16, code | (value << 8))
            }
        }
    }

    return result
}

private const Bc7Codes = #run buildBc7Codes()

// Quantizes the channels `FIRST` to `FIRST + COUNT` of `value` to codes of `bits` bits with
// parity bit `bit` (none when negative), each code the one that decodes closest; returns the
// squared distance of the decoded endpoint.
func quantizeBc7Channels!{FIRST: s32, COUNT: s32}(value: [4] f32, bits, bit: s32, codes: *[4] s32)->f32
{
    var distance = 0_f32
    for channel in FIRST until FIRST + COUNT
    {
        let step  = Math.ceilS32(value[channel] * 2)
        let pair  = Bc7Codes[bits - 5, bit + 1, step]
        let delta = cast(f32, pair >> 8) - value[channel]
        (deref codes)[channel] = cast(s32, pair & 255)
        distance += delta * delta
    }

    return distance
}

// The texels of one block and the fits of its subsets.
struct Bc7Block
{
    texels: [64] s32     // RGBA channels of the sixteen texels, red first.
    colors: [16] Simd.F32x4
}

impl Bc7Block
{
    // Quantizes the endpoints `low` and `high` of a subset for channels `FIRST` to `FIRST + COUNT`
    // with the parity bits `parity` allows, `forcedBit` when it is not negative.
    func quantize!{FIRST: s32, COUNT: s32}(low, high: [4] f32, bits: s32, parity: Bc7Parity, forcedBit: s32)->Bc7Endpoints
    {
        var result: #returntype
        switch parity
        {
        case .None:
            discard quantizeBc7Channels!{FIRST, COUNT}(low, bits, -1, ref result.low)
            discard quantizeBc7Channels!{FIRST, COUNT}(high, bits, -1, ref result.high)
            result.lowBit, result.highBit = -1

        case .Shared:
            var best = Swag.F32.Max
            for bit in 2 where forcedBit < 0 or bit == forcedBit
            {
                var lowCodes, highCodes: [4] s32
                let distance = quantizeBc7Channels!{FIRST, COUNT}(low, bits, bit, ref lowCodes) +
                               quantizeBc7Channels!{FIRST, COUNT}(high, bits, bit, ref highCodes)
                if distance < best
                {
                    best        = distance
                    result.low  = lowCodes
                    result.high = highCodes
                    result.lowBit, result.highBit = bit
                }
            }

        case .Unique:
            result.lowBit  = quantizeEndpoint!{FIRST, COUNT}(low, bits, forcedBit, ref result.low)
            result.highBit = quantizeEndpoint!{FIRST, COUNT}(high, bits, forcedBit, ref result.high)
        }

        return result
    }

    // Quantizes one endpoint with its own parity bit, the one that lands closest or `forcedBit`
    // when it is not negative; returns the bit.
    func quantizeEndpoint!{FIRST: s32, COUNT: s32}(value: [4] f32, bits, forcedBit: s32, codes: *[4] s32)->s32
    {
        var best    = Swag.F32.Max
        var bestBit = 0
        for bit in 2 where forcedBit < 0 or bit == forcedBit
        {
            var candidate: [4] s32
            let distance = quantizeBc7Channels!{FIRST, COUNT}(value, bits, bit, ref candidate)
            if distance < best
            {
                best        = distance
                bestBit     = bit
                deref codes = candidate
            }
        }

        return bestBit
    }

    // Chooses the index of each texel of `mask` for `endpoints`, over channels `FIRST` to
    // `FIRST + COUNT`, and returns their squared error.
    mtd const index!{FIRST: s32, COUNT: s32, INDEXBITS: s32}(mask: u16, endpoints: Bc7Endpoints, bits: s32, indices: *[16] s32)->s32
    {
        var low, high: [8] s16
        for channel in FIRST until FIRST + COUNT
        {
            low[channel]  = cast(s16, expandBc7Code(endpoints.low[channel], bits, endpoints.lowBit))
            high[channel] = cast(s16, expandBc7Code(endpoints.high[channel], bits, endpoints.highBit))
        }

        // RGBA fits in four 16-bit lanes. Interpolation also fits before the shift.
        let start     = cast(Simd.S16x8, low)
        let direction = cast(Simd.S16x8, high) - start
        let weights   = bc7EncodeWeights(INDEXBITS)
        let steps     = (1 << INDEXBITS)
        const Lanes = cast(Simd.S16x8, [0_s16, 1, 2, 3, 4, 5, 6, 7])
        let active   = (Lanes >= Simd.splat(cast(s16, FIRST))) & (Lanes < Simd.splat(cast(s16, FIRST + COUNT)))
        let channels = cast #bit(Simd.S16x8, active)

        #static if INDEXBITS < 4
        {
            // Each pair of lanes holds RG or BA for one palette entry.
            // Pairwise products then give four exact squared distances at once.
            const Rg      = cast(Simd.U16x8, [0_u16, 1, 0, 1, 0, 1, 0, 1])
            const Ba      = cast(Simd.U16x8, [2_u16, 3, 2, 3, 2, 3, 2, 3])
            const Repeat  = cast(Simd.U16x8, [0_u16, 0, 1, 1, 2, 2, 3, 3])
            const Offsets = cast(Simd.S32x4, [0_s32, 1, 2, 3])
            var rg, ba: [2] Simd.S16x8
            for group in steps / 4
            {
                let w       = Slice.loadAt!{Simd.S32x4}(weights, group * 4)
                let factors = Simd.permute(Simd.packSigned(w, w), Repeat)
                rg[group] = (Simd.permute(start, Rg) * 64 + Simd.permute(direction, Rg) * factors + 32) >> 6
                ba[group] = (Simd.permute(start, Ba) * 64 + Simd.permute(direction, Ba) * factors + 32) >> 6
            }

            var total   = 0
            var pending = cast(u32, mask)
            while pending
            {
                let texel = Math.trailingZeros(pending)
                pending &= pending - 1
                let sample = Simd.packSigned(Slice.loadAt!{Simd.S32x4}(.texels, texel * 4), Simd.splat(0_s32)) & channels
                var best   = Swag.S32.Max
                for group in steps / 4
                {
                    let x         = rg[group] - Simd.permute(sample, Rg)
                    let y         = ba[group] - Simd.permute(sample, Ba)
                    let distances = Simd.mulAddPairs(x, x) + Simd.mulAddPairs(y, y)

                    // Pack the index below the distance to prefer the first on ties.
                    best = Math.min(best, Simd.minimum(distances * 8 + Offsets) + cast(s32, group * 4))
                }

                (deref indices)[texel] = best & 7
                total += best >> 3
            }

            return total
        }
        else
        {
            var palette: [16] Simd.S16x8
            for index in steps
            {
                palette[index] = (start * 64 + direction * cast(s16, weights[index]) + 32) >> 6
            }

            let length    = Simd.sum(Simd.mulAddPairs(direction, direction))
            var error     = 0
            var remaining = cast(u32, mask)
            while remaining
            {
                let texel = Math.trailingZeros(remaining)
                remaining &= remaining - 1
                let sample = Simd.packSigned(Slice.loadAt!{Simd.S32x4}(.texels, texel * 4), Simd.splat(0_s32)) & channels

                // The sixteen-step projection is within one of the nearest index.
                var guess = 0
                if length
                {
                    let dot = Simd.sum(Simd.mulAddPairs(sample - start, direction))
                    guess = Math.clamp(cast(s32, Math.round(cast(f32, dot) * 15 / cast(f32, length))), 0, 15)
                }

                let lowestIndex  = Math.max(guess - 1, 0)
                let highestIndex = Math.min(guess + 1, 15)
                var bestIndex    = lowestIndex
                var bestError    = Swag.S32.Max
                for index in lowestIndex to highestIndex
                {
                    let delta    = palette[index] - sample
                    let distance = Simd.sum(Simd.mulAddPairs(delta, delta))
                    if distance < bestError
                    {
                        bestError = distance
                        bestIndex = index
                    }
                }

                (deref indices)[texel] = bestIndex
                error += bestError
            }

            return error
        }
    }

    // Fits one line of colors to the texels of `mask` over channels `FIRST` to `FIRST + COUNT`,
    // with endpoints of `bits` bits and parity bits as `parity` stores them, and indices of
    // `INDEXBITS` bits; writes its endpoints and the indices of its texels, and returns its error.
    mtd const fit!{FIRST: s32, COUNT: s32, INDEXBITS: s32}(mask: u16, line: Bc7Line, bits: s32, parity: Bc7Parity, forcedBit: s32, endpoints: *Bc7Endpoints, indices: *[16] s32)->s32
    {
        // The ends of the line are the extreme projections of the texels on the axis.
        var low, high: [4] f32 = line.mean
        var norm = 0_f32
        for channel in FIRST until FIRST + COUNT
        {
            norm += line.axis[channel] * line.axis[channel]
        }

        if norm > 0
        {
            var start = Swag.F32.Max
            var end   = -Swag.F32.Max
            for texel in 16 where (mask >> texel) & 1
            {
                var t = 0_f32
                for channel in FIRST until FIRST + COUNT
                {
                    t += (cast(f32, .texels[texel * 4 + channel]) - line.mean[channel]) * line.axis[channel]
                }

                start = Math.min(start, t / norm)
                end   = Math.max(end, t / norm)
            }

            for channel in FIRST until FIRST + COUNT
            {
                low[channel]  = Math.clamp(line.mean[channel] + start * line.axis[channel], 0, 255)
                high[channel] = Math.clamp(line.mean[channel] + end * line.axis[channel], 0, 255)
            }
        }

        deref endpoints = quantize!{FIRST, COUNT}(low, high, bits, parity, forcedBit)
        var error = .index!{FIRST, COUNT, INDEXBITS}(mask, deref endpoints, bits, indices)

        // Refit the endpoints to the indices by least squares while the error falls.
        let weights = bc7EncodeWeights(INDEXBITS)
        for _ in 2
        {
            if error == 0
            {
                break
            }

            var aa, ab, bb: f32
            var ax, bx:     Simd.F32x4
            var remaining = cast(u32, mask)
            while remaining
            {
                let texel = Math.trailingZeros(remaining)
                remaining &= remaining - 1
                let b = cast(f32, weights[(deref indices)[texel]]) / 64
                let a = 1 - b
                aa += a * a
                ab += a * b
                bb += b * b
                ax += .colors[texel] * a
                bx += .colors[texel] * b
            }

            let determinant = aa * bb - ab * ab
            if Math.abs(determinant) < 1e-6
            {
                break
            }

            for channel in FIRST until FIRST + COUNT
            {
                low[channel]  = Math.clamp((ax[channel] * bb - bx[channel] * ab) / determinant, 0, 255)
                high[channel] = Math.clamp((bx[channel] * aa - ax[channel] * ab) / determinant, 0, 255)
            }

            // The same quantized endpoints give exactly the same palette and indices.
            let refit = quantize!{FIRST, COUNT}(low, high, bits, parity, forcedBit)
            if refit == deref endpoints
            {
                break
            }

            var refitIndex = deref indices
            let refitError = .index!{FIRST, COUNT, INDEXBITS}(mask, refit, bits, ref refitIndex)
            if refitError >= error
            {
                break
            }

            error           = refitError
            deref endpoints = refit
            deref indices   = refitIndex
        }

        return error
    }

    // Splits the texels in two clusters over the first `COUNT` channels and returns the second
    // as a mask: first by the side of their mean along the principal axis, then moved twice to
    // the nearer of the two cluster means.
    mtd const clusterMask!{COUNT: s32}(line: Bc7Line)->u16
    {
        var result = 0_u16
        for texel in 16
        {
            var t = 0_f32
            for channel in COUNT
            {
                t += (cast(f32, .texels[texel * 4 + channel]) - line.mean[channel]) * line.axis[channel]
            }

            if t > 0
            {
                result |= cast(u16, 1 << texel)
            }
        }

        for _ in 2
        {
            var centers: [2, 4] f32
            let second = cast(s32, Math.countOnes(result))
            if second == 0 or second == 16
            {
                break
            }

            for texel in 16
            {
                let cluster = (result >> texel) & 1
                for channel in COUNT
                {
                    centers[cluster, channel] += cast(f32, .texels[texel * 4 + channel])
                }
            }

            for channel in COUNT
            {
                centers[0, channel] /= cast(f32, 16 - second)
                centers[1, channel] /= cast(f32, second)
            }

            var next = 0_u16
            for texel in 16
            {
                var first, other: f32
                for channel in COUNT
                {
                    let value = cast(f32, .texels[texel * 4 + channel])
                    first += (value - centers[0, channel]) * (value - centers[0, channel])
                    other += (value - centers[1, channel]) * (value - centers[1, channel])
                }

                if other < first
                {
                    next |= cast(u16, 1 << texel)
                }
            }

            if next == result
            {
                break
            }

            result = next
        }

        return result
    }

    // Returns the mean of the texels of `mask` over channels `FIRST` to `FIRST + COUNT`, the
    // principal axis of their spread, by power iteration on their covariance from the row of the
    // widest channel, and their variance off that axis.
    mtd const line!{FIRST: s32, COUNT: s32}(mask: u16)->Bc7Line
    {
        var result: #returntype
        let texelCount = cast(f32, Math.countOnes(mask))
        var sum:    Simd.F32x4
        var remaining  = cast(u32, mask)
        while remaining
        {
            sum       += .colors[Math.trailingZeros(remaining)]
            remaining &= remaining - 1
        }

        let mean = sum / texelCount
        for channel in FIRST until FIRST + COUNT
        {
            result.mean[channel] = mean[channel]
        }

        // Each column holds the covariance of one channel with all four RGBA channels.
        var covariance: [4] Simd.F32x4
        remaining = cast(u32, mask)
        while remaining
        {
            let centered = .colors[Math.trailingZeros(remaining)] - mean
            remaining &= remaining - 1
            for column in FIRST until FIRST + COUNT
            {
                covariance[column] += centered * centered[column]
            }
        }

        var trace  = 0_f32
        var widest = FIRST
        for channel in FIRST until FIRST + COUNT
        {
            trace += covariance[channel][channel]
            if covariance[channel][channel] > covariance[widest][widest]
            {
                widest = channel
            }
        }

        // Apply the covariance by columns so all four rows advance in parallel.
        var axis    = covariance[widest]
        var largest = 0_f32
        for _ in 4
        {
            var next: Simd.F32x4
            for column in FIRST until FIRST + COUNT
            {
                next += covariance[column] * axis[column]
            }

            var lengthSquared, dot, size: f32
            for channel in FIRST until FIRST + COUNT
            {
                lengthSquared += axis[channel] * axis[channel]
                dot  += axis[channel] * next[channel]
                size = Math.max(size, Math.abs(next[channel]))
            }

            if size <= 0
            {
                break
            }

            largest = dot / lengthSquared
            axis    = next / size
        }

        for channel in FIRST until FIRST + COUNT
        {
            result.axis[channel] = axis[channel]
        }

        result.variance = Math.max(trace - largest, 0)
        return result
    }

    // Shortlists partitions by their distance from the clustering, then chooses the partition
    // whose two lines have the least residual variance.
    mtd const bestPartition!{COUNT: s32}(line: Bc7Line)->Bc7Partition
    {
        let shortlist = closestPartitions(.clusterMask!{COUNT}(line))
        var result: #returntype
        var bestError = Swag.F32.Max
        for partition in shortlist
        {
            let second = Bc7PartitionMasks[partition]
            let first  = .line!{0, COUNT}(~second)

            // Variances are nonnegative and equal scores keep the earlier partition.
            if first.variance >= bestError
            {
                continue
            }

            let other = .line!{0, COUNT}(second)
            let error = first.variance + other.variance
            if error < bestError
            {
                bestError = error
                result    = {index: partition, lines: [first, other]}
                if error == 0
                {
                    break
                }
            }
        }

        return result
    }

    // Fits the block in a two-subset mode on `partition`, over channels zero to `COUNT`.
    mtd const fitPartition!{COUNT: s32, INDEXBITS: s32}(mode: s32, partition: Bc7Partition, bits: s32, parity: Bc7Parity)->Bc7Candidate
    {
        var result: #returntype
        result.mode      = mode
        result.partition = partition.index
        let second         = Bc7PartitionMasks[partition.index]
        let masks: [2] u16 = [~second, second]
        result.error = 0
        for subset in 2
        {
            result.error += .fit!{0, COUNT, INDEXBITS}(masks[subset], partition.lines[subset], bits, parity, -1, ref result.subsets[subset], ref result.indices)
            fixAnchor(ref result.subsets[subset], ref result.indices, masks[subset], bc7Anchor(partition.index, subset), INDEXBITS)
        }

        return result
    }

    // Fits the block in mode 5: a line of colors and a separate line of alpha, each with
    // two-bit indices.
    mtd const fitSeparateAlpha()->Bc7Candidate
    {
        var result: #returntype
        result.mode = 5
        var alpha: Bc7Endpoints
        result.error = .fit!{0, 3, 2}(0xFFFF, .line!{0, 3}(0xFFFF), 7, .None, -1, ref result.subsets[0], ref result.indices)
        result.error += .fit!{3, 1, 2}(0xFFFF, .line!{3, 1}(0xFFFF), 8, .None, -1, ref alpha, ref result.alphaIndices)
        fixAnchor(ref result.subsets[0], ref result.indices, 0xFFFF, 0, 2)
        fixAnchor(ref alpha, ref result.alphaIndices, 0xFFFF, 0, 2)
        result.subsets[0].low[3]  = alpha.low[3]
        result.subsets[0].high[3] = alpha.high[3]
        return result
    }

    // Mirrors the line of a subset when the index of its anchor texel would need its high bit,
    // which the format does not store.
    func fixAnchor(endpoints: *Bc7Endpoints, indices: *[16] s32, mask: u16, anchor, indexBits: s32)
    {
        let top = (1 << indexBits) - 1
        if (deref indices)[anchor] <= top >> 1
        {
            return
        }

        swap(ref endpoints.low, ref endpoints.high)
        swap(ref endpoints.lowBit, ref endpoints.highBit)
        for texel in 16 where (mask >> texel) & 1
        {
            (deref indices)[texel] = top - (deref indices)[texel]
        }
    }
}

// Packs a uniform block as mode 6 with identical endpoints and zero indices.
func writeUniformBc7(color: u32, target: [..] u8)
{
    let alpha  = color >> 24
    var parity = 0_u64
    if alpha == 255 or (alpha != 0 and Math.countOnes(color & 0x0101_0101) > 2)
    {
        parity = 1
    }

    var bits: [2] u64 = [64 | (parity << 63), parity]
    for channel in 4
    {
        let value = cast(s32, (color >> (channel * 8)) & 255)
        let code  = cast(u64, Math.max(value - cast(s32, parity), 0) >> 1)
        bits[0] |= (code | (code << 7)) << (7 + channel * 14)
    }

    Slice.storeAt(target, 0, bits)
}

// Fits one BC7 block to sixteen RGBA8 texels, given as packed words with red lowest, in the mode
// of least error among those its content suits, and writes it to `target`.
func encodeBc7Block(pixels: [16] u32, target: [..] u8)
{
    let first   = pixels[0]
    var uniform = true
    for pixel in pixels[1 to] where pixel != first
    {
        uniform = false
        break
    }

    if uniform
    {
        writeUniformBc7(first, target)
        return
    }

    var block:  Bc7Block
    var alphas: u32
    for texel in 16
    {
        var color: [4] f32
        for channel in 4
        {
            let code = cast(s32, (pixels[texel] >> (channel * 8)) & 0xFF)
            block.texels[texel * 4 + channel] = code
            color[channel] = cast(f32, code)
        }

        block.colors[texel] = cast(Simd.F32x4, color)
        switch block.texels[texel * 4 + 3]
        {
        case 255: alphas |= 2
        case 0:   alphas |= 1
        default:  alphas |= 4
        }
    }

    // In mode 6, an opaque block keeps alpha 255 and a transparent one alpha 0 exactly: the
    // parity bit of both endpoints is the low bit of that alpha.
    let opaque    = alphas == 2
    let forcedBit = opaque ? 1 : (alphas == 1 ? 0 : -1)
    let line      = block.line!{0, 4}(0xFFFF)
    var best: Bc7Candidate
    best.mode  = 6
    best.error = block.fit!{0, 4, 4}(0xFFFF, line, 7, .Unique, forcedBit, ref best.subsets[0], ref best.indices)
    Bc7Block.fixAnchor(ref best.subsets[0], ref best.indices, 0xFFFF, 0, 4)

    if best.error > Bc7GoodError and alphas != 1
    {
        if opaque
        {
            let partition  = block.bestPartition!{3}(line)
            let threeSteps = block.fitPartition!{3, 2}(3, partition, 7, .Unique)
            if threeSteps.error < best.error
            {
                best = threeSteps
            }

            let eightSteps = block.fitPartition!{3, 3}(1, partition, 6, .Shared)
            if eightSteps.error < best.error
            {
                best = eightSteps
            }
        }
        else
        {
            let separate = block.fitSeparateAlpha()
            if separate.error < best.error
            {
                best = separate
            }

            let partition = block.bestPartition!{4}(line)
            let twoLines  = block.fitPartition!{4, 2}(7, partition, 5, .Unique)
            if twoLines.error < best.error
            {
                best = twoLines
            }
        }
    }

    writeBc7Block(best, target)
}

// Mode 6 has a fixed layout. Its parity bits straddle the word boundary,
// and the short first index puts all remaining indices on nibble boundaries.
private func writeMode6(block: Bc7Candidate, target: [..] u8)
{
    let endpoints     = ref block.subsets[0]
    var bits: [2] u64 = [64 | (cast(u64, endpoints.lowBit) << 63), cast(u64, endpoints.highBit)]
    for channel in 4
    {
        let pair = endpoints.low[channel] | (endpoints.high[channel] << 7)
        bits[0] |= cast(u64, pair) << (7 + channel * 14)
    }

    bits[1] |= cast(u64, block.indices[0]) << 1
    for texel in 1 until 16
    {
        bits[1] |= cast(u64, block.indices[texel]) << (texel * 4)
    }

    Slice.storeAt(target, 0, bits)
}

// Packs a block in its mode: the mode bits, the partition or the rotation, the endpoints channel
// by channel, the parity bits, then the indices, one bit shorter at each anchor texel.
func writeBc7Block(block: Bc7Candidate, target: [..] u8)
{
    var bits: [2] u64
    var position = 0_u32

    #[Swag.Inline]
    func put(bits: *[2] u64, position: *u32, value: s32, count: s32)
    {
        let word  = (deref position) >> 6
        let shift = (deref position) & 63
        let width = cast(u32, count)
        (deref bits)[word] |= cast(u64, value) << shift
        if shift + width > 64
        {
            (deref bits)[word + 1] |= cast(u64, value) >> (64 - shift)
        }

        deref position += width
    }

    var subsets   = 1
    var colorBits = 7
    var alphaBits = 0
    var indexBits = 2
    var parity    = Bc7Parity.Unique
    switch block.mode
    {
    case 1:
        subsets   = 2
        colorBits = 6
        indexBits = 3
        parity    = .Shared

    case 3:
        subsets = 2

    case 5:
        alphaBits = 8
        parity    = .None

    case 6:
        writeMode6(block, target)
        return

    case 7:
        subsets   = 2
        colorBits = 5
        alphaBits = 5
    }

    put(ref bits, ref position, 1 << block.mode, block.mode + 1)
    if subsets == 2
    {
        put(ref bits, ref position, block.partition, 6)
    }
    else if block.mode == 5
    {
        put(ref bits, ref position, 0, 2)
    }

    for channel in (alphaBits ? 4 : 3)
    {
        let width = channel == 3 ? alphaBits : colorBits
        for subset in subsets
        {
            put(ref bits, ref position, block.subsets[subset].low[channel], width)
            put(ref bits, ref position, block.subsets[subset].high[channel], width)
        }
    }

    for subset in subsets
    {
        switch parity
        {
        case .Shared:
            put(ref bits, ref position, block.subsets[subset].lowBit, 1)

        case .Unique:
            put(ref bits, ref position, block.subsets[subset].lowBit, 1)
            put(ref bits, ref position, block.subsets[subset].highBit, 1)

        default:
            break
        }
    }

    let anchor = subsets == 2 ? bc7Anchor(block.partition, 1) : 0
    for texel in 16
    {
        let short = texel == 0 or (subsets == 2 and texel == anchor)
        put(ref bits, ref position, block.indices[texel], short ? indexBits - 1 : indexBits)
    }

    if block.mode == 5
    {
        for texel in 16
        {
            put(ref bits, ref position, block.alphaIndices[texel], texel == 0 ? 1 : 2)
        }
    }

    Slice.storeAt(target, 0, bits)
}
