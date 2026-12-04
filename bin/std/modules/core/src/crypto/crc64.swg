#global namespace Hash
#global #[Swag.Safety(.Overflow, false)]

using Swag, Core.Math

// Computes a CRC-64 checksum incrementally.
public struct Crc64
{
    internal
    {
        currentValue: u64
        kind:         Crc64Kind
    }
}

// Selects the CRC-64 polynomial and reflection convention.
public enum Crc64Kind
{
    Ecma182     // CRC-64/ECMA-182.
    Iso         // CRC-64/ISO.
    IsoXz       // CRC-64/XZ.
}

private
{
    alias Crc64FoldQuad = [8] u64

    #[Swag.Align(64)]
    struct Crc64FoldQuadState
    {
        lanes:   [4] Crc64FoldQuad
        factors: Crc64FoldQuad
    }

    #[Swag.Align(64)]
    struct Crc64ResidentQuadState
    {
        lanes:   [4] Crc64FoldQuad
        factors: Crc64FoldQuad
        shuffle: Crc64FoldQuad
    }
}

private impl Crc64
{
    alias FoldBytesPair = #simd [32] u8
    alias ChecksumRow   = [256] u64
    alias ChecksumTable = [8] ChecksumRow

    const EcmaPolynomial = 0x42F0_E1EB_A9EA_3693_u64
    const IsoPolynomial  = 0x1B_u64
    const TileBytes      = 512 * 1024
    const MaxTiles       = 32

    const Ecma182Table = #run buildTable(EcmaPolynomial, reflected: false)
    const IsoTable     = #run buildTable(Math.reverse(IsoPolynomial), reflected: true)
    const XzTable      = #run buildTable(Math.reverse(EcmaPolynomial), reflected: true)

