//! Format: Joint Photographic Experts Group (JPEG) decoder component.
//! Supported: Baseline Huffman-coded scans that hold every component and no restart markers.
//! Role: This file splits one entropy-coded scan between workers.
//
#global namespace Jpg

using Swag, Core

// A lane stores each block as 16-bit words: the DC value relative to the start of the lane, then
// one word for each other coefficient, and a zero. A coefficient word holds the zigzag position in
// its low six bits and the value above them. A value out of that range follows in its own word.
private const PositionBits   = 6
private const PositionMask   = (1 << PositionBits) - 1
private const WideValue      = -512_s32
private const MaxBlockTokens = 2 + 63 * 2

// The state of a lane in front of one MCU.
private struct McuStart
{
    position:   u64     // Bits of the scan before this MCU, without its stuffed bytes.
    token:      u64
    predictors: [MaxComponents] s16
}

// Decodes the codes of one part of a scan.
//
// A lane that starts at an arbitrary byte reads wrong codes at first. Huffman codes then fall back
// into step after a short distance. From the first MCU that starts at the same position as in the
// lane before it, both lanes read the same codes, so the result no longer depends on the guess.
private struct ScanLane
{
    scan:        maybe *const Decoder
    bytes:       maybe [*] const u8     // Scan bytes up to the marker that ends them.
    byteCount:   u64
    offset:      u64     // Next byte. Padding continues past the end of the scan.
    stuffs:      u64     // Stuffed bytes before the next byte.
    bits:        u64
    count:       s32
    predictors:  [MaxComponents] s16
    starts:      Array!{McuStart}
    tokens:      Array!{u16}
    lastInvalid: u64     // Index after the last MCU with an invalid code.
}

private impl ScanLane
{
    #[Swag.Inline]
    mtd const position()->u64 => (.offset - .stuffs) * 8 - cast(u64, .count)

    // Reports whether the last MCU used bits that the scan does not hold.
    mtd const isPastEnd()->bool => .offset > .byteCount and (.offset - .byteCount) * 8 > cast(u64, .count)

    #[Swag.NoInline]
    mtd nextWord()->u32
    {
        let source = unwrap .bytes
        if .offset + 4 <= .byteCount
        {
            let word = deref cast(*const u32, source + .offset)
            let low  = word & 0x7F7F_7F7F_u32
            if ((low + 0x0101_0101_u32) & word & 0x8080_8080_u32) == 0
            {
                .offset += 4
                return Math.bigEndianToNative(word)
            }
        }

        var result: u32
        for _ in 4
        {
            var value = 0xFF_u8
            if .offset < .byteCount
            {
                value = source[.offset]
                if value == 0xFF
                {
                    .offset += 1
                    .stuffs += 1
                }
            }

            .offset += 1
            result  = (result << 8) | value
        }

        return result
    }

    #[Swag.Inline]
    mtd skip(bits: *u64, count: *s32, consumed: s32)
    {
        deref bits  <<= consumed
        deref count -= consumed
        if deref count < 16
        {
            deref bits  |= cast(u64, .nextWord()) << (32 - deref count)
            deref count += 32
        }
    }

    #[Swag.Inline]
    mtd read(bits: *u64, count: *s32, consumed: s32)->u32
    {
        let value = cast(u32, deref bits >> (64 - consumed))
        .skip(bits, count, consumed)
        return value
    }

    #[Swag.NoInline]
    mtd readLongCode(tree: [*] const s32, prefix, prefixBits: s32, bits: *u64, count: *s32)->s32
    {
        .skip(bits, count, prefixBits)
        var value = prefix
        for
        {
            value = tree[~value + (1 - .read(bits, count, 1))]
            if value >= 0
            {
                return value
            }
        }
    }

