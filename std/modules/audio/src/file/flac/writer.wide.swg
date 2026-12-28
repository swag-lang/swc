//! Format: Native FLAC streaming writer, blocks of 24-bit samples.
//! Supported: Constant, verbatim, and fixed subframes of orders one through four, with left/side and side/right stereo.
//! Role: This file measures the predictors of a block of samples wider than 16 bits and writes the smallest one.
//
#global #[Swag.StrictSafety]
#global namespace Flac

using Core

private const WideMaxOrder          = 4_u32
private const WideMaxPartitionOrder = 4_u32
private const WideMaxPartitions     = 1_u32 << WideMaxPartitionOrder

// A Rice parameter of four bits stops at 14, and one of five bits at 30: the next value is an escape.
private const WideShortRiceLimit = 14_u32
private const WideRiceLimit      = 30_u32

// Full scale of 24-bit samples.
private const WidePeak = 8_388_608.0_f64

// How the residual of one predictor is written.
private struct WidePlan
{
    order: u32
    partitionOrder: u32
    bits:  u64
}

private func partitionLength(count, partitionOrder, order, part: u32)->u32
    => (count >> partitionOrder) - (part ? 0 : order)

// Returns the parameter that suits `count` folded residuals whose sum is `total`.
private func wideRiceParameter(total: u64, count: u32)->u32
{
    let mean = total / count
    return mean ? Math.min(63 - cast(u32, Swag.leadingZeros(mean)), WideRiceLimit) : 0
}

// Returns the exact size of `residuals` with the given parameter.
private func wideRiceBits(residuals: [..] const u32, parameter: u32)->u64
{
    var bits = residuals.count * (1 + parameter)
    for residual in residuals
    {
        bits += residual >> parameter
    }

    return bits
}

private impl Writer
{
    // Adds the bytes of 24-bit samples to the checksum of the sound.
    func addWideChecksum!{T}(checksum: *Hash.Md5, samples: [..] const T)
    {
        var bytes: [3 * 1024] u8
        var used = 0_u64
        for sample in samples
        {
            #static if #typeof(T) == f32
            {
                let value = quantizeSample(sample, WidePeak)
            }
            else
            {
                let value = sample
            }

            bytes[used]     = cast(u8, value & 0xFF)
            bytes[used + 1] = cast(u8, (value >> 8) & 0xFF)
            bytes[used + 2] = cast(u8, (value >> 16) & 0xFF)
            used            += 3
            if used == bytes.count
            {
                checksum.update(bytes)
                used = 0
            }
        }

        checksum.update(bytes[until used])
    }

    // Gives `samples` the precision of a 24-bit file.
    func widenSamples!{T}(output: [..] s32, samples: [..] const T)
    {
        for sample, index in samples
        {
            #static if #typeof(T) == s16
            {
                output[index] = cast(s32, sample) << 8
            }
            else
            {
                output[index] = quantizeSample(sample, WidePeak)
            }
        }
    }

    mtd appendWide!{T}(samples: [..] const T) fail
        where ends .frame
        where ends .pending
        where ends .widePending
        where ends .planeScratch
        where ends .residuals
        where ends .widePlanes
        where ends .sink
        where ends any ConcatBuffer
    {
        let blockSamples = cast(u64, WriterBlockFrames) * .channels
        var offset       = 0_u64
        while offset < samples.count
        {
            let used = .widePending.count
            let take = Math.min(blockSamples - used, samples.count - offset)
            .widePending.growResize(used + take)
            let output = .widePending.toSlice()[used until used + take]
            widenSamples(output, samples[offset until offset + take])

            addWideChecksum(ref .checksum, output)
            offset += take
            if .widePending.count == blockSamples
            {
                try .writeBlock()
            }
        }
    }