    func buildTable(polynomial: u64, reflected: bool)->ChecksumTable
    {
        var table: ChecksumTable
        for index in 256
        {
            var value = cast(u64, index)
            if reflected
            {
                for 8
                {
                    value = value & 1 ? (value >> 1) ^ polynomial : value >> 1
                }
            }
            else
            {
                value <<= 56
                for 8
                {
                    value = value >> 63 ? (value << 1) ^ polynomial : value << 1

                    // Store ECMA-182 with its next byte's index in the low bits as well.
                }

                value = Swag.byteSwap(value)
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

    // A reflected 64x64 product reverses across 127 positions. Reverse the powers
    // and subtract one from each exponent to match the 128-bit block representation.
    func foldPower(bits: u64, polynomial: u64, reflected: bool)->u64
    {
        var power = 1_u64
        for reflected ? bits - 1 : bits
        {
            power = power >> 63 ? (power << 1) ^ polynomial : power << 1
        }

        return reflected ? Math.reverse(power) : power
    }

    // Returns the lower 64 bits of the polynomial quotient of x^128 by x^64 + polynomial.
    func barrettQuotient(polynomial: u64)->u64
    {
        var remainder = polynomial
        var quotient  = 0_u64
        for 64
        {
            let bit = remainder >> 63
            remainder = bit ? (remainder << 1) ^ polynomial : remainder << 1
            quotient  = (quotient << 1) | bit
        }

        return quotient
    }

    #[Swag.Inline]
    func(Polynomial: u64) reduceMsb(value: Simd.U64x2)->u64
    {
        const Factors = cast(Simd.U64x2, [#run barrettQuotient(Polynomial), Polynomial])
        let quotient = value ^ Simd.clmulHighLow(value, Factors)
        let reduced  = value ^ Simd.clmulHighHigh(quotient, Factors)
        return reduced[0]
    }

    #[Swag.Inline]
    func(Reflected: bool) orientBlock(block: Simd.U8x16)->Simd.U64x2
    {
        #static if Reflected
        {
            return cast #bit(Simd.U64x2, block)
        }
        else
        {
            const ReverseBytes = cast(Simd.U8x16, [15_u8, 14, 13, 12, 11, 10, 9, 8, 7, 6, 5, 4, 3, 2, 1, 0])
            return cast #bit(Simd.U64x2, Simd.shuffle(block, ReverseBytes))
        }
    }

    #[Swag.Inline]
    func(Reflected: bool) readFoldBlock(source: const [*] u8)->Simd.U64x2
        => orientBlock!{Reflected}(Simd.load(source))

    #[Swag.Inline]
    func readFoldPair(source: const [*] u8)->FoldBytesPair
    {
        const ReverseBlocks = cast(FoldBytesPair, [15_u8, 14, 13, 12, 11, 10, 9, 8, 7, 6, 5, 4, 3, 2, 1, 0,
                                                   15, 14, 13, 12, 11, 10, 9, 8, 7, 6, 5, 4, 3, 2, 1, 0])
        return Swag.vecPermute(cast(const [*] FoldBytesPair, source)[0], ReverseBlocks)
    }

    #[Swag.Inline]
    func multiplyHalves(value, powers: Simd.U64x2)->Simd.U64x2
        => Simd.clmulLowLow(value, powers) ^ Simd.clmulHighHigh(value, powers)

    #[Swag.Inline]
    func(Polynomial: u64, Reflected: bool) reduceFolded(value: Simd.U64x2)->u64
    {
        #static if Reflected
        {
            // Reflect the quotient and divisor at the same scale as foldPower.
            const Mu      = #run barrettQuotient(Polynomial)
            const Factors = cast(Simd.U64x2, [(#run Math.reverse(Mu)) << 1 | 1,
                                              (#run Math.reverse(Polynomial)) << 1])
            let quotient = Simd.clmulLowLow(value, Factors)
            let reduced  = Simd.clmulLowHigh(quotient, Factors)
            return value[1] ^ quotient[0] ^ reduced[1]
        }
        else
        {
            return Swag.byteSwap(reduceMsb!{Polynomial}(value))
        }
    }

    #[Swag.Inline]
    func(Polynomial: u64, Reflected: bool, Bits: u64) multiplyShortBlock(block: Simd.U64x2)->Simd.U64x2
    {
        const LowBits  = Reflected ? Bits : Bits - 64
        const HighBits = Reflected ? Bits - 64 : Bits
        const Powers   = cast(Simd.U64x2, [#run foldPower(LowBits, Polynomial, Reflected),
                                           #run foldPower(HighBits, Polynomial, Reflected)])
        return multiplyHalves(block, Powers)
    }

    #[Swag.Inline]
    func(Polynomial: u64, Reflected: bool, Blocks: u64) foldSmallBlocks(bytes: const [*] u8, initial: u64)->u64
    {
        let seed         = cast(Simd.U64x2, [initial, 0_u64])
        let initialBlock = readFoldBlock!{Reflected}(bytes) ^ orientBlock!{Reflected}(cast #bit(Simd.U8x16, seed))
        let first        = multiplyShortBlock!{Polynomial, Reflected, 128 * Blocks}(initialBlock)
        let second       = multiplyShortBlock!{Polynomial, Reflected, 128 * (Blocks - 1)}(readFoldBlock!{Reflected}(bytes + 16))
        var folded       = first ^ second
        #static if Blocks == 3
        {
            folded ^= multiplyShortBlock!{Polynomial, Reflected, 128}(readFoldBlock!{Reflected}(bytes + 32))
        }

        return reduceFolded!{Polynomial, Reflected}(folded)
    }

    func(Polynomial: u64, Reflected: bool) buildShortPowers()->[16, 3] Simd.U64x2
    {
        var powers: #returntype
        for tail in 16
        {
            for block in 3
            {
                let bits = 128 * (block + 1) + 8 * tail
                let low  = Reflected ? bits : bits - 64
                let high = Reflected ? bits - 64 : bits
                powers[tail, block] = cast(Simd.U64x2, [foldPower(low, Polynomial, Reflected),
                                                        foldPower(high, Polynomial, Reflected)])
            }
        }

        return powers
    }

    func buildShortTailMasks()->[16] Simd.U8x16
    {
        var masks: #returntype
        for tail in 16
        {
            var bytes: [16] u8
            for index in 16
            {
                bytes[index] = index < 16 - tail ? 0_u8 : 255_u8
            }

            masks[tail] = cast(Simd.U8x16, bytes)
        }

        return masks
    }

    #[Swag.Inline]
    func(Polynomial: u64, Reflected: bool) foldSmallTail(bytes: const [*] u8, length, initial: u64)->u64
    {
        const Powers = #run buildShortPowers!{Polynomial, Reflected}()
        const Masks  = #run buildShortTailMasks()
        let blocks       = length / 16
        let tail         = length & 15
        let seed         = cast(Simd.U64x2, [initial, 0_u64])
        let initialBlock = readFoldBlock!{Reflected}(bytes) ^ orientBlock!{Reflected}(cast #bit(Simd.U8x16, seed))
        let first        = multiplyHalves(initialBlock, Powers[tail, blocks - 1])
        let second       = multiplyHalves(readFoldBlock!{Reflected}(bytes + 16), Powers[tail, blocks - 2])
        var folded       = first ^ second
        if blocks == 3
        {
            folded ^= multiplyHalves(readFoldBlock!{Reflected}(bytes + 32), Powers[tail, 0])
        }

        // The last full-width read overlaps earlier bytes. Clear the overlap before folding the tail.
        let partial = orientBlock!{Reflected}(Simd.load(bytes + length - 16) & Masks[tail])
        return reduceFolded!{Polynomial, Reflected}(folded ^ multiplyShortBlock!{Polynomial, Reflected, 128}(partial))
    }

    #[Swag.Inline]
    func(Polynomial: u64, Reflected: bool) foldFourBlocks(bytes: const [*] u8, initial: u64)->u64
    {
        // Apply each word's final power independently, including the 64 implicit zero bits.
        let seed         = cast(Simd.U64x2, [initial, 0_u64])
        let initialBlock = readFoldBlock!{Reflected}(bytes) ^ orientBlock!{Reflected}(cast #bit(Simd.U8x16, seed))
        let first        = multiplyShortBlock!{Polynomial, Reflected, 512}(initialBlock)
        let second       = multiplyShortBlock!{Polynomial, Reflected, 384}(readFoldBlock!{Reflected}(bytes + 16))
        let third        = multiplyShortBlock!{Polynomial, Reflected, 256}(readFoldBlock!{Reflected}(bytes + 32))
        let fourth       = multiplyShortBlock!{Polynomial, Reflected, 128}(readFoldBlock!{Reflected}(bytes + 48))
        return reduceFolded!{Polynomial, Reflected}((first ^ second) ^ (third ^ fourth))
    }

    #[Swag.Inline]
    func(Polynomial: u64, Reflected: bool) collapseEightLanes(words: const [*] u64)->Simd.U64x2
    {
        const LowDegree  = Reflected ? 64_u64 : 0_u64
        const HighDegree = 64 - LowDegree
        const NextBlock  = cast(Simd.U64x2, [#run foldPower(128 + LowDegree, Polynomial, Reflected), #run foldPower(128 + HighDegree, Polynomial, Reflected)])
        const NextPair   = cast(Simd.U64x2, [#run foldPower(256 + LowDegree, Polynomial, Reflected), #run foldPower(256 + HighDegree, Polynomial, Reflected)])
        const NextGroup  = cast(Simd.U64x2, [#run foldPower(512 + LowDegree, Polynomial, Reflected), #run foldPower(512 + HighDegree, Polynomial, Reflected)])
        let first  = multiplyHalves(Simd.load(words), NextBlock) ^ Simd.load(words + 2)
        let second = multiplyHalves(Simd.load(words + 4), NextBlock) ^ Simd.load(words + 6)
        let third  = multiplyHalves(Simd.load(words + 8), NextBlock) ^ Simd.load(words + 10)
        let fourth = multiplyHalves(Simd.load(words + 12), NextBlock) ^ Simd.load(words + 14)
        let low    = multiplyHalves(first, NextPair) ^ second
        let high   = multiplyHalves(third, NextPair) ^ fourth
        return multiplyHalves(low, NextGroup) ^ high
    }

    #[Swag.Inline]
    func(Polynomial: u64, Reflected: bool) finishWideFold(block: Simd.U64x2, bytes: const [*] u8, length, consumed: u64)->u64
    {
        const LowDegree  = Reflected ? 64_u64 : 0_u64
        const HighDegree = 64 - LowDegree
        const NextBlock  = cast(Simd.U64x2, [#run foldPower(128 + LowDegree, Polynomial, Reflected), #run foldPower(128 + HighDegree, Polynomial, Reflected)])
        var offset = consumed

        var value = block
        while offset < length
        {
            value  = multiplyHalves(value, NextBlock) ^ readFoldBlock!{Reflected}(bytes + offset)
            offset += 16
        }

        const FinalPowers = cast(Simd.U64x2, [#run foldPower(64 + LowDegree, Polynomial, Reflected), #run foldPower(64 + HighDegree, Polynomial, Reflected)])
        return reduceFolded!{Polynomial, Reflected}(multiplyHalves(value, FinalPowers))
    }

    #[Swag.Inline]
    func prepareWideBlocks(target: [*] u64, source: const [*] u8)
    {
        let output = cast([*] FoldBytesPair, target)
        output[0] = readFoldPair(source)
        output[1] = readFoldPair(source + 32)
        output[2] = readFoldPair(source + 64)
        output[3] = readFoldPair(source + 96)
    }

    // Fold eight 128-bit lanes in pairs.
    func(Polynomial: u64, Reflected: bool) foldWideBlocks(bytes: const [*] u8, length, initial: u64)->u64
    {
        const LowDegree  = Reflected ? 64_u64 : 0_u64
        const HighDegree = 64 - LowDegree
        const LowPower   = #run foldPower(1024 + LowDegree, Polynomial, Reflected)
        const HighPower  = #run foldPower(1024 + HighDegree, Polynomial, Reflected)
        let powers: [4] u64 = [LowPower, HighPower, LowPower, HighPower]

        alias Pair = [4] u64
        var lanes:    [4] Pair
        var prepared: [16] u64
        #static if Reflected
        {
            discard prepared
            Memory.copy(cast([*] void, &lanes), cast(const [*] void, bytes), #sizeof(lanes))
            lanes[0, 0] ^= initial
        }
        else
        {
            prepareWideBlocks(cast([*] u64, &lanes), bytes)
            lanes[0, 1] ^= Swag.byteSwap(initial)
        }

        var offset = 128_u64
        while length - offset >= 128
        {
            var next = bytes + offset
            #static if not Reflected
            {
                prepareWideBlocks(prepared.buffer, next)
                next = cast(const [*] u8, prepared.buffer)
            }

            Swag.vecCarrylessMul2XorPair(&lanes[0], &powers, cast(const *Pair, next), 0x00, 0x11)
            Swag.vecCarrylessMul2XorPair(&lanes[1], &powers, cast(const *Pair, next + 32), 0x00, 0x11)
            Swag.vecCarrylessMul2XorPair(&lanes[2], &powers, cast(const *Pair, next + 64), 0x00, 0x11)
            Swag.vecCarrylessMul2XorPair(&lanes[3], &powers, cast(const *Pair, next + 96), 0x00, 0x11)
            offset += 128
        }

        let value = collapseEightLanes!{Polynomial, Reflected}(cast(const [*] u64, &lanes))
        return finishWideFold!{Polynomial, Reflected}(value, bytes, length, offset)
    }

    // Treat the existing state as the first lane, followed by at least three
    // complete input blocks. Advance four lanes before collapsing them.
    #[Swag.NoInline]
    func(Polynomial: u64, Reflected: bool) foldTailGroups(block: Simd.U64x2, bytes: const [*] u8, length: u64)->Simd.U64x2
    {
        const LowDegree  = Reflected ? 64_u64 : 0_u64
        const HighDegree = 64 - LowDegree
        const NextBlock  = cast(Simd.U64x2, [#run foldPower(128 + LowDegree, Polynomial, Reflected), #run foldPower(128 + HighDegree, Polynomial, Reflected)])
        const NextPair   = cast(Simd.U64x2, [#run foldPower(256 + LowDegree, Polynomial, Reflected), #run foldPower(256 + HighDegree, Polynomial, Reflected)])
        const NextGroup  = cast(Simd.U64x2, [#run foldPower(512 + LowDegree, Polynomial, Reflected), #run foldPower(512 + HighDegree, Polynomial, Reflected)])

        var first  = block
        var second = readFoldBlock!{Reflected}(bytes)
        var third  = readFoldBlock!{Reflected}(bytes + 16)
        var fourth = readFoldBlock!{Reflected}(bytes + 32)
        var offset = 48_u64
        while offset < length
        {
            let next = bytes + offset
            first  = multiplyHalves(first, NextGroup) ^ readFoldBlock!{Reflected}(next)
            second = multiplyHalves(second, NextGroup) ^ readFoldBlock!{Reflected}(next + 16)
            third  = multiplyHalves(third, NextGroup) ^ readFoldBlock!{Reflected}(next + 32)
            fourth = multiplyHalves(fourth, NextGroup) ^ readFoldBlock!{Reflected}(next + 48)
            offset += 64
        }

        let low  = multiplyHalves(first, NextBlock) ^ second
        let high = multiplyHalves(third, NextBlock) ^ fourth
        return multiplyHalves(low, NextPair) ^ high
    }

    // Keep four independent ZMM values in aligned memory between the updates.
    func(Polynomial: u64, Reflected: bool) foldQuadBlocks(bytes: const [*] u8, length, initial: u64)->u64
    {
        const LowDegree  = Reflected ? 64_u64 : 0_u64
        const HighDegree = 64 - LowDegree
        const LowPower   = #run foldPower(2048 + LowDegree, Polynomial, Reflected)
        const HighPower  = #run foldPower(2048 + HighDegree, Polynomial, Reflected)

        // Use an aligned range for the folding state in an ordinary stack allocation.
        const Alignment     = #alignof(Crc64FoldQuadState)
        const PrepareGroups = 2_u64
        const PrepareSize   = Reflected ? 0_u64 : 256 * PrepareGroups
        const ScratchSize   = #sizeof(Crc64FoldQuadState) + Alignment - 1 + PrepareSize
        var scratch: [ScratchSize] u8
        let address = (cast(u64, scratch.buffer) + Alignment - 1) & ~(Alignment - 1)
        let state   = cast(*Crc64FoldQuadState, address)
        state.factors = [LowPower, HighPower, LowPower, HighPower, LowPower, HighPower, LowPower, HighPower]
        #static if Reflected
        {
            Memory.copy(cast([*] void, &state.lanes), cast(const [*] void, bytes), #sizeof(state.lanes))
            state.lanes[0, 0] ^= initial
        }
        else
        {
            let initialWords = cast([*] u64, &state.lanes)
            for i in 16
            {
                Simd.store(initialWords + i * 2, readFoldBlock!{false}(bytes + i * 16))
            }

            state.lanes[0, 1] ^= Swag.byteSwap(initial)
        }

        let offset = length & ~255_u64
        #static if Reflected
        {
            let end  = bytes + offset
            var next = bytes + 256
            while next != end
            {
                Swag.vecCarrylessMul2XorQuad(&state.lanes[0], &state.factors, cast(const *Crc64FoldQuad, next), 0x00, 0x11)
                Swag.vecCarrylessMul2XorQuad(&state.lanes[1], &state.factors, cast(const *Crc64FoldQuad, next + 64), 0x00, 0x11)
                Swag.vecCarrylessMul2XorQuad(&state.lanes[2], &state.factors, cast(const *Crc64FoldQuad, next + 128), 0x00, 0x11)
                Swag.vecCarrylessMul2XorQuad(&state.lanes[3], &state.factors, cast(const *Crc64FoldQuad, next + 192), 0x00, 0x11)
                next += 256
            }
        }
        else
        {
            // Prepare a batch in the MSB-first coefficient order before the ZMM folds.
            let prepared      = cast([*] u8, state) + #sizeof(Crc64FoldQuadState)
            let preparedWords = cast([*] u64, prepared)
            var consumed      = 256_u64
            while consumed < offset
            {
                let groups    = Swag.min((offset - consumed) / 256, PrepareGroups)
                var source    = bytes + consumed
                let sourceEnd = source + groups * 256
                var target    = preparedWords
                while source != sourceEnd
                {
                    Simd.store(target, readFoldBlock!{false}(source))
                    Simd.store(target + 2, readFoldBlock!{false}(source + 16))
                    Simd.store(target + 4, readFoldBlock!{false}(source + 32))
                    Simd.store(target + 6, readFoldBlock!{false}(source + 48))
                    source += 64
                    target += 8
                }

                for group in groups
                {
                    let ready = prepared + group * 256
                    Swag.vecCarrylessMul2XorQuad(&state.lanes[0], &state.factors, cast(const *Crc64FoldQuad, ready), 0x00, 0x11)
                    Swag.vecCarrylessMul2XorQuad(&state.lanes[1], &state.factors, cast(const *Crc64FoldQuad, ready + 64), 0x00, 0x11)
                    Swag.vecCarrylessMul2XorQuad(&state.lanes[2], &state.factors, cast(const *Crc64FoldQuad, ready + 128), 0x00, 0x11)
                    Swag.vecCarrylessMul2XorQuad(&state.lanes[3], &state.factors, cast(const *Crc64FoldQuad, ready + 192), 0x00, 0x11)
                }

                consumed += groups * 256
            }
        }

        return finishQuadFold!{Polynomial, Reflected}(cast(const [*] u64, &state.lanes), bytes, length, offset)
    }

    #[Swag.Inline]
    func(Polynomial: u64, Reflected: bool) finishQuadFold(words: const [*] u64, bytes: const [*] u8, length, consumed: u64)->u64
    {
        const LowDegree  = Reflected ? 64_u64 : 0_u64
        const HighDegree = 64 - LowDegree
        const NextEight  = cast(Simd.U64x2, [#run foldPower(1024 + LowDegree, Polynomial, Reflected), #run foldPower(1024 + HighDegree, Polynomial, Reflected)])
        var offset = consumed
        let low    = collapseEightLanes!{Polynomial, Reflected}(words)
        let high   = collapseEightLanes!{Polynomial, Reflected}(words + 16)
        var value  = multiplyHalves(low, NextEight) ^ high
        if length - offset >= 48
        {
            // The first group already has the preceding 16-byte state.
            let grouped = ((length - offset + 16) & ~63_u64) - 16
            value  = foldTailGroups!{Polynomial, Reflected}(value, bytes + offset, grouped)
            offset += grouped
        }

        return finishWideFold!{Polynomial, Reflected}(value, bytes, length, offset)
    }

    // Keep the four independent vectors live across complete 256-byte groups.
    #[Swag.NoInline]
    func(Polynomial: u64, Reflected: bool, State) foldResidentQuadBlocks(bytes: const [*] u8, length, initial: u64)->u64
    {
        const LowDegree   = Reflected ? 64_u64 : 0_u64
        const HighDegree  = 64 - LowDegree
        const LowPower    = #run foldPower(2048 + LowDegree, Polynomial, Reflected)
        const HighPower   = #run foldPower(2048 + HighDegree, Polynomial, Reflected)
        const Alignment   = #alignof(State)
        const ScratchSize = #sizeof(State) + Alignment - 1
        var scratch: [ScratchSize] u8
        let address = (cast(u64, scratch.buffer) + Alignment - 1) & ~(Alignment - 1)
        let state   = cast(*State, address)
        state.factors = [LowPower, HighPower, LowPower, HighPower, LowPower, HighPower, LowPower, HighPower]

        let words    = cast([*] u64, &state.lanes)
        let complete = length & ~255_u64
        let groups   = complete / 256 - 1
        #static if Reflected
        {
            Memory.copy(cast([*] void, &state.lanes), cast(const [*] void, bytes), #sizeof(state.lanes))
            state.lanes[0, 0] ^= initial
            Swag.vecCarrylessMul2XorQuad(cast(*[5, 8] u64, state), bytes + 256, groups)
        }
        else
        {
            const ShuffleLow  = 0x0809_0A0B_0C0D_0E0F_u64
            const ShuffleHigh = 0x0001_0203_0405_0607_u64
            state.shuffle = [ShuffleLow, ShuffleHigh, ShuffleLow, ShuffleHigh, ShuffleLow, ShuffleHigh, ShuffleLow, ShuffleHigh]
            for index in 16
            {
                Simd.store(words + index * 2, readFoldBlock!{false}(bytes + index * 16))
            }

            state.lanes[0, 1] ^= Swag.byteSwap(initial)
            Swag.vecCarrylessMul2XorQuad(cast(*[6, 8] u64, state), bytes + 256, groups)
        }

        return finishQuadFold!{Polynomial, Reflected}(words, bytes, length, complete)
    }

    #[Swag.Inline]
    func(Polynomial: u64) foldReflectedQuadBlocks(bytes: const [*] u8, length, initial: u64)->u64
    {
        if length >= 2048
        {
            return foldResidentQuadBlocks!{Polynomial, true, Crc64FoldQuadState}(bytes, length, initial)
        }

        return foldQuadBlocks!{Polynomial, true}(bytes, length, initial)
    }

    #[Swag.NoInline]
    func(Polynomial: u64) foldAlignedReflected(bytes: const [*] u8, length, initial, head: u64)->u64
    {
        let table: const [..] ChecksumRow = Polynomial == IsoPolynomial ? IsoTable : XzTable
        let full   = (length - head) & ~15_u64
        let prefix = updateTable(bytes, head, initial, table)
        let folded = foldReflectedQuadBlocks!{Polynomial}(bytes + head, full, prefix)
        return updateTable(bytes + head + full, length - head - full, folded, table)
    }

    func(Polynomial: u64, Reflected: bool) foldBlocks(bytes: const [*] u8, length, initial: u64)->u64
    {
        #static if Reflected
        {
            if length >= 1024
            {
                if Swag.hasCpuFeature(.CarrylessMultiply512)
                {
                    if length >= 256 * 1024_u64
                    {
                        let residue = cast(u64, bytes) & 63
                        if residue
                        {
                            return foldAlignedReflected!{Polynomial}(bytes, length, initial, 64 - residue)
                        }
                    }

                    return foldReflectedQuadBlocks!{Polynomial}(bytes, length, initial)
                }

                if Swag.hasCpuFeature(.WideCarrylessMultiply)
                {
                    return foldWideBlocks!{Polynomial, true}(bytes, length, initial)
                }
            }
        }

        else
        {
            if length >= 2048
            {
                if Swag.hasCpuFeature(.CarrylessMultiplyShuffle512)
                {
                    return foldResidentQuadBlocks!{Polynomial, false, Crc64ResidentQuadState}(bytes, length, initial)
                }

                if Swag.hasCpuFeature(.CarrylessMultiply512)
                {
                    return foldQuadBlocks!{Polynomial, false}(bytes, length, initial)
                }
            }

            if length >= 1024 and Swag.hasCpuFeature(.WideCarrylessMultiply)
            {
                return foldWideBlocks!{Polynomial, false}(bytes, length, initial)
            }
        }

        const LowDegree  = Reflected ? 64_u64 : 0_u64
        const HighDegree = 64 - LowDegree
        const NextBlock  = cast(Simd.U64x2, [#run foldPower(128 + LowDegree, Polynomial, Reflected),
                                             #run foldPower(128 + HighDegree, Polynomial, Reflected)])
        const NextPair = cast(Simd.U64x2, [#run foldPower(256 + LowDegree, Polynomial, Reflected),
                                           #run foldPower(256 + HighDegree, Polynomial, Reflected)])
        const NextGroup = cast(Simd.U64x2, [#run foldPower(512 + LowDegree, Polynomial, Reflected),
                                            #run foldPower(512 + HighDegree, Polynomial, Reflected)])

        #[Swag.Inline]
        func fold(value, powers, next: Simd.U64x2)->Simd.U64x2
            => multiplyHalves(value, powers) ^ next

        let seed      = cast(Simd.U64x2, [initial, 0_u64])
        let blockSeed = orientBlock!{Reflected}(cast #bit(Simd.U8x16, seed))
        var first     = readFoldBlock!{Reflected}(bytes) ^ blockSeed
        var second    = readFoldBlock!{Reflected}(bytes + 16)
        var third     = readFoldBlock!{Reflected}(bytes + 32)
        var fourth    = readFoldBlock!{Reflected}(bytes + 48)

        // Advance four independent lanes to hide carry-less multiplication latency.
        var offset = 64_u64
        while length - offset >= 64
        {
            first  = fold(first, NextGroup, readFoldBlock!{Reflected}(bytes + offset))
            second = fold(second, NextGroup, readFoldBlock!{Reflected}(bytes + offset + 16))
            third  = fold(third, NextGroup, readFoldBlock!{Reflected}(bytes + offset + 32))
            fourth = fold(fourth, NextGroup, readFoldBlock!{Reflected}(bytes + offset + 48))
            offset += 64
        }

        // Collapse the lanes in byte order and finish the complete blocks.
        first = fold(first, NextBlock, second)
        third = fold(third, NextBlock, fourth)
        first = fold(first, NextPair, third)
        while offset < length
        {
            first  = fold(first, NextBlock, readFoldBlock!{Reflected}(bytes + offset))
            offset += 16
        }

        // Carry the usual 64 zero bits implicit in a width-64 CRC into the reduction.
        const FinalPowers = cast(Simd.U64x2, [#run foldPower(64 + LowDegree, Polynomial, Reflected),
                                              #run foldPower(64 + HighDegree, Polynomial, Reflected)])
        return reduceFolded!{Polynomial, Reflected}(multiplyHalves(first, FinalPowers))
    }

    func(Polynomial: u64, Reflected: bool) foldParallel(bytes: const [*] u8, length, initial: u64, table: const [..] ChecksumRow)->u64
    {
        // A tile checksum computed from zero is independent of every earlier tile.
        // Concatenation advances the previous remainder by the tile's bits, then exclusive-ors
        // the independent contribution. Use the ordinary, MSB-first polynomial for merging.
        const Advance = cast(Simd.U64x2, [#run foldPower(TileBytes * 8, Polynomial, reflected: false), 0_u64])

        #[Swag.Inline]
        func canonical(raw: u64)->u64
        {
            #static if Reflected
            {
                return Math.reverse(raw)
            }
            else
            {
                return Swag.byteSwap(raw)
            }
        }

        var checksum = canonical(initial)
        var offset   = 0_u64
        var results: [MaxTiles] u64
        while length - offset >= TileBytes
        {
            let tiles  = Swag.min((length - offset) / TileBytes, MaxTiles)
            let source = bytes + offset
            parallel for |source, &results| tile in tiles
            {
                results[tile] = foldBlocks!{Polynomial, Reflected}(source + tile * TileBytes, TileBytes, 0)
            }

            for tile in tiles
            {
                let state    = cast(Simd.U64x2, [checksum, 0_u64])
                let advanced = reduceMsb!{Polynomial}(Simd.clmulLowLow(state, Advance))
                checksum = advanced ^ canonical(results[tile])
            }

            offset += tiles * TileBytes
        }

        let raw       = canonical(checksum)
        let remaining = length - offset
        if remaining >= 64
        {
            return foldBlocks!{Polynomial, Reflected}(bytes + offset, remaining, raw)
        }

        return updateTable(bytes + offset, remaining, raw, table)
    }

    #[Swag.Inline]
    func(Polynomial: u64, Reflected: bool, Parallel: bool) foldInput(bytes: const [*] u8, length, initial: u64, table: const [..] ChecksumRow)->u64
    {
        #static if Parallel
        {
            return foldParallel!{Polynomial, Reflected}(bytes, length, initial, table)
        }
        else
        {
            discard table
            if length == 64
            {
                return foldFourBlocks!{Polynomial, Reflected}(bytes, initial)
            }

            if length < 64
            {
                if length == 32
                {
                    return foldSmallBlocks!{Polynomial, Reflected, 2}(bytes, initial)
                }

                if length == 48
                {
                    return foldSmallBlocks!{Polynomial, Reflected, 3}(bytes, initial)
                }

                return foldSmallTail!{Polynomial, Reflected}(bytes, length, initial)
            }

            return foldBlocks!{Polynomial, Reflected}(bytes, length, initial)
        }
    }

    #[Swag.NoInline]
    func(Parallel: bool) foldAligned(bytes: const [*] u8, length, previous: u64, kind: Crc64Kind)->u64
    {
        switch #complete kind
        {
        case .Ecma182: let crc = foldInput!{EcmaPolynomial, false, Parallel}(bytes, length, Swag.byteSwap(previous), Ecma182Table)
            return Swag.byteSwap(crc)

        case .Iso:   return ~foldInput!{IsoPolynomial, true, Parallel}(bytes, length, ~previous, IsoTable)
        case .IsoXz: return ~foldInput!{EcmaPolynomial, true, Parallel}(bytes, length, ~previous, XzTable)
        }
    }

    #[ConstExpr, Swag.Safety(.All, false)]
    func updateTable(bytes: const [*] u8, length, initial: u64, table: const [..] ChecksumRow)->u64
    {
        var crc       = initial
        var current   = bytes
        var remaining = length
        while remaining >= 8
        {
            let word  = Math.littleEndianToNative(cast(const [*] u64, current)[0])
            let mixed = word ^ crc
            crc = table[7, mixed & 0xFF] ^
                  table[6, (mixed >> 8) & 0xFF] ^
                  table[5, (mixed >> 16) & 0xFF] ^
                  table[4, (mixed >> 24) & 0xFF] ^
                  table[3, (mixed >> 32) & 0xFF] ^
                  table[2, (mixed >> 40) & 0xFF] ^
                  table[1, (mixed >> 48) & 0xFF] ^
                  table[0, mixed >> 56]
            current   += 8
            remaining -= 8
        }

        for index in remaining
        {
            crc = (crc >> 8) ^ table[0, (crc & 0xFF) ^ current[index]]
        }

        return crc
    }

    #[ConstExpr, Swag.Inline]
    func(Words: u64) isoProductLow(word: u64)->u64
    {
        let third = word ^ (word >> (3 * Words))
        return third ^ (third >> Words)
    }

    #[ConstExpr, Swag.Inline]
    func(Words: u64) isoProductOverflow(word: u64)->u64
        => (word << (64 - Words)) ^ (word << (64 - 3 * Words)) ^ (word << (64 - 4 * Words))

    #[ConstExpr, Swag.NoInline, Swag.Safety(.All, false)]
    func updateIsoWords(bytes: const [*] u8, length, initial: u64)->u64
    {
        // Modulo the ISO polynomial, x^64 is (1 + x)(1 + x^3).
        var crc    = initial
        var offset = 0_u64
        while length - offset >= 16
        {
            let words    = cast(const [*] u64, bytes + offset)
            let first    = Math.littleEndianToNative(words[0]) ^ crc
            let second   = Math.littleEndianToNative(words[1])
            let overflow = isoProductOverflow!{2}(first) ^ isoProductOverflow!{1}(second)
            crc    = isoProductLow!{2}(first) ^ isoProductLow!{1}(second) ^ isoProductLow!{1}(overflow)
            offset += 16
        }

        return updateTable(bytes + offset, length - offset, crc, IsoTable)
    }

    #[ConstExpr, Swag.Inline, Swag.Safety(.All, false)]
    func updateValue(data: const [..] u8?, previous: u64, kind: Crc64Kind)->u64
    {
        var length = data.count
        if length == 0
        {
            return previous
        }

        var crc   = previous
        var bytes = cast(const [*] u8, unwrap data.buffer)
        #static if not BIG_ENDIAN
        {
            if length >= 32
            {
                if Swag.hasCpuFeature(.CarrylessMultiply)
                {
                    let folded = length < 64 ? length : length & ~15_u64
                    if folded >= 4 * TileBytes and not Swag.jit() and Swag.workerCount() > 1
                    {
                        crc = foldAligned!{true}(bytes, folded, crc, kind)
                    }
                    else
                    {
                        crc = foldAligned!{false}(bytes, folded, crc, kind)
                    }

                    bytes  += folded
                    length -= folded
                    if length == 0
                    {
                        return crc
                    }
                }
                else if length >= 64 and kind == .Iso
                {
                    return ~updateIsoWords(bytes, length, ~crc)
                }
            }
        }

        switch #complete kind
        {
        case .Ecma182: return Swag.byteSwap(updateTable(bytes, length, Swag.byteSwap(crc), Ecma182Table))
        case .Iso:     return ~updateTable(bytes, length, ~crc, IsoTable)
        case .IsoXz:   return ~updateTable(bytes, length, ~crc, XzTable)
        }
    }
}

public impl Crc64
{
    // Resets the checksum and selects the algorithm used by subsequent updates.
    mtd reset(kind = Crc64Kind.Ecma182)
    {
        Swag.init(me, 1)
        .kind = kind
    }

    // Includes `data` in the running checksum.
    #[ConstExpr]
    mtd update(data: const [..] u8?)
    {
        .currentValue = updateValue(data, .currentValue, .kind)
    }

    // Returns the checksum accumulated since construction or the latest [[reset]].
    mtd value() => .currentValue

    // Computes the CRC-64 checksum of `buffer` with the `kind` algorithm in one operation.
    #[Swag.ConstExpr]
    func compute(buffer: const [..] u8, kind = Crc64Kind.Ecma182)->u64 => updateValue(buffer, 0, kind)
}
