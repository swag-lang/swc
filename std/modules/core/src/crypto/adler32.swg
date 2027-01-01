#global #[Swag.StrictSafety]

// https://tools.ietf.org/html/rfc1950#section-9
// https://github.com/madler/zlib/blob/master/adler32.c

#global namespace Hash

using Core.Math

#[Swag.Inline]
private func adlerWeights(bytes: Simd.U8x16, weights: Simd.S8x16)->Simd.S32x4
{
    return Simd.mulAddPairs(Simd.mulAddPairs(bytes, weights), Simd.splat(1_s16))
}

private const AdlerWeights16 = cast(Simd.S8x16, [16_s8, 15, 14, 13, 12, 11, 10, 9, 8, 7, 6, 5, 4, 3, 2, 1])

// Adds the 16 bytes of `input`.
#[Swag.Inline]
private func updateAdlerBlock16(input: [..] const u8, byteSum, weightedSum: *u32)
{
    let bytes = Slice.loadAt!{Simd.U8x16}(input)
    deref weightedSum += 16 * deref byteSum + cast(u32, Simd.sum(adlerWeights(bytes, AdlerWeights16)))
    deref byteSum     += Simd.sumWide(bytes)
}

// Adds one or more blocks of 16 bytes.
//
// Reduce the block sums once so the short SIMD path can keep its accumulators packed.
private func updateAdlerBlocks16(input: [..] const u8, byteSum, weightedSum: *u32)
{
    let zero     = Simd.splat(0_u8)
    let first    = Slice.loadAt!{Simd.U8x16}(input)
    var sum      = Simd.absoluteDifferences(first, zero)
    var weighted = adlerWeights(first, AdlerWeights16)
    var prefixes = cast(Simd.U64x2, [0_u64, 0])
    var offset   = 16_u64
    while offset < input.count
    {
        let bytes = Slice.loadAt!{Simd.U8x16}(input, offset)
        prefixes += sum
        sum      += Simd.absoluteDifferences(bytes, zero)
        weighted += adlerWeights(bytes, AdlerWeights16)
        offset   += 16
    }

    let count = input.count / 16
    deref weightedSum += 16 * (cast(u32, count) * deref byteSum + cast(u32, Simd.sum(prefixes))) +
                         cast(u32, Simd.sum(weighted))
    deref byteSum += cast(u32, Simd.sum(sum))
}

private alias AdlerWideBytes        = #simd [32] u8
private alias AdlerWideCoefficients = #simd [32] s8
private alias AdlerWidePairs        = #simd [16] s16
private alias AdlerWideSums         = #simd [4] u64
private alias AdlerWideDot          = #simd [8] s32

#[Swag.Inline]
private func adlerWideByteSums(first, second: AdlerWideBytes)->AdlerWideSums
{
    const Zero = cast(AdlerWideBytes, [0_u8, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
                                       0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0])
    return Swag.vecSumAbsDiff(first, Zero) + Swag.vecSumAbsDiff(second, Zero)
}

#[Swag.Inline]
private func adlerWideProducts(first, second: AdlerWideBytes)->AdlerWideDot
{
    const Weights32 = cast(AdlerWideCoefficients, [32_s8, 31, 30, 29, 28, 27, 26, 25, 24, 23, 22, 21, 20, 19, 18, 17,
                                                   16, 15, 14, 13, 12, 11, 10, 9, 8, 7, 6, 5, 4, 3, 2, 1])
    const Weights0 = cast(AdlerWideCoefficients, [0_s8, -1, -2, -3, -4, -5, -6, -7, -8, -9, -10, -11, -12, -13, -14, -15,
                                                  -16, -17, -18, -19, -20, -21, -22, -23, -24, -25, -26, -27, -28, -29, -30, -31])
    const Ones = cast(AdlerWidePairs, [1_s16, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1])

    // Center the weights so each pair sum fits in signed 16 bits.
    let products = Swag.vecMulAddPairsSat(first, Weights32) + Swag.vecMulAddPairsSat(second, Weights0)
    return Swag.vecMulAddPairs(products, Ones)
}

// Adds one or more blocks of 64 bytes.
private func updateAdlerBlocks64(input: [..] const u8, byteSum, weightedSum: *u32)
{
    const ZeroSums = cast(AdlerWideSums, [0_u64, 0, 0, 0])
    let initialFirst  = Slice.loadAt!{AdlerWideBytes}(input)
    let initialSecond = Slice.loadAt!{AdlerWideBytes}(input, 32)
    var sum           = adlerWideByteSums(initialFirst, initialSecond)
    var weighted      = adlerWideProducts(initialFirst, initialSecond)
    var prefixes      = ZeroSums
    var offset        = 64_u64
    let count         = input.count / 64
    for _ in count - 1
    {
        let first  = Slice.loadAt!{AdlerWideBytes}(input, offset)
        let second = Slice.loadAt!{AdlerWideBytes}(input, offset + 32)
        prefixes += sum
        sum      += adlerWideByteSums(first, second)
        weighted += adlerWideProducts(first, second)
        offset   += 64
    }

    let blockBytes    = cast(u32, Swag.vecReduceAdd(sum))
    let blockPrefixes = cast(u32, Swag.vecReduceAdd(prefixes))
    let blockWeights  = Swag.vecReduceAdd(weighted) + cast(s32, 32 * blockBytes)

    deref weightedSum += 64 * (cast(u32, count) * deref byteSum + blockPrefixes) + cast(u32, blockWeights)
    deref byteSum     += blockBytes
}