    // Decodes one MCU after recording its start.
    mtd decodeMcu()
    {
        let scan     = unwrap .scan
        let capacity = .tokens.count + cast(u64, scan.blocksPerMcu) * MaxBlockTokens
        if capacity > .tokens.capacity
        {
            .tokens.reserve(capacity * 2)
        }

        .starts.add({.position(), .tokens.count, .predictors})
        let first  = .tokens.storage()
        var output = first + .tokens.count
        var bits   = .bits
        var count  = .count
        var valid  = true
        for mcuBlock in scan.blocksPerMcu
        {
            let block = ref scan.baselineBlocks[mcuBlock]
            let dc    = unwrap block.dc
            var size  = dc.lookUp[bits >> (64 - HuffLookupBits)]
            if size < 0
            {
                size = .readLongCode(dc.tree, size, HuffLookupBits, ref bits, ref count)
            }
            else
            {
                .skip(ref bits, ref count, size >> 8)
                size &= 255
            }

            let predictor = ref .predictors[scan.mcuOrg[mcuBlock]]
            if size
            {
                let difference = extendSign(.read(ref bits, ref count, size), size)
                deref predictor = cast #wrap(s16, difference + deref predictor)
            }

            output[0] = cast #bit(u16, deref predictor)
            output    += 1

            let ac     = unwrap block.ac
            let lookup = ac.baselineAc.storage()
            var k      = 1
            while k < 64
            {
                let entry = lookup[bits >> (64 - BaselineAcLookupBits)]
                if entry >= 1 << 24
                {
                    .skip(ref bits, ref count, entry >> 24)
                    k += (entry >> 4) & 0x0F
                    if k > 63
                    {
                        valid = false
                        break
                    }

                    let amplitude = (entry << 8) >> 24
                    output[0] = cast #wrap(u16, (amplitude << PositionBits) | k)
                    output    += 1
                    k         += 1
                    continue
                }

                var symbol = entry
                if entry < 0
                {
                    symbol = .readLongCode(ac.tree, entry, BaselineAcLookupBits, ref bits, ref count)
                }
                else
                {
                    .skip(ref bits, ref count, entry >> 8)
                    symbol &= 0xFF
                }

                let run = symbol >> 4
                size = symbol & 0x0F
                if not size
                {
                    if run != 15
                    {
                        break
                    }

                    if k + 15 > 63
                    {
                        valid = false
                        break
                    }

                    k += 16
                    continue
                }

                let amplitude = extendSign(.read(ref bits, ref count, size), size)
                k += run
                if k > 63
                {
                    valid = false
                    break
                }

                if amplitude > WideValue and amplitude < -WideValue
                {
                    output[0] = cast #wrap(u16, (amplitude << PositionBits) | k)
                }
                else
                {
                    output[0] = cast #wrap(u16, (WideValue << PositionBits) | k)
                    output[1] = cast #wrap(u16, amplitude)
                    output    += 1
                }

                output += 1
                k      += 1
            }

            output[0] = 0
            output    += 1
        }

        .bits         = bits
        .count        = count
        .tokens.count = cast(u64, output - first)
        if not valid
        {
            .lastInvalid = .starts.count
        }
    }

    // Decodes up to the position where the next lane starts.
    mtd run(limit, maximumMcus: u64)
    {
        // Common scans hold about one coefficient for every five bits.
        .tokens.reserve((limit - .position()) / 5)
        .bits  = cast(u64, .nextWord()) << 32
        .count = 32
        while .position() < limit and .starts.count <= maximumMcus
        {
            .decodeMcu()
        }
    }

    // Continues to the first MCU that `next` also found. Returns its index there, or its count.
    mtd join(next: *const ScanLane, maximumMcus: u64)->u64
    {
        var index = 0_u64
        while .starts.count <= maximumMcus
        {
            let position = .position()
            while index < next.starts.count and next.starts[index].position < position
            {
                index += 1
            }

            if index == next.starts.count or next.starts[index].position == position
            {
                return index
            }

            .decodeMcu()
        }

        return next.starts.count
    }
}

// The lanes of one scan. Joining them gives the lane and the predictors of every MCU.
internal struct JoinedLanes
{
    lanes:   [ScanLanes] ScanLane
    count:   u64
    firsts:  [ScanLanes] u64         // First MCU of each lane in step with the scan.
    bases:   [ScanLanes + 1] u64     // Scan index of that MCU.
    offsets: [ScanLanes][MaxComponents] s16     // DC predictors in front of each lane.
}

private impl JoinedLanes
{
    // Returns false when a lane never falls into step, or the scan holds an invalid code.
    mtd join(maximumMcus: u64)->bool
    {
        for lane in .count
        {
            let current = ref .lanes[lane]
            var end     = current.starts.count
            if lane + 1 < .count
            {
                let next  = ref .lanes[lane + 1]
                let index = current.join(next, maximumMcus)
                if index >= next.starts.count
                {
                    return false
                }

                end = current.starts.count
                .firsts[lane + 1] = index
                for component in MaxComponents
                {
                    let total = current.predictors[component] + #wrap .offsets[lane][component]
                    .offsets[lane + 1][component] = total - #wrap next.starts[index].predictors[component]
                }
            }
            else if current.isPastEnd()
            {
                // Padding bits after the last MCU can look like the start of another one.
                end -= 1
            }

            if current.lastInvalid > .firsts[lane] or end < .firsts[lane]
            {
                return false
            }

            .bases[lane + 1] = .bases[lane] + end - .firsts[lane]
        }

        return true
    }
}

// Collects the stuffed bytes of a scan and returns its length, or zero when another marker than
// the end of the image follows the entropy-coded data.
private func scanLength(bytes: [..] const u8, stuffed: *Array!{u64})->u64
{
    var offset: u64
    while offset < bytes.count
    {
        let found = Slice.findLinear(bytes[offset to], 0xFF_u8)
        if found == U64.Max or offset + found + 2 > bytes.count
        {
            return 0
        }

        offset += found
        if bytes[offset + 1]
        {
            return bytes[offset + 1] == 0xD9 ? offset : 0
        }

        stuffed.add(offset + 1)
        offset += 2
    }

    return 0
}

