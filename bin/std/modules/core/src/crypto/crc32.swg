#global namespace Hash

// Computes a CRC-32 checksum incrementally.
public struct Crc32
{
    internal currentValue: u32
}

private impl Crc32
{
    #[Swag.Inline]
    func updateValue(data: const [..] u8?, previous: u32)->u32
    {
        let length = data.count
        if not length
        {
            return previous
        }

        let current = unwrap data.buffer
        let cur     = ~previous

        // Carry-less folding uses whole blocks and folds any partial final block
        // into the running vector. The slicing table handles shorter inputs.
        #static if not BIG_ENDIAN
        {
            if length >= 32 and Swag.hasCpuFeature(.CarrylessMultiply)
            {
                if length < 160
                {
                    return ~foldDirect(cur, current, length)
                }

                if length < 768
                {
                    return ~foldMediumClmul(cur, current, length)
                }

                return ~foldClmul(cur, current, length)
            }
        }

        return updateCrc32Sliced!{0xEDB8_8320}(current, length, cur)
    }

    #[Swag.Inline]
    func(Polynomial: u32) updateCrc32Sliced(bytes: const [*] u8, size: u64, initial: u32)->u32
    {
        const LookupTable = #run buildCrc32Table!{Polynomial}()
        var current = bytes
        var length  = size
        var cur     = initial
        while length >= 8
        {
            let word  = Math.littleEndianToNative(cast(const [*] u64, current)[0])
            let mixed = word ^ cast(u64, cur)
            cur = LookupTable[7, mixed & 0xFF] ^
                  LookupTable[6, (mixed >> 8) & 0xFF] ^
                  LookupTable[5, (mixed >> 16) & 0xFF] ^
                  LookupTable[4, (mixed >> 24) & 0xFF] ^
                  LookupTable[3, (mixed >> 32) & 0xFF] ^
                  LookupTable[2, (mixed >> 40) & 0xFF] ^
                  LookupTable[1, (mixed >> 48) & 0xFF] ^
                  LookupTable[0, mixed >> 56]
            current += 8
            length  -= 8
        }

        if length == 0
        {
            return ~cur
        }

        if length & 4
        {
            let word  = Math.littleEndianToNative(cast(const [*] u32, current)[0])
            let mixed = cur ^ word
            cur = LookupTable[3, mixed & 0xFF] ^
                  LookupTable[2, (mixed >> 8) & 0xFF] ^
                  LookupTable[1, (mixed >> 16) & 0xFF] ^
                  LookupTable[0, mixed >> 24]
            current += 4
        }

        if length & 2
        {
            let word  = Math.littleEndianToNative(cast(const [*] u16, current)[0])
            let mixed = cur ^ cast(u32, word)
            cur     = (cur >> 16) ^ LookupTable[1, mixed & 0xFF] ^ LookupTable[0, (mixed >> 8) & 0xFF]
            current += 2
        }

        if length & 1
        {
            cur = (cur >> 8) ^ LookupTable[0, (cur & 0xFF) ^ current[0]]
        }

        return ~cur
    }

    func(Polynomial: u32) buildCrc32Table()->[8, 256] u32
    {
        var table: #returntype
        for index in 256
        {
            var value = cast(u32, index)
            for 8
            {
                value = value & 1 ? (value >> 1) ^ Polynomial : value >> 1
            }

            table[0, index] = value
        }

        for slice in 1 until 8
        {
            for index in 256
            {
                let previous = table[slice - 1, index]
                table[slice, index] = (previous >> 8) ^ table[0, previous & 0xFF]
            }
        }

        return table
    }
}