private alias AdlerDotLanes = #simd [8] s32

// Adds the whole blocks of 64 bytes of `input`.
#[Swag.Inline]
private func updateAdlerDotBlocks(input: [..] const u8, byteSum, weightedSum: *u32)
{
    const Weights: [64] s8 = [64_s8, 63, 62, 61, 60, 59, 58, 57, 56, 55, 54, 53, 52, 51, 50, 49,
                              48, 47, 46, 45, 44, 43, 42, 41, 40, 39, 38, 37, 36, 35, 34, 33,
                              32, 31, 30, 29, 28, 27, 26, 25, 24, 23, 22, 21, 20, 19, 18, 17,
                              16, 15, 14, 13, 12, 11, 10, 9, 8, 7, 6, 5, 4, 3, 2, 1]
    let count = input.count / 64
    var result: [2, 16] u32
    #[Swag.Trusted("The input has this count of blocks of 64 bytes")]
    {
        Swag.vecWeightedByteSums(ref result, input.buffer, ref Weights, count)
    }

    let bytes  = cast #bit(u32, Swag.vecReduceAdd(Slice.loadAt!{AdlerDotLanes}(result[0]) + Slice.loadAt!{AdlerDotLanes}(result[0], 8)))
    let weight = cast #bit(u32, Swag.vecReduceAdd(Slice.loadAt!{AdlerDotLanes}(result[1]) + Slice.loadAt!{AdlerDotLanes}(result[1], 8)))
    deref weightedSum += cast(u32, count) * 64 * deref byteSum + weight
    deref byteSum     += bytes
}

#[Swag.Inline, Swag.Safety(.Overflow, false)]
private func updateAdlerShort(input: [..] const u8, byteSum, weightedSum: *u32)
{
    var sum      = deref byteSum
    var weighted = deref weightedSum
    var offset   = 0_u64
    let count    = input.count
    while count - offset >= 4
    {
        const ByteColumns = 0x00FF_00FF_u32
        const EvenWeights = 0x0004_0002_u32
        const OddWeights  = 0x0003_0001_u32
        const Ones        = 0x0001_0001_u32
        let word = Math.readLittleEndian!{u32}(input, offset)
        let even = word & ByteColumns
        let odd  = (word >> 8) & ByteColumns
        weighted += 4 * sum + ((even * EvenWeights + odd * OddWeights) >> 16)
        sum      += ((even + odd) * Ones) >> 16
        offset   += 4
    }

    for index in offset until count
    {
        sum      += input[index]
        weighted += sum
    }

    deref byteSum     = sum
    deref weightedSum = weighted
}

// Adds fewer bytes than a modulo interval, without reducing the sums.
#[Swag.Inline]
private func updateAdlerTail(input: [..] const u8, byteSum, weightedSum: *u32)
{
    var offset = 0_u64
    while input.count - offset >= 16
    {
        updateAdlerBlock16(input[offset until offset + 16], byteSum, weightedSum)
        offset += 16
    }

    if offset != input.count
    {
        updateAdlerShort(input[offset until], byteSum, weightedSum)
    }
}

// Computes an Adler-32 checksum incrementally.
public struct Adler32
{
    internal currentValue: u32 = 1
}

private impl Adler32
{
    const Modulus   = 65521
    const TileBytes = 512 * 1024_u64
    const MinTiles  = 32_u64

    func mergeTile(previous, tile: u32)->u32
    {
        // Tile checksums start from the Adler identity A = 1.
        const TileLength = cast(u32, TileBytes % Modulus)
        let prefixSum   = ((previous & 0xFFFF) + Modulus - 1) % Modulus
        let byteSum     = (prefixSum + (tile & 0xFFFF)) % Modulus
        let weightedSum = ((previous >> 16) + (tile >> 16) + TileLength * prefixSum) % Modulus
        return byteSum | (weightedSum << 16)
    }

    #[Swag.NoInline]
    mtd updateParallel(input: [..] const u8)
    {
        let byteCount = input.count
        var checksum  = .currentValue
        var offset    = 0_u64
        var results: Array!{u32}
        let maxTiles = Hardware.processorShare(cast(u32, MinTiles), 2)
        results.resize(maxTiles)
        let slots = Swag.partsOf(results.toSlice(), 1)
        while byteCount - offset >= TileBytes
        {
            let tiles  = Swag.min((byteCount - offset) / TileBytes, cast(u64, maxTiles))
            let source = input[offset until offset + tiles * TileBytes]
            parallel for |source, const slots| tile in tiles
            {
                var local: Adler32
                local.updateLarge(source[tile * TileBytes until (tile + 1) * TileBytes])
                slots[tile][0] = local.currentValue
            }

            for tile in tiles
            {
                checksum = mergeTile(checksum, results[tile])
            }

            offset += tiles * TileBytes
        }

        .currentValue = checksum
        if offset != byteCount
        {
            .updateLarge(input[offset until])
        }
    }

