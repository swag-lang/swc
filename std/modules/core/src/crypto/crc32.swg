#global namespace Hash
#global #[Swag.StrictSafety, Swag.NeverLocks]

// Computes a CRC-32 checksum incrementally.
public struct Crc32
{
    internal currentValue: u32
}

private impl Crc32
{
    #[Swag.Inline]
    func updateValue(data: maybe [..] const u8, previous: u32)->u32
    {
        let length = data.count
        if not length
        {
            return previous
        }

        let bytes = unwrap data
        let cur   = ~previous

        // Carry-less folding uses whole blocks and folds any partial final block
        // into the running vector. The slicing table handles shorter inputs.
        #static if not BIG_ENDIAN
        {
            if length >= 32 and Swag.hasCpuFeature(.CarrylessMultiply)
            {
                if length < 160
                {
                    return ~foldDirect(cur, bytes)
                }

                if length < 768
                {
                    return ~foldMediumClmul(cur, bytes)
                }

                return ~foldClmul(cur, bytes)
            }
        }

        return updateCrc32Sliced!{0xEDB8_8320}(bytes, cur)
    }

    #[Swag.Inline]
    func updateCrc32Sliced!{Polynomial: u32}(bytes: [..] const u8, initial: u32)->u32
    {
        const LookupTable = #run buildCrc32Table!{Polynomial}()
        var current = 0_u64
        var length  = bytes.count
        var cur     = initial
        while length >= 8
        {
            let word  = Math.readLittleEndian!{u64}(bytes, current)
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
            let word  = Math.readLittleEndian!{u32}(bytes, current)
            let mixed = cur ^ word
            cur = LookupTable[3, mixed & 0xFF] ^
                  LookupTable[2, (mixed >> 8) & 0xFF] ^
                  LookupTable[1, (mixed >> 16) & 0xFF] ^
                  LookupTable[0, mixed >> 24]
            current += 4
        }

        if length & 2
        {
            let word  = Math.readLittleEndian!{u16}(bytes, current)
            let mixed = cur ^ cast(u32, word)
            cur     = (cur >> 16) ^ LookupTable[1, mixed & 0xFF] ^ LookupTable[0, (mixed >> 8) & 0xFF]
            current += 2
        }

        if length & 1
        {
            cur = (cur >> 8) ^ LookupTable[0, (cur & 0xFF) ^ bytes[current]]
        }

        return ~cur
    }