    // Codes `count` buffered sample frames, without the end of their FLAC frame.
    mtd encodeWideFrame(count: u32)
        where ends .widePlanes
        where ends .residuals
        where ends .frame
    {
        let channelCount = cast(u32, .channels)
        .widePlanes.growResize(cast(u64, count) * (channelCount == 2 ? 3 : channelCount))
        let planes = .widePlanes.toSlice()
        let source = .widePending.toSlice()
        for channel in channelCount
        {
            let plane = planes[channel * count to]
            for index in count
            {
                plane[index] = source[index * channelCount + channel]
            }
        }

        if channelCount != 2
        {
            .beginFrame(count, .channels - 1)
            for channel in channelCount
            {
                .writeWideChannel(planes[channel * count to], count, 24)
            }

            return
        }

        // Any two of the left, right and difference signals give the sound back.
        let right = planes[count to]
        let side  = planes[2 * count to]
        for index in count
        {
            side[index] = planes[index] - right[index]
        }

        let leftCost  = wideActivity(planes, count)
        let rightCost = wideActivity(right, count)
        let sideCost  = wideActivity(side, count)
        if sideCost >= Math.max(leftCost, rightCost)
        {
            .beginFrame(count, 1)
            .writeWideChannel(planes, count, 24)
            .writeWideChannel(right, count, 24)
        }
        else if leftCost <= rightCost
        {
            .beginFrame(count, 8)
            .writeWideChannel(planes, count, 24)
            .writeWideChannel(side, count, 25)
        }
        else
        {
            .beginFrame(count, 9)
            .writeWideChannel(side, count, 25)
            .writeWideChannel(right, count, 24)
        }
    }

    // Sums the second differences of a signal, which follow the size of its subframe.
    func wideActivity(plane: [..] const s32, count: u32)->u64
    {
        if count < 3
        {
            return cast(u64, Math.abs(cast(s64, plane[count - 1])))
        }

        var total = 0_u64
        for index in 2 until count
        {
            total += foldDelta(plane[index] - 2 * plane[index - 1] + plane[index - 2])
        }

        return total
    }

    // Writes one signal of `depth` bits as the smallest subframe. The plane is scratch space after that.
    mtd writeWideChannel(plane: [..] s32, count, depth: u32)
    {
        var used    = 0_u32
        var changes = 0_s32
        for index in count
        {
            used    |= cast #bit(u32, plane[index])
            changes |= plane[index] ^ plane[0]
        }

        if not changes
        {
            .writeBits(0, 8)
            .writeWideSample(plane[0], depth)
            return
        }

        // Zero bits that every sample has at its bottom are counted once.
        let wasted     = cast(u32, Swag.trailingZeros(used))
        let codedDepth = depth - wasted
        let wastedFlag = wasted ? 1_u32 : 0
        if wasted
        {
            for index in count
            {
                plane[index] >>= wasted
            }
        }

        let plan          = .planWideResiduals(plane, count, codedDepth)
        let residuals     = .residuals.toSlice()[(plan.order ? plan.order - 1 : 0) * count to]
        var parameters: [WideMaxPartitions] u32
        var sizes:      [WideMaxPartitions] u64
        var parameterBits = 4_u32
        var bits          = 6_u64 + codedDepth * plan.order
        if plan.order
        {
            var start = 0_u32
            for part in 1_u32 << plan.partitionOrder
            {
                let length = partitionLength(count, plan.partitionOrder, plan.order, part)
                let run    = residuals[start until start + length]
                let choice = chooseWideParameter(run)
                sizes[part]      = choice.bits
                parameters[part] = choice.parameter
                bits             += sizes[part]
                start            += length
                if parameters[part] > WideShortRiceLimit
                {
                    parameterBits = 5
                }
            }

            bits += cast(u64, parameterBits) << plan.partitionOrder
        }

        if not plan.order or bits >= cast(u64, codedDepth) * count
        {
            .writeBits(0x02 | wastedFlag, 8)
            .writeWastedBits(wasted)
            for index in count
            {
                .writeWideSample(plane[index], codedDepth)
            }

            return
        }

        .writeBits((0x10 + 2 * plan.order) | wastedFlag, 8)
        .writeWastedBits(wasted)
        for index in plan.order
        {
            .writeWideSample(plane[index], codedDepth)
        }

        .writeBits(parameterBits - 4, 2)
        .writeBits(plan.partitionOrder, 4)
        var start = 0_u32
        for part in 1_u32 << plan.partitionOrder
        {
            let length = partitionLength(count, plan.partitionOrder, plan.order, part)
            .writeBits(parameters[part], parameterBits)
            .writeRiceRun(residuals[start until start + length], parameters[part], sizes[part])
            start += length
        }
    }

