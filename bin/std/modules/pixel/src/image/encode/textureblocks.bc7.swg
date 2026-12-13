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
// principal axis; only the best `Bc7PartitionTries` are fitted.
//
// A line starts along the principal axis of its texels, its ends at their extreme projections;
// least squares then refit the endpoints to the chosen indices while that lowers the error.

#global namespace TextureBlocks

using Core, Core.Math

// Interpolation weights of two-, three- and four-bit indices, out of 64.
const Bc7EncodeWeights2: [4] s32  = [0, 21, 43, 64]
const Bc7EncodeWeights3: [8] s32  = [0, 9, 18, 27, 37, 46, 55, 64]
const Bc7EncodeWeights4: [16] s32 = [0, 4, 9, 13, 17, 21, 26, 30, 34, 38, 43, 47, 51, 55, 60, 64]

// Squared error over a block, summed over its sixteen texels and four channels, below which the
// mode 6 fit is kept without trying another mode: under one and a half codes of error per
// channel, where the other modes rarely do better.
const Bc7GoodError = 16 * 4 * 2

// Partitions fitted in each two-subset mode, the best ranked first.
const Bc7PartitionTries = 1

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
func bc7EncodeWeights(bits: s32)->[*] const s32
{
    switch bits
    {
    case 2:  return Bc7EncodeWeights2.buffer
    case 3:  return Bc7EncodeWeights3.buffer
    default: return Bc7EncodeWeights4.buffer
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

// Quantizes the channels `FIRST` to `FIRST + COUNT` of `value` to codes of `bits` bits with
// parity bit `bit` (none when negative), each code the one that decodes closest; returns the
// squared distance of the decoded endpoint.
func quantizeBc7Channels!{FIRST: s32, COUNT: s32}(value: [4] f32, bits, bit: s32, codes: *[4] s32)->f32
{
    let top      = (1 << bits) - 1
    let steps    = cast(f32, (1 << (bit >= 0 ? bits + 1 : bits)) - 1)
    var distance = 0_f32
    for channel in FIRST until FIRST + COUNT
    {
        // The rounded estimate is within one code of the closest.
        let scaled = value[channel] * steps / 255
        let guess  = cast(s32, Math.round(bit >= 0 ? (scaled - cast(f32, bit)) / 2 : scaled))
        var best   = Swag.F32.Max
        for code in Math.max(guess - 1, 0) to Math.min(guess + 1, top)
        {
            let delta = cast(f32, expandBc7Code(code, bits, bit)) - value[channel]
            if delta * delta < best
            {
                best = delta * delta
                (deref codes)[channel] = code
            }
        }

        distance += best
    }

    return distance
}

// The texels of one block and the fits of its subsets.
struct Bc7Block
{
    texels: [64] s32     // RGBA channels of the sixteen texels, red first.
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
        var low, high: [4] s32
        for channel in FIRST until FIRST + COUNT
        {
            low[channel]  = expandBc7Code(endpoints.low[channel], bits, endpoints.lowBit)
            high[channel] = expandBc7Code(endpoints.high[channel], bits, endpoints.highBit)
        }

        let weights = bc7EncodeWeights(INDEXBITS)
        let steps   = (1 << INDEXBITS)
        var palette: [64] s32
        for index in steps
        {
            let weight = weights[index]
            for channel in FIRST until FIRST + COUNT
            {
                palette[index * 4 + channel] = ((64 - weight) * low[channel] + weight * high[channel] + 32) >> 6
            }
        }

        var direction: [4] s32
        var length = 0
        for channel in FIRST until FIRST + COUNT
        {
            direction[channel] = high[channel] - low[channel]
            length += direction[channel] * direction[channel]
        }

        var error = 0
        for texel in 16 where (mask >> texel) & 1
        {
            // Sixteen steps: the projection on the line gives the nearest index within one, and
            // its neighbours decide. Fewer steps are all tried.
            var lowestIndex  = 0
            var highestIndex = steps - 1
            if INDEXBITS == 4
            {
                var guess = 0
                if length
                {
                    var dot = 0
                    for channel in FIRST until FIRST + COUNT
                    {
                        dot += (.texels[texel * 4 + channel] - low[channel]) * direction[channel]
                    }

                    guess = Math.clamp(cast(s32, Math.round(cast(f32, dot) * 15 / cast(f32, length))), 0, 15)
                }

                lowestIndex  = Math.max(guess - 1, 0)
                highestIndex = Math.min(guess + 1, 15)
            }

            var bestIndex = lowestIndex
            var bestError = Swag.S32.Max
            for index in lowestIndex to highestIndex
            {
                var distance = 0
                for channel in FIRST until FIRST + COUNT
                {
                    let delta = palette[index * 4 + channel] - .texels[texel * 4 + channel]
                    distance += delta * delta
                }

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

    // Fits one line of colors to the texels of `mask` over channels `FIRST` to `FIRST + COUNT`,
    // with endpoints of `bits` bits and parity bits as `parity` stores them, and indices of
    // `INDEXBITS` bits; writes its endpoints and the indices of its texels, and returns its error.
    mtd const fit!{FIRST: s32, COUNT: s32, INDEXBITS: s32}(mask: u16, bits: s32, parity: Bc7Parity, forcedBit: s32, endpoints: *Bc7Endpoints, indices: *[16] s32)->s32
    {
        // The ends of the line are the extreme projections of the texels on the axis.
        let line = .line!{FIRST, COUNT}(mask)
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
        for 2
        {
            if error == 0
            {
                break
            }

            var aa, ab, bb: f32
            var ax, bx:     [4] f32
            for texel in 16 where (mask >> texel) & 1
            {
                let b = cast(f32, weights[(deref indices)[texel]]) / 64
                let a = 1 - b
                aa += a * a
                ab += a * b
                bb += b * b
                for channel in FIRST until FIRST + COUNT
                {
                    let value = cast(f32, .texels[texel * 4 + channel])
                    ax[channel] += a * value
                    bx[channel] += b * value
                }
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

            var refit      = quantize!{FIRST, COUNT}(low, high, bits, parity, forcedBit)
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
    mtd const clusterMask!{COUNT: s32}()->u16
    {
        let line   = .line!{0, COUNT}(0xFFFF)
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

        for 2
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
        for texel in 16 where (mask >> texel) & 1
        {
            for channel in FIRST until FIRST + COUNT
            {
                result.mean[channel] += cast(f32, .texels[texel * 4 + channel])
            }
        }

        for channel in FIRST until FIRST + COUNT
        {
            result.mean[channel] /= texelCount
        }

        var covariance: [16] f32
        for texel in 16 where (mask >> texel) & 1
        {
            for row in FIRST until FIRST + COUNT
            {
                let centered = cast(f32, .texels[texel * 4 + row]) - result.mean[row]
                for column in FIRST until FIRST + COUNT
                {
                    covariance[row * 4 + column] += centered * (cast(f32, .texels[texel * 4 + column]) - result.mean[column])
                }
            }
        }

        var trace  = 0_f32
        var widest = FIRST
        for channel in FIRST until FIRST + COUNT
        {
            trace += covariance[channel * 5]
            if covariance[channel * 5] > covariance[widest * 5]
            {
                widest = channel
            }
        }

        for channel in FIRST until FIRST + COUNT
        {
            result.axis[channel] = covariance[widest * 4 + channel]
        }

        // The Rayleigh quotient of the axis approaches the largest eigenvalue; each next axis is
        // scaled to keep the sums small.
        var largest = 0_f32
        for 4
        {
            var next: [4] f32
            var lengthSquared, dot, size: f32
            for row in FIRST until FIRST + COUNT
            {
                for column in FIRST until FIRST + COUNT
                {
                    next[row] += covariance[row * 4 + column] * result.axis[column]
                }

                lengthSquared += result.axis[row] * result.axis[row]
                dot  += result.axis[row] * next[row]
                size = Math.max(size, Math.abs(next[row]))
            }

            if size <= 0
            {
                break
            }

            largest = dot / lengthSquared
            for channel in FIRST until FIRST + COUNT
            {
                result.axis[channel] = next[channel] / size
            }
        }

        result.variance = Math.max(trace - largest, 0)
        return result
    }

    // Ranks the two-subset partitions over the first `COUNT` channels and returns the
    // `Bc7PartitionTries` best: those that place the fewest texels in another cluster than
    // [[clusterMask]] are shortlisted, then ordered by the error of the best line through each
    // of their subsets.
    mtd const rankPartitions!{COUNT: s32}()->[Bc7PartitionTries] s32
    {
        const Shortlist = 8
        let clusters = .clusterMask!{COUNT}()
        var shortlist: [Shortlist] s32
        var misses:    [Shortlist] u32
        for slot in Shortlist
        {
            misses[slot] = Swag.U32.Max
        }

        for partition in 64
        {
            // Either cluster may be the second subset.
            let differ = cast(u32, Math.countOnes(clusters ^ Bc7PartitionMasks[partition]))
            let miss   = Math.min(differ, 16 - differ)

            // Insert it among the shortlist, which stays sorted.
            var slot = Shortlist
            while slot > 0 and miss < misses[slot - 1]
            {
                if slot < Shortlist
                {
                    misses[slot]    = misses[slot - 1]
                    shortlist[slot] = shortlist[slot - 1]
                }

                slot -= 1
            }

            if slot < Shortlist
            {
                misses[slot]    = miss
                shortlist[slot] = partition
            }
        }

        var result: [Bc7PartitionTries] s32
        var errors: [Bc7PartitionTries] f32
        for slot in Bc7PartitionTries
        {
            errors[slot] = Swag.F32.Max
        }

        for partition in shortlist
        {
            let second = Bc7PartitionMasks[partition]
            let error  = .line!{0, COUNT}(~second).variance + .line!{0, COUNT}(second).variance
            var slot   = Bc7PartitionTries
            while slot > 0 and error < errors[slot - 1]
            {
                if slot < Bc7PartitionTries
                {
                    errors[slot] = errors[slot - 1]
                    result[slot] = result[slot - 1]
                }

                slot -= 1
            }

            if slot < Bc7PartitionTries
            {
                errors[slot] = error
                result[slot] = partition
            }
        }

        return result
    }

    // Fits the block in a two-subset mode on `partition`, over channels zero to `COUNT`.
    mtd const fitPartition!{COUNT: s32, INDEXBITS: s32}(mode, partition, bits: s32, parity: Bc7Parity)->Bc7Candidate
    {
        var result: #returntype
        result.mode      = mode
        result.partition = partition
        let second         = Bc7PartitionMasks[partition]
        let masks: [2] u16 = [~second, second]
        result.error = 0
        for subset in 2
        {
            result.error += .fit!{0, COUNT, INDEXBITS}(masks[subset], bits, parity, -1, ref result.subsets[subset], ref result.indices)
            fixAnchor(ref result.subsets[subset], ref result.indices, masks[subset], bc7Anchor(partition, subset), INDEXBITS)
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
        result.error = .fit!{0, 3, 2}(0xFFFF, 7, .None, -1, ref result.subsets[0], ref result.indices)
        result.error += .fit!{3, 1, 2}(0xFFFF, 8, .None, -1, ref alpha, ref result.alphaIndices)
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

// Fits one BC7 block to sixteen RGBA8 texels, given as packed words with red lowest, in the mode
// of least error among those its content suits, and writes it to `target`.
func encodeBc7Block(pixels: [16] u32, target: [*] u8)
{
    var block:  Bc7Block
    var alphas: u32
    for texel in 16
    {
        for channel in 4
        {
            block.texels[texel * 4 + channel] = cast(s32, (pixels[texel] >> (channel * 8)) & 0xFF)
        }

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
    var best: Bc7Candidate
    best.mode  = 6
    best.error = block.fit!{0, 4, 4}(0xFFFF, 7, .Unique, forcedBit, ref best.subsets[0], ref best.indices)
    Bc7Block.fixAnchor(ref best.subsets[0], ref best.indices, 0xFFFF, 0, 4)

    if best.error > Bc7GoodError and alphas != 1
    {
        if opaque
        {
            for partition in block.rankPartitions!{3}()
            {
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
        }
        else
        {
            let separate = block.fitSeparateAlpha()
            if separate.error < best.error
            {
                best = separate
            }

            for partition in block.rankPartitions!{4}()
            {
                let twoLines = block.fitPartition!{4, 2}(7, partition, 5, .Unique)
                if twoLines.error < best.error
                {
                    best = twoLines
                }
            }
        }
    }

    writeBc7Block(best, target)
}

// Packs a block in its mode: the mode bits, the partition or the rotation, the endpoints channel
// by channel, the parity bits, then the indices, one bit shorter at each anchor texel.
func writeBc7Block(block: Bc7Candidate, target: [*] u8)
{
    var bits: [2] u64
    var position = 0_u32

    #[Swag.Inline]
    func put(bits: *[2] u64, position: *u32, value: s32, count: s32)
    {
        for bit in count
        {
            let at = deref position + cast(u32, bit)
            (deref bits)[at >> 6] |= ((cast(u64, value) >> bit) & 1) << (at & 63)
        }

        deref position += cast(u32, count)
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
        alphaBits = 7
        indexBits = 4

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

    for byte in 8
    {
        target[byte]     = cast(u8, (bits[0] >> (byte * 8)) & 0xFF)
        target[byte + 8] = cast(u8, (bits[1] >> (byte * 8)) & 0xFF)
    }
}

// Writes the BC7 blocks of an RGBA8 image into `output`, the first row of blocks at the top of
// the image: [[Pixel.Image]] rows are stored bottom first, so block row zero reads the last rows.
// Texels past the right or bottom edge repeat the last column or row. Runs of `RunBlocks` blocks
// are encoded in parallel.
func encodeBc7(image: *const Image, output: [..] u8)
{
    const RunBlocks = 64_u64
    let width   = cast(u64, image.width)
    let height  = cast(u64, image.height)
    let columns = (width + 3) / 4
    let rows    = (height + 3) / 4
    let stride  = cast(u64, image.rowStride)
    let pixels  = image.pixels.toSlice()
    let count   = columns * rows
    var blocks  = output
    parallel for |pixels, ref blocks, width, height, columns, stride, count| run in (count + RunBlocks - 1) / RunBlocks
    {
        var texels: [16] u32
        for block in run * RunBlocks until Math.min(run * RunBlocks + RunBlocks, count)
        {
            let row    = block / columns
            let column = block % columns
            for y in 4
            {
                let top    = Math.min(row * 4 + y, height - 1)
                let source = cast([*] const u32, pixels.buffer + (height - 1 - top) * stride)
                for x in 4
                {
                    texels[y * 4 + x] = source[Math.min(column * 4 + x, width - 1)]
                }
            }

            encodeBc7Block(texels, blocks.buffer + block * 16)
        }
    }
}