// Counts the stuffed bytes in front of the byte `position` of the data without them.
private func stuffedBefore(stuffed: [..] const u64, position: u64)->u64
{
    var first: u64
    var last = stuffed.count
    while first < last
    {
        let middle = (first + last) / 2
        if stuffed[middle] - middle <= position
        {
            first = middle + 1
        }
        else
        {
            last = middle
        }
    }

    return first
}

impl Decoder
{
    // A lane tells the blocks of an MCU apart by their tables. When every block uses the same ones,
    // a lane that starts inside an MCU stays out of step.
    private mtd const hasDistinctBlocks()->bool
    {
        if .blocksPerMcu == 1
        {
            return true
        }

        let first = ref .baselineBlocks[0]
        for index in 1 until .blocksPerMcu
        {
            let block = ref .baselineBlocks[index]
            if block.dc != first.dc or block.ac != first.ac
            {
                return true
            }
        }

        return false
    }

    // Decodes the codes of a scan without restart markers in several lanes.
    //
    // Returns false for an irregular scan: the serial decoder then reports its errors.
    mtd decodeLanes(joined: *JoinedLanes, file: [..] const u8, laneCount: u64)->bool fail
        where joined.lanes keeps file
        where joined.lanes keeps me
        where ends joined.lanes
    {
        // Shorter lanes spend too much of their data on falling into step.
        const MinLaneBytes = 4096
        if .entropyStart < 0 or not .hasDistinctBlocks()
        {
            return false
        }

        var stuffed: Array!{u64}
        let scan      = file[cast(u64, .entropyStart) to]
        let byteCount = scanLength(scan, ref stuffed)
        if byteCount < MinLaneBytes * laneCount
        {
            return false
        }

        let mcus      = cast(u64, .mcusPerRow) * cast(u64, .mcusPerCol)
        let dataBytes = byteCount - stuffed.count
        joined.count = laneCount
        for index in laneCount
        {
            let origin = index * dataBytes / laneCount
            with joined.lanes[index]
            {
                .scan      = me
                .bytes     = scan.buffer
                .byteCount = byteCount
                .stuffs    = stuffedBefore(stuffed.toSlice(), origin)
                .offset    = origin + .stuffs
            }
        }

        var group: Swag.TaskGroup
        for index in 1 until laneCount
        {
            let lane  = ref joined.lanes[index]
            let limit = (index + 1) * dataBytes / laneCount * 8
            group.spawn(func|lane, limit, mcus|() { lane.run(limit, mcus) })
        }

        joined.lanes[0].run(dataBytes / laneCount * 8, mcus)
        try group.join()
        try checkDecodeCancellation()
        return joined.join(mcus) and joined.bases[laneCount] >= mcus
    }

    // Reconstructs one MCU row from the words that the lanes stored.
    mtd renderLaneRow(joined: *const JoinedLanes, source: *const Decoder)
    {
        var mcu    = cast(u64, .laneMcuRow) * cast(u64, .mcusPerRow)
        let rowEnd = mcu + cast(u64, .mcusPerRow)
        .laneMcuRow += 1

        var coefficients: [64] s16
        let p      = cast([*] s16, ref coefficients[0])
        var sample = .safeSampleBuf()
        var lane   = 0_u64
        while mcu < rowEnd
        {
            while mcu >= joined.bases[lane + 1]
            {
                lane += 1
            }

            let offsets = joined.offsets[lane]
            let current = ref joined.lanes[lane]
            let start   = current.starts[joined.firsts[lane] + mcu - joined.bases[lane]].token
            let last    = Math.min(rowEnd, joined.bases[lane + 1])
            var input   = cast([*] const u16, current.tokens.storage()) + start
            for _ in last - mcu
            {
                for mcuBlock in .blocksPerMcu
                {
                    let weights = unwrap source.baselineBlocks[mcuBlock].quant
                    let dc      = cast #bit(s16, input[0]) + #wrap offsets[source.mcuOrg[mcuBlock]]
                    p[0]  = dc * #wrap weights[0]
                    input += 1

                    var ac       = 0_s16
                    var position = 0
                    while input[0]
                    {
                        let word = cast #bit(s16, input[0])
                        position = word & PositionMask
                        var amplitude = word >> PositionBits
                        input += 1
                        if amplitude == WideValue
                        {
                            amplitude = cast #bit(s16, input[0])
                            input     += 1
                        }

                        let value = amplitude * #wrap weights[position]
                        p[ZigzagToTransposed[position]] = value
                        ac |= value
                    }

                    input += 1
                    if ac
                    {
                        // The first ten zigzag positions lie in the low-frequency 4x4 corner.
                        if position < 10
                        {
                            idctFull!{true}(p, sample)
                        }
                        else
                        {
                            idctFull!{false}(p, sample)
                        }

                        Memory.clear(p, 64_u64 * #sizeof(s16))
                    }
                    else
                    {
                        idctFlat(p[0], sample)
                    }

                    sample += 64
                }
            }

            mcu = last
        }
    }
}