    mtd writeWastedBits(wasted: u32)
    {
        if wasted
        {
            .writeBits(1, wasted)
        }
    }

    mtd writeWideSample(sample: s32, depth: u32) => .writeBits(cast #bit(u32, sample), depth)

    // Fills the residuals of every order, one after the other, and estimates the best way to write one.
    //
    // The estimate uses the sums of the residuals alone. An order of zero means that no predictor applies.
    mtd planWideResiduals(plane: [..] const s32, count, depth: u32)->WidePlan
    {
        .residuals.growResize(cast(u64, count) * WideMaxOrder)
        let finest = Math.min(WideMaxPartitionOrder, cast(u32, Swag.trailingZeros(count)))
        var best: WidePlan
        best.bits = Swag.U64.Max
        for order in 1 to Math.min(WideMaxOrder, count - 1)
        {
            // The first partition also holds the first samples, and needs a residual after them.
            var partitionOrder = finest
            while partitionOrder and (count >> partitionOrder) <= order
            {
                partitionOrder -= 1
            }

            var sums: [WideMaxPartitions] u64
            fillWideResiduals(plane, count, order, partitionOrder, .residuals[(order - 1) * count to], sums)
            while true
            {
                let parts = 1_u32 << partitionOrder
                var bits  = cast(u64, depth) * order + 4 * parts
                for part in parts
                {
                    let length    = partitionLength(count, partitionOrder, order, part)
                    let parameter = wideRiceParameter(sums[part], length)
                    let quotients = sums[part] >> parameter
                    bits += cast(u64, length) * (1 + parameter) + (quotients - Math.min(quotients, length / 2))
                }

                if bits < best.bits
                {
                    best = {order, partitionOrder, bits}
                }

                if not partitionOrder
                {
                    break
                }

                partitionOrder -= 1
                for part in parts / 2
                {
                    sums[part] = sums[2 * part] + sums[2 * part + 1]
                }
            }
        }

        return best
    }

    func fillWideResiduals(plane: [..] const s32, count, order, partitionOrder: u32, output: [..] u32, sums: [..] u64)
    {
        let size = count >> partitionOrder
        for index in order until count
        {
            let difference = plane[index] - plane[index - 1]
            var residual: s32
            switch order
            {
            case 1:  residual = difference
            case 2:  residual = difference - plane[index - 1] + plane[index - 2]
            case 3:  residual = plane[index] - 3 * (plane[index - 1] - plane[index - 2]) - plane[index - 3]
            default: residual = plane[index] - 4 * (plane[index - 1] + plane[index - 3]) + 6 * plane[index - 2] + plane[index - 4]
            }

            let folded = foldDelta(residual)
            output[index - order] = folded
            sums[index / size]    += folded
        }
    }

    // Measures the parameters around the one that the mean suggests.
    func chooseWideParameter(residuals: [..] const u32)->struct {bits: u64, parameter: u32}
    {
        var total = 0_u64
        for residual in residuals
        {
            total += residual
        }

        let middle = wideRiceParameter(total, cast(u32, residuals.count))
        var result: #returntype
        result.bits = Swag.U64.Max
        for parameter in (middle ? middle - 1 : 0) to Math.min(middle + 1, WideRiceLimit)
        {
            let bits = wideRiceBits(residuals, parameter)
            if bits < result.bits
            {
                result = {bits, parameter}
            }
        }

        return result
    }
}