    func buildCrc32Table!{Polynomial: u32}()->[8, 256] u32
    {
        var table: #returntype
        for index in 256
        {
            var value = cast(u32, index)
            for _ in 8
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
    // @NOTICE: /THIRDPARTY.md#zlib
    const FoldK1K2             = cast(Math.Simd.U64x2, [0x0154442BD4_u64, 0x01C6E41596])
    const FoldZero             = cast(Math.Simd.U64x2, [0_u64, 0])
    const CrcPolynomial        = 0x04C1_1DB7_u32
    const CastagnoliPolynomial = 0x1EDC_6F41_u32

    // The full-width Barrett reduction and fractional fold follow libdeflate's technique.
    // @LICENCE: MIT
    // @ORIGIN: libdeflate, https://github.com/ebiggers/libdeflate/blob/v1.26/lib/x86/crc32_pclmul_template.h
    // @MODIFIED: Derive constants and shuffle masks in Swag and use the existing vector API.
    // @NOTICE: /THIRDPARTY.md#libdeflate
    func reflectedBarrettQuotient(polynomial: u32)->u64
    {
        // Divide x^95 by the degree-32 polynomial and reflect the 64-bit quotient.
        var remainder = 1_u32
        var quotient  = 0_u64
        for _ in 95
        {
            let top = remainder >> 31
            remainder = (remainder << 1) ^ (top != 0 ? polynomial : 0_u32)
            quotient  = (quotient << 1) | cast(u64, top)
        }

        return Math.reverse(quotient)
    }

    #[Swag.Inline]
    func reduceFolded!{Polynomial: u32 = CrcPolynomial}(value: Math.Simd.U64x2)->u32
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
        for _ in bits
        {
            value = value >> 31 ? (value << 1) ^ polynomial : value << 1
        }

        return Math.reverse(cast(u64, value))
    }

    #[Swag.Inline]
    func advanceBlock!{Bits: u64, Polynomial: u32 = CrcPolynomial}(value: Math.Simd.U64x2)->Math.Simd.U64x2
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
    func finishFold!{Polynomial: u32 = CrcPolynomial}(value: Math.Simd.U64x2, last: Math.Simd.U8x16, tail: u64)->u32
    {
        if tail == 0
        {
            return reduceFolded!{Polynomial}(value)
        }

        // `last` holds the last 16 bytes of the input, since at least one full
        // block preceded the tail. Keep only the still-unprocessed bytes.
        let leftMask  = Slice.loadAt!{Math.Simd.U8x16}(ShiftMasks, tail)
        let rightMask = Slice.loadAt!{Math.Simd.U8x16}(ShiftMasks, tail + 16)
        let bytes     = cast #bit(Math.Simd.U8x16, value)
        let left      = cast #bit(Math.Simd.U64x2, Math.Simd.shuffle(bytes, leftMask))
        let right     = Math.Simd.shuffle(bytes, rightMask)
        let selectNew = rightMask == Math.Simd.splat(128_u8)
        let block     = cast #bit(Math.Simd.U64x2, Math.Simd.select(selectNew, last, right))
        return reduceFolded!{Polynomial}(advanceBlock!{128, Polynomial}(left) ^ block)
    }

    #[Swag.Inline]
    func collapseFourBlocks!{Polynomial: u32 = CrcPolynomial}(first, second, third, fourth: Math.Simd.U64x2)->Math.Simd.U64x2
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
    func foldDirect!{Polynomial: u32 = CrcPolynomial}(crcReg: u32, bytes: [..] const u8)->u32
    {
        const Powers = #run buildDirectBlockPowers(Polynomial)
        let length = bytes.count
        let seed   = cast(Math.Simd.U64x2, [cast(u64, crcReg), 0_u64])
        let first  = Slice.loadAt!{Math.Simd.U64x2}(bytes, 0) ^ seed
        let second = Slice.loadAt!{Math.Simd.U64x2}(bytes, 16)
        if length == 64
        {
            let third  = Slice.loadAt!{Math.Simd.U64x2}(bytes, 32)
            let fourth = Slice.loadAt!{Math.Simd.U64x2}(bytes, 48)
            return reduceFolded!{Polynomial}(collapseFourBlocks!{Polynomial}(first, second, third, fourth))
        }

        var result   = foldBlock(first, Powers[length - 16], FoldZero)
        var source   = 16_u64
        var distance = length - 32
        var current  = second
        while distance >= 16
        {
            result   = foldBlock(current, Powers[distance], result)
            source   += 16
            distance -= 16
            current  = Slice.loadAt!{Math.Simd.U64x2}(bytes, source)
        }

        if distance
        {
            // The final load ends at the input boundary and its mask keeps only new bytes.
            let selectNew = Slice.loadAt!{Math.Simd.U8x16}(ShiftMasks, distance + 16) == Math.Simd.splat(128_u8)
            let tail      = Slice.loadAt!{Math.Simd.U8x16}(bytes, source + distance) & selectNew
            current = foldBlock(current, Powers[distance], cast #bit(Math.Simd.U64x2, tail))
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
    func collapseEightLanes!{Polynomial: u32 = CrcPolynomial}(lanes: [..] const u8)->Math.Simd.U64x2
    {
        const NextLane = #run lanePowers(128, Polynomial)
        const NextPair = #run lanePowers(256, Polynomial)
        const NextFour = #run lanePowers(512, Polynomial)
        let first  = foldBlock(Slice.loadAt!{Math.Simd.U64x2}(lanes, 0), NextLane, Slice.loadAt!{Math.Simd.U64x2}(lanes, 16))
        let second = foldBlock(Slice.loadAt!{Math.Simd.U64x2}(lanes, 32), NextLane, Slice.loadAt!{Math.Simd.U64x2}(lanes, 48))
        let third  = foldBlock(Slice.loadAt!{Math.Simd.U64x2}(lanes, 64), NextLane, Slice.loadAt!{Math.Simd.U64x2}(lanes, 80))
        let fourth = foldBlock(Slice.loadAt!{Math.Simd.U64x2}(lanes, 96), NextLane, Slice.loadAt!{Math.Simd.U64x2}(lanes, 112))
        let low    = foldBlock(first, NextPair, second)
        let high   = foldBlock(third, NextPair, fourth)
        return foldBlock(low, NextFour, high)
    }

    // Returns the powers that advance the two blocks of a pair by `first` and `second` bytes.
    func buildWideLanePowers(first, second: u64, polynomial: u32)->Crc32Lanes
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
    func foldCastagnoliDoubleClmul(bytes: [..] const u8)->u32
        => foldDoubleBlocks!{CastagnoliPolynomial}(Swag.U32.Max, bytes)

    #[Swag.Inline]
    func foldDoubleBlocks!{Polynomial: u32}(crcReg: u32, bytes: [..] const u8)->u32
    {
        const Powers = #run buildWideLanePowers(64, 64, Polynomial)
        const Early  = #run buildWideLanePowers(48, 32, Polynomial)
        const Late   = #run buildWideLanePowers(16, 0, Polynomial)
        let seed   = cast(Crc32Lanes, [cast(u64, crcReg), 0_u64, 0, 0])
        var first  = Slice.loadAt!{Crc32Lanes}(bytes, 0) ^ seed
        var second = Slice.loadAt!{Crc32Lanes}(bytes, 32)
        var offset = 64_u64
        while bytes.count - offset >= 64
        {
            first  = scaleWideBlock(first, Powers) ^ Slice.loadAt!{Crc32Lanes}(bytes, offset)
            second = scaleWideBlock(second, Powers) ^ Slice.loadAt!{Crc32Lanes}(bytes, offset + 32)
            offset += 64
        }

        // Include the last lane directly, without spilling either folding state.
        alias Dwords = #simd [8] u32
        const Zero:  Dwords = [0, 0, 0, 0, 0, 0, 0, 0]
        const Index: Dwords = [4, 5, 6, 7, 8, 9, 10, 11]
        let tail   = Swag.vecShuffle2(cast #bit(Dwords, second), Zero, Index)
        let merged = scaleWideBlock(first, Early) ^ scaleWideBlock(second, Late) ^ cast #bit(Crc32Lanes, tail)
        let halves = cast #bit([2] Math.Simd.U64x2, merged)
        return finishClmul!{Polynomial}(halves[0] ^ halves[1], bytes, offset)
    }

    func foldWideClmul!{Polynomial: u32 = CrcPolynomial}(crcReg: u32, bytes: [..] const u8)->u32
    {
        alias Pair = [4] u64
        const NextEight = #run lanePowers(1024, Polynomial)
        let powers = [NextEight[0], NextEight[1], NextEight[0], NextEight[1]]
        var lanes  = Slice.loadAt!{#type [4] Pair}(bytes)
        lanes[0][0] ^= cast(u64, crcReg)

        var offset = 128_u64
        while bytes.count - offset >= 128
        {
            let next = bytes[offset until offset + 128]
            Swag.vecCarrylessMul2XorPair(ref lanes[0], ref powers, Slice.viewAt!{Pair}(next), 0x00, 0x11)
            Swag.vecCarrylessMul2XorPair(ref lanes[1], ref powers, Slice.viewAt!{Pair}(next, 32), 0x00, 0x11)
            Swag.vecCarrylessMul2XorPair(ref lanes[2], ref powers, Slice.viewAt!{Pair}(next, 64), 0x00, 0x11)
            Swag.vecCarrylessMul2XorPair(ref lanes[3], ref powers, Slice.viewAt!{Pair}(next, 96), 0x00, 0x11)
            offset += 128
        }

        let value = collapseEightLanes!{Polynomial}(Slice.asBytes(lanes))
        return finishClmul!{Polynomial}(value, bytes, offset)
    }

    // Returns the state that starts at the first aligned place of `scratch`, whose bytes are zero.
    #[Swag.Inline]
    internal func alignedFoldState!{State}(scratch: [..] u8)->*State
        when Slice.isRecordValue(State)
        where result from scratch
    {
        const Alignment = #alignof(State)
        let skipped = (Alignment - (cast(u64, scratch.buffer) & (Alignment - 1))) & (Alignment - 1)
        let place   = scratch[skipped until skipped + #sizeof(State)]
        #[Swag.Trusted("The place has the size and the alignment of the state, which holds only numbers")]
        {
            return cast(*State, place.buffer)
        }
    }

    // Puts the first 256 bytes of an input in the four lanes of a state.
    #[Swag.Inline]
    internal func loadFoldLanes(lanes: [..] FoldQuad, bytes: [..] const u8)
    {
        let target = lanes[until 4]
        let source = bytes[until 256]
        #[Swag.Trusted("Both slices hold the 256 bytes that are copied, and an input is never a state")]
        {
            Memory.copy(cast([*] void, target.buffer), cast([*] const void, source.buffer), 256)
        }
    }

    // Folds the groups of 256 bytes of `input` across the four lanes of `state`, whose factors come after them.
    #[Swag.Inline]
    func foldQuadGroups(state: *FoldQuadState, input: [..] const u8)
    {
        #[Swag.Trusted("The state is five rows of eight words, and the input has the count of groups that is given")]
        {
            Swag.vecCarrylessMul2XorQuad(cast(*[5, 8] u64, state), input.buffer, input.count / 256)
        }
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
    func foldTailGroups!{Polynomial: u32 = CrcPolynomial}(block: Math.Simd.U64x2, bytes: [..] const u8)->Math.Simd.U64x2
    {
        const Powers = cast(Math.Simd.U64x2, [(#run reflectedFoldPower(544, Polynomial)) >> 31,
                                              (#run reflectedFoldPower(480, Polynomial)) >> 31])
        var first  = block
        var second = Slice.loadAt!{Math.Simd.U64x2}(bytes, 0)
        var third  = Slice.loadAt!{Math.Simd.U64x2}(bytes, 16)
        var fourth = Slice.loadAt!{Math.Simd.U64x2}(bytes, 32)

        var offset = 48_u64
        while offset < bytes.count
        {
            first  = foldBlock(first, Powers, Slice.loadAt!{Math.Simd.U64x2}(bytes, offset))
            second = foldBlock(second, Powers, Slice.loadAt!{Math.Simd.U64x2}(bytes, offset + 16))
            third  = foldBlock(third, Powers, Slice.loadAt!{Math.Simd.U64x2}(bytes, offset + 32))
            fourth = foldBlock(fourth, Powers, Slice.loadAt!{Math.Simd.U64x2}(bytes, offset + 48))
            offset += 64
        }

        return collapseFourBlocks!{Polynomial}(first, second, third, fourth)
    }

    #[Swag.NoInline]
    func foldResidentQuadClmul!{Polynomial: u32 = CrcPolynomial}(crcReg: u32, bytes: [..] const u8)->u32
    {
        const LowPower  = (#run reflectedFoldPower(2080, Polynomial)) >> 31
        const HighPower = (#run reflectedFoldPower(2016, Polynomial)) >> 31

        // Use an aligned range for the folding state in an ordinary stack allocation.
        var scratch: [#sizeof(FoldQuadState) + #alignof(FoldQuadState) - 1] u8
        let state = alignedFoldState!{FoldQuadState}(scratch)
        state.factors = [LowPower, HighPower, LowPower, HighPower, LowPower, HighPower, LowPower, HighPower]
        loadFoldLanes(state.lanes, bytes)
        state.lanes[0][0] ^= cast(u64, crcReg)

        var offset = bytes.count & ~255_u64
        foldQuadGroups(state, bytes[256 until offset])

        const NextEight = #run lanePowers(1024, Polynomial)
        let lanes = Slice.asBytes(state.lanes)
        let low   = collapseEightLanes!{Polynomial}(lanes[until 128])
        let high  = collapseEightLanes!{Polynomial}(lanes[128 until])
        var value = foldBlock(low, NextEight, high)
        if bytes.count - offset >= 48
        {
            // The first group already has the preceding 16-byte state.
            let grouped = ((bytes.count - offset + 16) & ~63_u64) - 16
            value  = foldTailGroups!{Polynomial}(value, bytes[offset until offset + grouped])
            offset += grouped
        }

        return finishClmul!{Polynomial}(value, bytes, offset)
    }

    #[Swag.NoInline]
    func advancePrefix(crcReg: u32, bytes: [..] const u8)->u32
        => ~Crc32.updateValue(bytes, ~crcReg)

    #[Swag.NoInline]
    func foldClmul(crcReg: u32, buffer: [..] const u8)->u32
    {
        let length = buffer.count
        if length >= 1024
        {
            if Swag.hasCpuFeature(.CarrylessMultiply512)
            {
                var initial = crcReg
                var bytes   = buffer
                if length >= 256 * 1024_u64
                {
                    let residue = cast(u64, bytes.buffer) & 63
                    if residue
                    {
                        let prefix = 64 - residue
                        initial = advancePrefix(initial, bytes[until prefix])
                        bytes   = bytes[prefix until]
                    }
                }

                return foldResidentQuadClmul(initial, bytes)
            }

            if Swag.hasCpuFeature(.WideCarrylessMultiply)
            {
                return foldWideClmul(crcReg, buffer)
            }
        }
        else if length >= 768 and Swag.hasCpuFeature(.CarrylessMultiply512)
        {
            return foldResidentQuadClmul(crcReg, buffer)
        }

        return foldClassicClmul(crcReg, buffer)
    }

    alias Crc32Lanes = #simd [4] u64

    #[Swag.Inline]
    func scaleWideBlock(value, powers: Crc32Lanes)->Crc32Lanes
        => Swag.vecCarrylessMul(value, powers, 0x00) ^ Swag.vecCarrylessMul(value, powers, 0x11)

    #[Swag.NoInline]
    func foldMediumClmul(crcReg: u32, buffer: [..] const u8)->u32
    {
        if buffer.count >= 384 and Swag.hasCpuFeature(.WideCarrylessMultiply)
        {
            return foldDoubleBlocks!{CrcPolynomial}(crcReg, buffer)
        }

        return foldClassicClmul(crcReg, buffer)
    }

    #[Swag.Inline]
    func foldClassicClmul(crcReg: u32, buffer: [..] const u8)->u32
    {
        let seed = cast(Math.Simd.U64x2, [cast(u64, crcReg), 0_u64])

        var x1     = Slice.loadAt!{Math.Simd.U64x2}(buffer, 0) ^ seed
        var x2     = Slice.loadAt!{Math.Simd.U64x2}(buffer, 16)
        var x3     = Slice.loadAt!{Math.Simd.U64x2}(buffer, 32)
        var x4     = Slice.loadAt!{Math.Simd.U64x2}(buffer, 48)
        var offset = 64_u64

        while buffer.count - offset >= 64
        {
            x1     = foldBlock(x1, FoldK1K2, Slice.loadAt!{Math.Simd.U64x2}(buffer, offset))
            x2     = foldBlock(x2, FoldK1K2, Slice.loadAt!{Math.Simd.U64x2}(buffer, offset + 16))
            x3     = foldBlock(x3, FoldK1K2, Slice.loadAt!{Math.Simd.U64x2}(buffer, offset + 32))
            x4     = foldBlock(x4, FoldK1K2, Slice.loadAt!{Math.Simd.U64x2}(buffer, offset + 48))
            offset += 64
        }

        let value = collapseFourBlocks(x1, x2, x3, x4)
        return finishClmul(value, buffer, offset)
    }

    #[Swag.Inline]
    func finishClmul!{Polynomial: u32 = CrcPolynomial}(block: Math.Simd.U64x2, bytes: [..] const u8, start: u64)->u32
    {
        const NextLane = #run lanePowers(128, Polynomial)
        var value  = block
        var offset = start
        while bytes.count - offset >= 16
        {
            value  = foldBlock(value, NextLane, Slice.loadAt!{Math.Simd.U64x2}(bytes, offset))
            offset += 16
        }

        return finishFold!{Polynomial}(value, Slice.loadAt!{Math.Simd.U8x16}(bytes, bytes.count - 16), bytes.count - offset)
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
    mtd update(data: maybe [..] const u8)
    {
        .currentValue = updateValue(data, .currentValue)
    }

    // Returns the checksum accumulated since construction or the latest [[reset]].
    mtd value()->u32 => .currentValue

    // Computes the CRC-32 checksum of `buffer` in one operation.
    #[Swag.ConstExpr]
    func compute(buffer: [..] const u8)->u32 => updateValue(buffer, 0)
}

// Computes a CRC-32C checksum using the Castagnoli polynomial.
internal func crc32c(bytes: [..] const u8)->u32
{
    let size = bytes.count
    #static if not BIG_ENDIAN
    {
        if size >= 32 and Swag.hasCpuFeature(.CarrylessMultiply)
        {
            let hasWideLanes = Swag.hasCpuFeature(.WideCarrylessMultiply)
            if size < 65 or (size < 160 and not hasWideLanes)
            {
                return ~foldDirect!{CastagnoliPolynomial}(Swag.U32.Max, bytes)
            }

            if size < 768 and hasWideLanes
            {
                return ~foldCastagnoliDoubleClmul(bytes)
            }

            if size >= 768 and Swag.hasCpuFeature(.CarrylessMultiply512)
            {
                return ~foldResidentQuadClmul!{CastagnoliPolynomial}(Swag.U32.Max, bytes)
            }

            if size >= 1024 and hasWideLanes
            {
                return ~foldWideClmul!{CastagnoliPolynomial}(Swag.U32.Max, bytes)
            }

            return crc32cVector(bytes)
        }
    }

    return Crc32.updateCrc32Sliced!{0x82F6_3B78}(bytes, Swag.U32.Max)
}

// The caller supplies at least four complete blocks on a CPU with carry-less multiplication.
#[Swag.NoInline]
private func crc32cVector(bytes: [..] const u8)->u32
{
    let seed   = cast(Math.Simd.U64x2, [cast(u64, Swag.U32.Max), 0_u64])
    let first  = Slice.loadAt!{Math.Simd.U64x2}(bytes, 0) ^ seed
    let offset = bytes.count & ~63_u64
    let value  = foldTailGroups!{CastagnoliPolynomial}(first, bytes[16 until offset])
    return ~finishClmul!{CastagnoliPolynomial}(value, bytes, offset)
}