    #[Swag.NoInline]
    mtd updateMedium(input: [..] const u8)
    {
        let byteCount   = input.count
        var byteSum     = .currentValue & 0xFFFF
        var weightedSum = .currentValue >> 16
        let offset      = byteCount & ~15_u64
        updateAdlerBlocks16(input[until offset], ref byteSum, ref weightedSum)
        if offset != byteCount
        {
            updateAdlerShort(input[offset until], ref byteSum, ref weightedSum)
        }

        .currentValue = (byteSum % Modulus) | ((weightedSum % Modulus) << 16)
    }

    #[Swag.Inline]
    mtd updateAtLeast96(input: [..] const u8)
    {
        let byteCount = input.count
        if byteCount < 128
        {
            .updateMedium(input)
        }
        else
        {
            .updateLarge(input)
        }
    }

    #[Swag.NoInline]
    mtd updateLarge(input: [..] const u8)
    {
        let byteCount = input.count
        if byteCount >= 2048
        {
            if byteCount >= 5 * TileBytes and not Swag.jit() and Swag.workerCount() > 1
            {
                .updateParallel(input)
                return
            }

            if Swag.hasCpuFeature(.WideByteDot)
            {
                .updateLargeDot(input)
                return
            }
        }

        .updateLargeSerial!{false}(input)
    }

    #[Swag.NoInline]
    mtd updateLargeDot(input: [..] const u8)
    {
        .updateLargeSerial!{true}(input)
    }

    #[Swag.Inline]
    mtd updateLargeSerial!{UseDot: bool}(input: [..] const u8)
    {
        let byteCount = input.count

        // Round the worst-case modulo interval down to a whole SIMD block.
        const BlocksPerReduction = 5552 / 64
        var byteSum     = .currentValue & 0xFFFF
        var weightedSum = .currentValue >> 16
        var processed   = 0_u64

        #static if UseDot
        {
            if byteCount >= 64 * 1024_u64
            {
                let residue = cast(u64, input.buffer) & 63
                if residue
                {
                    processed = 64 - residue
                    updateAdlerShort(input[until processed], ref byteSum, ref weightedSum)
                    byteSum     %= Modulus
                    weightedSum %= Modulus
                }
            }
        }

        while byteCount - processed >= 64
        {
            let blocks = Swag.min((byteCount - processed) / 64, BlocksPerReduction)
            let block  = input[processed until processed + blocks * 64]
            #static if UseDot
            {
                updateAdlerDotBlocks(block, ref byteSum, ref weightedSum)
            }
            else
            {
                updateAdlerBlocks64(block, ref byteSum, ref weightedSum)
            }

            processed   += blocks * 64
            byteSum     %= Modulus
            weightedSum %= Modulus
        }

        if processed < byteCount
        {
            updateAdlerTail(input[processed until], ref byteSum, ref weightedSum)
            byteSum     %= Modulus
            weightedSum %= Modulus
        }

        .currentValue = byteSum | (weightedSum << 16)
    }
}

public impl Adler32
{
    // Resets the checksum to its initial Adler-32 value.
    mtd reset()
    {
        Swag.init(me, 1)
    }

    // Includes `buffer` in the running checksum.
    mtd update(buffer: [..] const u8)
    {
        let byteCount = buffer.count
        if not byteCount
        {
            return
        }

        if byteCount >= 96
        {
            .updateAtLeast96(buffer)
            return
        }

        var byteSum     = .currentValue & 0xFFFF
        var weightedSum = .currentValue >> 16
        updateAdlerTail(buffer, ref byteSum, ref weightedSum)
        .currentValue = (byteSum % Modulus) | ((weightedSum % Modulus) << 16)
    }

    // Returns the checksum accumulated since construction or the latest [[reset]].
    mtd value()->u32 => .currentValue

    // Computes the Adler-32 checksum of `buffer` in one operation.
    #[Swag.ConstExpr]
    func compute(buffer: [..] const u8)->u32
    {
        let count = buffer.count
        if count == 0
        {
            return 1
        }

        if count >= 96
        {
            var checksum: Adler32
            checksum.updateAtLeast96(buffer)
            return checksum.value()
        }

        var byteSum     = 1_u32
        var weightedSum = 0_u32
        if count < 16
        {
            updateAdlerShort(buffer, ref byteSum, ref weightedSum)
            return byteSum | (weightedSum << 16)
        }

        updateAdlerTail(buffer, ref byteSum, ref weightedSum)

        // From the initial sums, only the weighted sum can reach the modulus, from 23 bytes on.
        if count > 22
        {
            weightedSum %= Modulus
        }

        return byteSum | (weightedSum << 16)
    }
}