private
{
    // Bit-reflected CRC-32 folding constants from "Fast CRC
    // Computation for Generic Polynomials Using PCLMULQDQ Instruction" (V. Gopal,
    // E. Ozturk, et al., 2009), as used by zlib's SSE4.2+PCLMUL path.
    // @LICENCE: Zlib
    // @ORIGIN: Chromium zlib, https://github.com/chromium/chromium/blob/main/third_party/zlib/crc32_simd.c
    // @MODIFIED: Ported to Swag vector intrinsics.
    // @NOTICE: /bin/THIRDPARTY.md#zlib
    const FoldK1K2             = cast(Math.Simd.U64x2, [0x0154442BD4_u64, 0x01C6E41596])
    const FoldK3K4             = cast(Math.Simd.U64x2, [0x01751997D0_u64, 0x00CCAA009E])
    const FoldZero             = cast(Math.Simd.U64x2, [0_u64, 0])
    const CrcPolynomial        = 0x04C1_1DB7_u32
    const CastagnoliPolynomial = 0x1EDC_6F41_u32

    // The full-width Barrett reduction and fractional fold follow libdeflate's technique.
    // @LICENCE: MIT
    // @ORIGIN: libdeflate, https://github.com/ebiggers/libdeflate/blob/v1.26/lib/x86/crc32_pclmul_template.h
    // @MODIFIED: Derive constants and shuffle masks in Swag and use the existing vector API.
    // @NOTICE: /bin/THIRDPARTY.md#libdeflate
    func reflectedBarrettQuotient(polynomial: u32)->u64
    {
        // Divide x^95 by the degree-32 polynomial and reflect the 64-bit quotient.
        var remainder = 1_u32
        var quotient  = 0_u64
        for 95
        {
            let top = remainder >> 31
            remainder = (remainder << 1) ^ (top != 0 ? polynomial : 0_u32)
            quotient  = (quotient << 1) | cast(u64, top)
        }

        return Math.reverse(quotient)
    }

    #[Swag.Inline]
    func(Polynomial: u32 = CrcPolynomial) reduceFolded(value: Math.Simd.U64x2)->u32
    {
        // Fold the portion below x^64 into the upper half. The full-width
        // reflected Barrett reciprocal then removes the quotient in two products.
        const FoldLow        = cast(Math.Simd.U64x2, [0_u64, (#run reflectedFoldPower(96, Polynomial)) >> 31])
        const BarrettFactors = cast(Math.Simd.U64x2, [#run reflectedBarrettQuotient(Polynomial),
                                                      (cast(u64, #run Math.reverse(Polynomial)) << 1) | 1])
        let folded  = Math.Simd.clmulLowHigh(value, FoldLow) ^ Swag.vecAlign(value, FoldZero, 8)
        let removed = Math.Simd.clmulLowLow(folded, BarrettFactors)
        let reduced = folded ^ Math.Simd.clmulLowHigh(removed, BarrettFactors)
        return cast(u32, reduced[1])
    }

    func reflectedFoldPower(bits: u64, polynomial = CrcPolynomial)->u64
    {
        var value = 1_u32
        for bits
        {
            value = value >> 31 ? (value << 1) ^ polynomial : value << 1
        }

        return Math.reverse(cast(u64, value))
    }

    #[Swag.Inline]
    func(Bits: u64, Polynomial: u32 = CrcPolynomial) advanceBlock(value: Math.Simd.U64x2)->Math.Simd.U64x2
    {
        const Powers = cast(Math.Simd.U64x2, [#run reflectedFoldPower(Bits + 63, Polynomial),
                                              #run reflectedFoldPower(Bits - 1, Polynomial)])
        return Math.Simd.clmulLowLow(value, Powers) ^ Math.Simd.clmulHighHigh(value, Powers)
    }

    const ShiftMasks = #run buildShiftMasks()

    func buildShiftMasks()->[48] u8
    {
        var masks: #returntype
        for index in 16
        {
            masks[index]      = 0x80
            masks[16 + index] = cast(u8, index)
            masks[32 + index] = 0x80
        }

        return masks
    }

    #[Swag.Inline]
    func(Polynomial: u32 = CrcPolynomial) finishFold(value: Math.Simd.U64x2, end: const [*] u8, tail: u64)->u32
    {
        if tail == 0
        {
            return reduceFolded!{Polynomial}(value)

            // The last 16 bytes are already in bounds because at least one full
            // block preceded the tail. Keep only the still-unprocessed bytes.
        }

        let leftMask  = Math.Simd.load(ShiftMasks.buffer + tail)
        let rightMask = Math.Simd.load(ShiftMasks.buffer + tail + 16)
        let bytes     = cast #bit(Math.Simd.U8x16, value)
        let left      = cast #bit(Math.Simd.U64x2, Math.Simd.shuffle(bytes, leftMask))
        let right     = Math.Simd.shuffle(bytes, rightMask)
        let newBytes  = Math.Simd.load(end - 16)
        let selectNew = rightMask == Math.Simd.splat(128_u8)
        let block     = cast #bit(Math.Simd.U64x2, Math.Simd.select(selectNew, newBytes, right))
        return reduceFolded!{Polynomial}(advanceBlock!{128, Polynomial}(left) ^ block)
    }

    #[Swag.Inline]
    func(Polynomial: u32 = CrcPolynomial) collapseFourBlocks(first, second, third, fourth: Math.Simd.U64x2)->Math.Simd.U64x2
    {
        let earlier = advanceBlock!{384, Polynomial}(first) ^ advanceBlock!{256, Polynomial}(second)
        let later   = advanceBlock!{128, Polynomial}(third) ^ fourth
        return earlier ^ later
    }

    func buildDirectBlockPowers(polynomial: u32)->[144] Math.Simd.U64x2
    {
        var powers: #returntype
        for distance in 1 until powers.count
        {
            let bits = cast(u64, distance * 8)
            powers[distance] = cast(Math.Simd.U64x2, [reflectedFoldPower(bits + 63, polynomial), reflectedFoldPower(bits - 1, polynomial)])
        }

        return powers
    }

    #[Swag.NoInline]
    func(Polynomial: u32 = CrcPolynomial) foldDirect(crcReg: u32, buffer: const [*] u8, length: u64)->u32
    {
        const Powers = #run buildDirectBlockPowers(Polynomial)
        let seed   = cast(Math.Simd.U64x2, [cast(u64, crcReg), 0_u64])
        let first  = Math.Simd.load(cast(const [*] u64, buffer)) ^ seed
        let second = Math.Simd.load(cast(const [*] u64, buffer + 16))
        if length == 64
        {
            let third  = Math.Simd.load(cast(const [*] u64, buffer + 32))
            let fourth = Math.Simd.load(cast(const [*] u64, buffer + 48))
            return reduceFolded!{Polynomial}(collapseFourBlocks!{Polynomial}(first, second, third, fourth))
        }

        var result   = foldBlock(first, Powers[length - 16], FoldZero)
        var source   = buffer + 16
        var distance = length - 32
        var current  = second
        while distance >= 16
        {
            result   = foldBlock(current, Powers[distance], result)
            source   += 16
            distance -= 16
            current  = Math.Simd.load(cast(const [*] u64, source))
        }

        if distance
        {
            // The final load ends at the input boundary and its mask keeps only new bytes.
            let selectNew = Math.Simd.load(ShiftMasks.buffer + distance + 16) == Math.Simd.splat(128_u8)
            let bytes     = Math.Simd.load(source + distance) & selectNew
            current = foldBlock(current, Powers[distance], cast #bit(Math.Simd.U64x2, bytes))
        }

        return reduceFolded!{Polynomial}(result ^ current)
    }

    #[Swag.Inline]
    func foldBlock(value, powers, next: Math.Simd.U64x2)->Math.Simd.U64x2
        => Math.Simd.clmulLowLow(value, powers) ^ Math.Simd.clmulHighHigh(value, powers) ^ next

    func lanePowers(bits: u64, polynomial: u32)->Math.Simd.U64x2
    {
        // The products advance the low and high halves by different powers.
        return cast(Math.Simd.U64x2, [reflectedFoldPower(bits + 32, polynomial) >> 31,
                                      reflectedFoldPower(bits - 32, polynomial) >> 31])
    }

    #[Swag.Inline]
    func(Polynomial: u32 = CrcPolynomial) collapseEightLanes(words: const [*] u64)->Math.Simd.U64x2
    {
        const NextLane = #run lanePowers(128, Polynomial)
        const NextPair = #run lanePowers(256, Polynomial)
        const NextFour = #run lanePowers(512, Polynomial)
        let first  = foldBlock(Math.Simd.load(words), NextLane, Math.Simd.load(words + 2))
        let second = foldBlock(Math.Simd.load(words + 4), NextLane, Math.Simd.load(words + 6))
        let third  = foldBlock(Math.Simd.load(words + 8), NextLane, Math.Simd.load(words + 10))
        let fourth = foldBlock(Math.Simd.load(words + 12), NextLane, Math.Simd.load(words + 14))
        let low    = foldBlock(first, NextPair, second)
        let high   = foldBlock(third, NextPair, fourth)
        return foldBlock(low, NextFour, high)
    }

    func buildWideLanePowersFor(first, second: u64, polynomial: u32)->Crc32Lanes
    {
        var powers: [4] u64
        for distance, lane in [first, second]
        {
            if distance
            {
                let bits = distance * 8
                powers[2 * lane]     = reflectedFoldPower(bits + 63, polynomial)
                powers[2 * lane + 1] = reflectedFoldPower(bits - 1, polynomial)
            }
        }

        return cast(Crc32Lanes, powers)
    }

    #[Swag.NoInline]
    func foldCastagnoliDoubleClmul(bytes: const [*] u8, length: u64)->u32
        => foldDoubleBlocks!{CastagnoliPolynomial}(Swag.U32.Max, bytes, length)

    #[Swag.Inline]
    func(Polynomial: u32) foldDoubleBlocks(crcReg: u32, bytes: const [*] u8, length: u64)->u32
    {
        const Powers = #run buildWideLanePowersFor(64, 64, Polynomial)
        const Early  = #run buildWideLanePowersFor(48, 32, Polynomial)
        const Late   = #run buildWideLanePowersFor(16, 0, Polynomial)
        let input  = cast(const [*] Crc32Lanes, bytes)
        let seed   = cast(Crc32Lanes, [cast(u64, crcReg), 0_u64, 0, 0])
        var first  = input[0] ^ seed
        var second = input[1]
        var offset = 64_u64
        while length - offset >= 64
        {
            let next = cast(const [*] Crc32Lanes, bytes + offset)
            first  = scaleWideBlock(first, Powers) ^ next[0]
            second = scaleWideBlock(second, Powers) ^ next[1]
            offset += 64
        }

        // Include the last lane directly, without spilling either folding state.
        alias Dwords = #simd [8] u32
        const Zero:  Dwords = [0, 0, 0, 0, 0, 0, 0, 0]
        const Index: Dwords = [4, 5, 6, 7, 8, 9, 10, 11]
        let tail   = Swag.vecShuffle2(cast #bit(Dwords, second), Zero, Index)
        let merged = scaleWideBlock(first, Early) ^ scaleWideBlock(second, Late) ^ cast #bit(Crc32Lanes, tail)
        let halves = cast #bit([2] Math.Simd.U64x2, merged)
        return finishClmul!{Polynomial}(halves[0] ^ halves[1], bytes + offset, length - offset)
    }

    func(Polynomial: u32 = CrcPolynomial) foldWideClmul(crcReg: u32, bytes: const [*] u8, length: u64)->u32
    {
        alias Pair = [4] u64
        const NextEight = #run lanePowers(1024, Polynomial)
        let powers = [NextEight[0], NextEight[1], NextEight[0], NextEight[1]]
        var lanes: [4] Pair
        Memory.copy(cast([*] void, &lanes), cast(const [*] void, bytes), #sizeof(lanes))
        lanes[0, 0] ^= cast(u64, crcReg)

        var offset = 128_u64
        while length - offset >= 128
        {
            let next = bytes + offset
            Swag.vecCarrylessMul2XorPair(&lanes[0], &powers, cast(const *Pair, next), 0x00, 0x11)
            Swag.vecCarrylessMul2XorPair(&lanes[1], &powers, cast(const *Pair, next + 32), 0x00, 0x11)
            Swag.vecCarrylessMul2XorPair(&lanes[2], &powers, cast(const *Pair, next + 64), 0x00, 0x11)
            Swag.vecCarrylessMul2XorPair(&lanes[3], &powers, cast(const *Pair, next + 96), 0x00, 0x11)
            offset += 128
        }

        let value = collapseEightLanes!{Polynomial}(cast(const [*] u64, &lanes))
        return finishClmul!{Polynomial}(value, bytes + offset, length - offset)
    }

    alias FoldQuad = [8] u64

    #[Swag.Align(64)]
    struct FoldQuadState
    {
        lanes:   [4] FoldQuad
        factors: FoldQuad
    }

    // Treat the existing state as the first lane, followed by at least three
    // complete input blocks. Advance four lanes before collapsing them.
    #[Swag.NoInline]
    func(Polynomial: u32 = CrcPolynomial) foldTailGroups(block: Math.Simd.U64x2, bytes: const [*] u8, length: u64)->Math.Simd.U64x2
    {
        const Powers = cast(Math.Simd.U64x2, [(#run reflectedFoldPower(544, Polynomial)) >> 31,
                                              (#run reflectedFoldPower(480, Polynomial)) >> 31])
        var input  = cast(const [*] u64, bytes)
        var first  = block
        var second = Math.Simd.load(input)
        var third  = Math.Simd.load(input + 2)
        var fourth = Math.Simd.load(input + 4)
        input += 6

        var offset = 48_u64
        while offset < length
        {
            first  = foldBlock(first, Powers, Math.Simd.load(input))
            second = foldBlock(second, Powers, Math.Simd.load(input + 2))
            third  = foldBlock(third, Powers, Math.Simd.load(input + 4))
            fourth = foldBlock(fourth, Powers, Math.Simd.load(input + 6))
            input  += 8
            offset += 64
        }

        return collapseFourBlocks!{Polynomial}(first, second, third, fourth)
    }

    #[Swag.Inline]
    func(Resident: bool, Polynomial: u32 = CrcPolynomial) foldQuadClmul(crcReg: u32, bytes: const [*] u8, length: u64)->u32
    {
        const LowPower  = (#run reflectedFoldPower(2080, Polynomial)) >> 31
        const HighPower = (#run reflectedFoldPower(2016, Polynomial)) >> 31

        // Use an aligned range for the folding state in an ordinary stack allocation.
        const Alignment   = #alignof(FoldQuadState)
        const ScratchSize = #sizeof(FoldQuadState) + Alignment - 1
        var scratch: [ScratchSize] u8
        let address = (cast(u64, scratch.buffer) + Alignment - 1) & ~(Alignment - 1)
        let state   = cast(*FoldQuadState, address)
        state.factors = [LowPower, HighPower, LowPower, HighPower, LowPower, HighPower, LowPower, HighPower]
        Memory.copy(cast([*] void, &state.lanes), cast(const [*] void, bytes), #sizeof(state.lanes))
        state.lanes[0, 0] ^= cast(u64, crcReg)

        var offset = length & ~255_u64
        #static if Resident
        {
            Swag.vecCarrylessMul2XorQuad(cast(*[5, 8] u64, state), bytes + 256, offset / 256 - 1)
        }
        else
        {
            let end  = bytes + offset
            var next = bytes + 256
            while next != end
            {
                Swag.vecCarrylessMul2XorQuad(&state.lanes[0], &state.factors, cast(const *FoldQuad, next), 0x00, 0x11)
                Swag.vecCarrylessMul2XorQuad(&state.lanes[1], &state.factors, cast(const *FoldQuad, next + 64), 0x00, 0x11)
                Swag.vecCarrylessMul2XorQuad(&state.lanes[2], &state.factors, cast(const *FoldQuad, next + 128), 0x00, 0x11)
                Swag.vecCarrylessMul2XorQuad(&state.lanes[3], &state.factors, cast(const *FoldQuad, next + 192), 0x00, 0x11)
                next += 256
            }
        }

        const NextEight = #run lanePowers(1024, Polynomial)
        let words = cast(const [*] u64, &state.lanes)
        let low   = collapseEightLanes!{Polynomial}(words)
        let high  = collapseEightLanes!{Polynomial}(words + 16)
        var value = foldBlock(low, NextEight, high)
        if length - offset >= 48
        {
            // The first group already has the preceding 16-byte state.
            let grouped = ((length - offset + 16) & ~63_u64) - 16
            value  = foldTailGroups!{Polynomial}(value, bytes + offset, grouped)
            offset += grouped
        }

        return finishClmul!{Polynomial}(value, bytes + offset, length - offset)
    }

    #[Swag.NoInline]
    func(Polynomial: u32 = CrcPolynomial) foldResidentQuadClmul(crcReg: u32, bytes: const [*] u8, length: u64)->u32
        => foldQuadClmul!{true, Polynomial}(crcReg, bytes, length)

    // Folds at least 80 bytes into the inverted CRC-32 register. Longer buffers
    // advance four 16-byte lanes in parallel before the final Barrett reduction.
    const Crc32TileBytes   = 512 * 1024_u64
    const Crc32MaxTiles    = 32
    const Crc32TileAdvance = #run computeTileAdvance()

    #[Swag.Inline]
    func advanceBit(value: u32)->u32
    {
        return value & 1 ? (value >> 1) ^ 0xEDB8_8320_u32 : value >> 1
    }

    func computeTileAdvance()->u32
    {
        var factor = 0x8000_0000_u32
        for Crc32TileBytes * 8
        {
            factor = advanceBit(factor)
        }

        return factor
    }

    func mergeTile(previous, tile: u32)->u32
    {
        // Multiply by x^(8 * Crc32TileBytes) in the reflected polynomial basis.
        var crc    = tile
        var term   = previous
        var factor = Crc32TileAdvance
        while factor
        {
            if factor >> 31
            {
                crc ^= term
            }

            term   = advanceBit(term)
            factor <<= 1
        }

        return crc
    }

    #[Swag.NoInline]
    func foldParallel(crcReg: u32, bytes: const [*] u8, length: u64)->u32
    {
        var checksum = crcReg
        var offset   = 0_u64
        var results: [Crc32MaxTiles] u32
        while offset < length
        {
            let tiles  = Swag.min((length - offset) / Crc32TileBytes, Crc32MaxTiles)
            let source = bytes + offset
            parallel for |source, &results| tile in tiles
            {
                results[tile] = foldClmul(0, source + tile * Crc32TileBytes, Crc32TileBytes)
            }

            for tile in tiles
            {
                checksum = mergeTile(checksum, results[tile])
            }

            offset += tiles * Crc32TileBytes
        }

        return checksum
    }

    #[Swag.NoInline]
    func advancePrefix(crcReg: u32, bytes: const [*] u8, length: u64)->u32
        => ~Crc32.updateValue(Swag.makeSlice(bytes, length), ~crcReg)

    #[Swag.NoInline]
    func foldClmul(crcReg: u32, buffer: const [*] u8, length: u64)->u32
    {
        if length >= 8 * Crc32TileBytes and not Swag.jit() and Swag.workerCount() > 1
        {
            var complete = length & ~(Crc32TileBytes - 1)
            let tail     = length - complete

            // Keep at least one whole block in the serial remainder when it is nonempty.
            if tail != 0 and tail < 80
            {
                complete -= Crc32TileBytes
            }

            let checksum = foldParallel(crcReg, buffer, complete)
            if complete == length
            {
                return checksum
            }

            return foldClmul(checksum, buffer + complete, length - complete)
        }

        if length >= 1024
        {
            if Swag.hasCpuFeature(.CarrylessMultiply512)
            {
                var initial = crcReg
                var bytes   = buffer
                var count   = length
                if count >= 256 * 1024_u64
                {
                    let residue = cast(u64, bytes) & 63
                    if residue
                    {
                        let prefix = 64 - residue
                        initial = advancePrefix(initial, bytes, prefix)
                        bytes   += prefix
                        count   -= prefix
                    }
                }

                if count >= 2048
                {
                    return foldResidentQuadClmul(initial, bytes, count)
                }

                return foldQuadClmul!{false}(initial, bytes, count)
            }

            if Swag.hasCpuFeature(.WideCarrylessMultiply)
            {
                return foldWideClmul(crcReg, buffer, length)
            }
        }
        else if length >= 768 and Swag.hasCpuFeature(.CarrylessMultiply512)
        {
            return foldResidentQuadClmul(crcReg, buffer, length)
        }

        return foldClassicClmul(crcReg, buffer, length)
    }

    alias Crc32Lanes = #simd [4] u64

    #[Swag.Inline]
    func scaleWideBlock(value, powers: Crc32Lanes)->Crc32Lanes
        => Swag.vecCarrylessMul(value, powers, 0x00) ^ Swag.vecCarrylessMul(value, powers, 0x11)

    func buildWideLanePowers(first, second: u64)->Crc32Lanes
    {
        var powers: [4] u64
        for distance, lane in [first, second]
        {
            if distance
            {
                let bits = distance * 8
                powers[2 * lane]     = reflectedFoldPower(bits + 63)
                powers[2 * lane + 1] = reflectedFoldPower(bits - 1)
            }
        }

        return cast(Crc32Lanes, powers)
    }

    func foldDoubleClmul(crcReg: u32, bytes: const [*] u8, length: u64)->u32
    {
        const Powers = #run buildWideLanePowers(64, 64)
        const Early  = #run buildWideLanePowers(48, 32)
        const Late   = #run buildWideLanePowers(16, 0)
        let input  = cast(const [*] Crc32Lanes, bytes)
        let seed   = cast(Crc32Lanes, [cast(u64, crcReg), 0_u64, 0, 0])
        var first  = input[0] ^ seed
        var second = input[1]
        var offset = 64_u64
        while length - offset >= 64
        {
            let next = cast(const [*] Crc32Lanes, bytes + offset)
            first  = scaleWideBlock(first, Powers) ^ next[0]
            second = scaleWideBlock(second, Powers) ^ next[1]
            offset += 64
        }

        let merged = scaleWideBlock(first, Early) ^ scaleWideBlock(second, Late)
        let halves = cast #bit([2] Math.Simd.U64x2, merged)
        let tail   = cast #bit([2] Math.Simd.U64x2, second)
        return finishClmul(halves[0] ^ halves[1] ^ tail[1], bytes + offset, length - offset)
    }

    #[Swag.NoInline]
    func foldMediumClmul(crcReg: u32, buffer: const [*] u8, length: u64)->u32
    {
        if length >= 384 and Swag.hasCpuFeature(.WideCarrylessMultiply)
        {
            return foldDoubleClmul(crcReg, buffer, length)
        }

        return foldClassicClmul(crcReg, buffer, length)
    }

    #[Swag.Inline]
    func foldClassicClmul(crcReg: u32, buffer: const [*] u8, length: u64)->u32
    {
        var seed: [2] u64 = [cast(u64, crcReg), 0]

        var buf = cast(const [*] u64, buffer)
        var len = length

        var x1 = Math.Simd.load(buf)
        var x2 = Math.Simd.load(buf + 2)
        var x3 = Math.Simd.load(buf + 4)
        var x4 = Math.Simd.load(buf + 6)

        x1 ^= Math.Simd.load(cast(const [*] u64, &seed[0]))

        let k = FoldK1K2
        buf += 8
        len -= 64

        while len >= 64
        {
            let x5 = Math.Simd.clmulLowLow(x1, k)
            let x6 = Math.Simd.clmulLowLow(x2, k)
            let x7 = Math.Simd.clmulLowLow(x3, k)
            let x8 = Math.Simd.clmulLowLow(x4, k)

            x1 = Math.Simd.clmulHighHigh(x1, k)
            x2 = Math.Simd.clmulHighHigh(x2, k)
            x3 = Math.Simd.clmulHighHigh(x3, k)
            x4 = Math.Simd.clmulHighHigh(x4, k)

            x1 ^= x5 ^ Math.Simd.load(buf)
            x2 ^= x6 ^ Math.Simd.load(buf + 2)
            x3 ^= x7 ^ Math.Simd.load(buf + 4)
            x4 ^= x8 ^ Math.Simd.load(buf + 6)

            buf += 8
            len -= 64
        }

        let value = collapseFourBlocks(x1, x2, x3, x4)
        return finishClmul(value, cast(const [*] u8, buf), len)
    }

    #[Swag.Inline]
    func(Polynomial: u32 = CrcPolynomial) finishClmul(block: Math.Simd.U64x2, buffer: const [*] u8, length: u64)->u32
    {
        const NextLane = #run lanePowers(128, Polynomial)
        var value  = block
        var offset = 0_u64
        while length - offset >= 16
        {
            value  = foldBlock(value, NextLane, Math.Simd.load(cast(const [*] u64, buffer + offset)))
            offset += 16
        }

        return finishFold!{Polynomial}(value, buffer + length, length - offset)
    }
}

public impl Crc32
{
    // Resets the checksum to `seed`.
    //
    // `seed` is 0 to start a new sequence, or a previous checksum to continue it.
    mtd reset(seed: u32 = 0)
    {
        .currentValue = seed
    }

    // Includes `data` in the running checksum.
    mtd update(data: const [..] u8?)
    {
        .currentValue = updateValue(data, .currentValue)
    }

    // Returns the checksum accumulated since construction or the latest [[reset]].
    mtd value() => .currentValue

    // Computes the CRC-32 checksum of `buffer` in one operation.
    #[Swag.ConstExpr]
    func compute(buffer: const [..] u8)->u32 => updateValue(buffer, 0)
}

// Computes a CRC-32C checksum using the Castagnoli polynomial.
internal func crc32c(bytes: const [..] u8)->u32
{
    if not bytes.count
    {
        return 0
    }

    #static if not BIG_ENDIAN
    {
        if bytes.count >= 32 and Swag.hasCpuFeature(.CarrylessMultiply)
        {
            if bytes.count < 768
            {
                if bytes.count < 160
                {
                    return ~foldDirect!{CastagnoliPolynomial}(Swag.U32.Max, bytes.buffer, bytes.count)
                }

                if Swag.hasCpuFeature(.WideCarrylessMultiply)
                {
                    return ~foldCastagnoliDoubleClmul(bytes.buffer, bytes.count)
                }
            }
            else if Swag.hasCpuFeature(.CarrylessMultiply512)
            {
                return ~foldResidentQuadClmul!{CastagnoliPolynomial}(Swag.U32.Max, bytes.buffer, bytes.count)
            }
            else if bytes.count >= 1024 and Swag.hasCpuFeature(.WideCarrylessMultiply)
            {
                return ~foldWideClmul!{CastagnoliPolynomial}(Swag.U32.Max, bytes.buffer, bytes.count)
            }

            return crc32cVector(bytes.buffer, bytes.count)
        }
    }

    return Crc32.updateCrc32Sliced!{0x82F6_3B78}(bytes.buffer, bytes.count, Swag.U32.Max)
}

// The caller supplies at least four complete blocks on a CPU with carry-less multiplication.
#[Swag.NoInline]
private func crc32cVector(buffer: const [*] u8, size: u64)->u32
{
    let seed   = cast(Math.Simd.U64x2, [cast(u64, Swag.U32.Max), 0_u64])
    let first  = Math.Simd.load(cast(const [*] u64, buffer)) ^ seed
    var offset = size & ~63_u64
    var value  = foldTailGroups!{CastagnoliPolynomial}(first, buffer + 16, offset - 16)
    while size - offset >= 16
    {
        value  = advanceBlock!{128, CastagnoliPolynomial}(value) ^ Math.Simd.load(cast(const [*] u64, buffer + offset))
        offset += 16
    }

    return ~finishFold!{CastagnoliPolynomial}(value, buffer + size, size - offset)
}
