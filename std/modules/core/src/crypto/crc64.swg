#global namespace Hash
#global #[Swag.Safety(.Overflow, false)]
#global #[Swag.StrictSafety, Swag.NeverLocks]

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

    // The instruction that folds whole groups reads the factors, then the byte order of a block,
    // right after the lanes.
    #[Swag.Align(64)]
    struct Crc64FoldQuadState
    {
        lanes:   [4] Crc64FoldQuad
        factors: Crc64FoldQuad
        shuffle: Crc64FoldQuad
    }

    // The state, with room for the groups that are put in the MSB-first order before their folds.
    #[Swag.Align(64)]
    struct Crc64PreparedFold
    {
        state:    Crc64FoldQuadState
        prepared: [2 * 256] u8
    }
}

private impl Crc64
{
    alias FoldBytesPair = #simd [32] u8
    alias ChecksumRow   = [256] u64
    alias ChecksumTable = [8] ChecksumRow

    const EcmaPolynomial = 0x42F0_E1EB_A9EA_3693_u64
    const IsoPolynomial  = 0x1B_u64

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
                for _ in 8
                {
                    value = value & 1 ? (value >> 1) ^ polynomial : value >> 1
                }
            }
            else
            {
                value <<= 56
                for _ in 8
                {
                    value = value >> 63 ? (value << 1) ^ polynomial : value << 1
                }

                // Store ECMA-182 with its next byte's index in the low bits as well.
                value = Swag.byteSwap(value)
            }

            table[0][index] = value
        }

        for slice in 1 until 8
        {
            for index in 256
            {
                let previous = table[slice - 1][index]
                table[slice][index] = (previous >> 8) ^ table[0][previous & 0xFF]
            }
        }

        return table
    }

    // A reflected 64x64 product reverses across 127 positions. Reverse the powers
    // and subtract one from each exponent to match the 128-bit block representation.
    func foldPower(bits: u64, polynomial: u64, reflected: bool)->u64
    {
        var power = 1_u64
        for _ in reflected ? bits - 1 : bits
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
        for _ in 64
        {
            let bit = remainder >> 63
            remainder = bit ? (remainder << 1) ^ polynomial : remainder << 1
            quotient  = (quotient << 1) | bit
        }

        return quotient
    }

    #[Swag.Inline]
    func reduceMsb!{Polynomial: u64}(value: Simd.U64x2)->u64
    {
        const Factors = cast(Simd.U64x2, [#run barrettQuotient(Polynomial), Polynomial])
        let quotient = value ^ Simd.clmulHighLow(value, Factors)
        let reduced  = value ^ Simd.clmulHighHigh(quotient, Factors)
        return reduced[0]
    }

    #[Swag.Inline]
    func orientBlock!{Reflected: bool}(block: Simd.U8x16)->Simd.U64x2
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
    func readFoldBlock!{Reflected: bool}(bytes: [..] const u8, offset: u64)->Simd.U64x2
        => orientBlock!{Reflected}(Slice.loadAt!{Simd.U8x16}(bytes, offset))

    #[Swag.Inline]
    func readFoldPair(bytes: [..] const u8, offset: u64)->FoldBytesPair
    {
        const ReverseBlocks = cast(FoldBytesPair, [15_u8, 14, 13, 12, 11, 10, 9, 8, 7, 6, 5, 4, 3, 2, 1, 0,
                                                   15, 14, 13, 12, 11, 10, 9, 8, 7, 6, 5, 4, 3, 2, 1, 0])
        return Swag.vecPermute(Slice.loadAt!{FoldBytesPair}(bytes, offset), ReverseBlocks)
    }

    #[Swag.Inline]
    func multiplyHalves(value, powers: Simd.U64x2)->Simd.U64x2
        => Simd.clmulLowLow(value, powers) ^ Simd.clmulHighHigh(value, powers)

    #[Swag.Inline]
    func reduceFolded!{Polynomial: u64, Reflected: bool}(value: Simd.U64x2)->u64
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

    // Returns the powers that advance the two halves of a block by `bits` bits.
    func advancePowers(bits: u64, polynomial: u64, reflected: bool)->Simd.U64x2
    {
        let low  = foldPower(reflected ? bits + 64 : bits, polynomial, reflected)
        let high = foldPower(reflected ? bits : bits + 64, polynomial, reflected)
        return cast(Simd.U64x2, [low, high])
    }

    #[Swag.Inline]
    func advanceBlock!{Polynomial: u64, Reflected: bool, Bits: u64}(block: Simd.U64x2)->Simd.U64x2
    {
        const Powers = #run advancePowers(Bits, Polynomial, Reflected)
        return multiplyHalves(block, Powers)
    }

    // A CRC-64 is followed by 64 implicit zero bits: carry them before the reduction.
    #[Swag.Inline]
    func finishBlock!{Polynomial: u64, Reflected: bool}(block: Simd.U64x2)->u64
        => reduceFolded!{Polynomial, Reflected}(advanceBlock!{Polynomial, Reflected, 64}(block))

    // Merges four consecutive blocks into one, in byte order.
    #[Swag.Inline]
    func collapseFourBlocks!{Polynomial: u64, Reflected: bool}(first, second, third, fourth: Simd.U64x2)->Simd.U64x2
    {
        let low  = advanceBlock!{Polynomial, Reflected, 128}(first) ^ second
        let high = advanceBlock!{Polynomial, Reflected, 128}(third) ^ fourth
        return advanceBlock!{Polynomial, Reflected, 256}(low) ^ high
    }

    // Reads the first block of an input and combines the running checksum into it.
    #[Swag.Inline]
    func readInitialBlock!{Reflected: bool}(bytes: [..] const u8, initial: u64)->Simd.U64x2
    {
        let seed = cast(Simd.U64x2, [initial, 0_u64])
        return readFoldBlock!{Reflected}(bytes, 0) ^ orientBlock!{Reflected}(cast #bit(Simd.U8x16, seed))
    }

    #[Swag.Inline]
    func foldSmallBlocks!{Polynomial: u64, Reflected: bool, Blocks: u64}(bytes: [..] const u8, initial: u64)->u64
    {
        let initialBlock = readInitialBlock!{Reflected}(bytes, initial)
        let first        = advanceBlock!{Polynomial, Reflected, 128 * Blocks - 64}(initialBlock)
        let second       = advanceBlock!{Polynomial, Reflected, 128 * Blocks - 192}(readFoldBlock!{Reflected}(bytes, 16))
        var folded       = first ^ second
        #static if Blocks == 3
        {
            folded ^= advanceBlock!{Polynomial, Reflected, 64}(readFoldBlock!{Reflected}(bytes, 32))
        }

        return reduceFolded!{Polynomial, Reflected}(folded)
    }

    func buildShortPowers!{Polynomial: u64, Reflected: bool}()->[16, 3] Simd.U64x2
    {
        var powers: #returntype
        for tail in 16
        {
            for block in 3
            {
                powers[tail, block] = advancePowers(128 * block + 64 + 8 * tail, Polynomial, Reflected)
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
    func foldSmallTail!{Polynomial: u64, Reflected: bool}(bytes: [..] const u8, initial: u64)->u64
    {
        const Powers = #run buildShortPowers!{Polynomial, Reflected}()
        const Masks  = #run buildShortTailMasks()
        let blocks       = bytes.count / 16
        let tail         = bytes.count & 15
        let initialBlock = readInitialBlock!{Reflected}(bytes, initial)
        let first        = multiplyHalves(initialBlock, Powers[tail, blocks - 1])
        let second       = multiplyHalves(readFoldBlock!{Reflected}(bytes, 16), Powers[tail, blocks - 2])
        var folded       = first ^ second
        if blocks == 3
        {
            folded ^= multiplyHalves(readFoldBlock!{Reflected}(bytes, 32), Powers[tail, 0])
        }

        // The last full-width read overlaps earlier bytes. Clear the overlap before folding the tail.
        let partial = orientBlock!{Reflected}(Slice.loadAt!{Simd.U8x16}(bytes, bytes.count - 16) & Masks[tail])
        return reduceFolded!{Polynomial, Reflected}(folded ^ advanceBlock!{Polynomial, Reflected, 64}(partial))
    }

    #[Swag.Inline]
    func foldFourBlocks!{Polynomial: u64, Reflected: bool}(bytes: [..] const u8, initial: u64)->u64
    {
        // Apply each word's final power independently, including the 64 implicit zero bits.
        let initialBlock = readInitialBlock!{Reflected}(bytes, initial)
        let first        = advanceBlock!{Polynomial, Reflected, 448}(initialBlock)
        let second       = advanceBlock!{Polynomial, Reflected, 320}(readFoldBlock!{Reflected}(bytes, 16))
        let third        = advanceBlock!{Polynomial, Reflected, 192}(readFoldBlock!{Reflected}(bytes, 32))
        let fourth       = advanceBlock!{Polynomial, Reflected, 64}(readFoldBlock!{Reflected}(bytes, 48))
        return reduceFolded!{Polynomial, Reflected}((first ^ second) ^ (third ^ fourth))
    }

    #[Swag.Inline]
    func collapseEightLanes!{Polynomial: u64, Reflected: bool}(lanes: [..] const u8)->Simd.U64x2
    {
        let low  = collapseFourBlocks!{Polynomial, Reflected}(Slice.loadAt!{Simd.U64x2}(lanes, 0), Slice.loadAt!{Simd.U64x2}(lanes, 16), Slice.loadAt!{Simd.U64x2}(lanes, 32), Slice.loadAt!{Simd.U64x2}(lanes, 48))
        let high = collapseFourBlocks!{Polynomial, Reflected}(Slice.loadAt!{Simd.U64x2}(lanes, 64), Slice.loadAt!{Simd.U64x2}(lanes, 80), Slice.loadAt!{Simd.U64x2}(lanes, 96), Slice.loadAt!{Simd.U64x2}(lanes, 112))
        return advanceBlock!{Polynomial, Reflected, 512}(low) ^ high
    }

    #[Swag.Inline]
    func finishWideFold!{Polynomial: u64, Reflected: bool}(block: Simd.U64x2, bytes: [..] const u8, consumed: u64)->u64
    {
        var value  = block
        var offset = consumed
        while offset < bytes.count
        {
            value  = advanceBlock!{Polynomial, Reflected, 128}(value) ^ readFoldBlock!{Reflected}(bytes, offset)
            offset += 16
        }

        return finishBlock!{Polynomial, Reflected}(value)
    }

    #[Swag.Inline]
    func prepareWideBlocks(target: [..] u8, bytes: [..] const u8)
    {
        Slice.storeAt(target, 0, readFoldPair(bytes, 0))
        Slice.storeAt(target, 32, readFoldPair(bytes, 32))
        Slice.storeAt(target, 64, readFoldPair(bytes, 64))
        Slice.storeAt(target, 96, readFoldPair(bytes, 96))
    }

    // Fold eight 128-bit lanes in pairs.
    func foldWideBlocks!{Polynomial: u64, Reflected: bool}(bytes: [..] const u8, initial: u64)->u64
    {
        const NextGroup = #run advancePowers(1024, Polynomial, Reflected)
        let powers: [4] u64 = [NextGroup[0], NextGroup[1], NextGroup[0], NextGroup[1]]

        alias Pair = [4] u64
        var lanes:    [4] Pair
        var prepared: [128] u8
        #static if Reflected
        {
            discard prepared
            lanes       = Slice.loadAt!{#type [4] Pair}(bytes)
            lanes[0][0] ^= initial
        }
        else
        {
            prepareWideBlocks(Slice.asMutableBytes(lanes), bytes)
            lanes[0][1] ^= Swag.byteSwap(initial)
        }

        var offset = 128_u64
        while bytes.count - offset >= 128
        {
            var next = bytes[offset until offset + 128]
            #static if not Reflected
            {
                prepareWideBlocks(prepared, next)
                next = prepared
            }

            Swag.vecCarrylessMul2XorPair(ref lanes[0], ref powers, Slice.viewAt!{Pair}(next), 0x00, 0x11)
            Swag.vecCarrylessMul2XorPair(ref lanes[1], ref powers, Slice.viewAt!{Pair}(next, 32), 0x00, 0x11)
            Swag.vecCarrylessMul2XorPair(ref lanes[2], ref powers, Slice.viewAt!{Pair}(next, 64), 0x00, 0x11)
            Swag.vecCarrylessMul2XorPair(ref lanes[3], ref powers, Slice.viewAt!{Pair}(next, 96), 0x00, 0x11)
            offset += 128
        }

        let value = collapseEightLanes!{Polynomial, Reflected}(Slice.asBytes(lanes))
        return finishWideFold!{Polynomial, Reflected}(value, bytes, offset)
    }

    // Treat the existing state as the first lane, followed by at least three
    // complete input blocks. Advance four lanes before collapsing them.
    #[Swag.NoInline]
    func foldTailGroups!{Polynomial: u64, Reflected: bool}(block: Simd.U64x2, bytes: [..] const u8)->Simd.U64x2
    {
        var first  = block
        var second = readFoldBlock!{Reflected}(bytes, 0)
        var third  = readFoldBlock!{Reflected}(bytes, 16)
        var fourth = readFoldBlock!{Reflected}(bytes, 32)
        var offset = 48_u64
        while offset < bytes.count
        {
            first  = advanceBlock!{Polynomial, Reflected, 512}(first) ^ readFoldBlock!{Reflected}(bytes, offset)
            second = advanceBlock!{Polynomial, Reflected, 512}(second) ^ readFoldBlock!{Reflected}(bytes, offset + 16)
            third  = advanceBlock!{Polynomial, Reflected, 512}(third) ^ readFoldBlock!{Reflected}(bytes, offset + 32)
            fourth = advanceBlock!{Polynomial, Reflected, 512}(fourth) ^ readFoldBlock!{Reflected}(bytes, offset + 48)
            offset += 64
        }

        return collapseFourBlocks!{Polynomial, Reflected}(first, second, third, fourth)
    }

    // Loads the first 256 bytes and the powers that advance a lane by as much.
    #[Swag.Inline]
    func startQuadFold!{Polynomial: u64, Reflected: bool}(state: *Crc64FoldQuadState, bytes: [..] const u8, initial: u64)
    {
        const NextGroup = #run advancePowers(2048, Polynomial, Reflected)
        state.factors = [NextGroup[0], NextGroup[1], NextGroup[0], NextGroup[1],
                         NextGroup[0], NextGroup[1], NextGroup[0], NextGroup[1]]
        #static if Reflected
        {
            loadFoldLanes(state.lanes, bytes)
            state.lanes[0][0] ^= initial
        }
        else
        {
            readQuadGroup(Slice.asMutableBytes(state.lanes), bytes)
            state.lanes[0][1] ^= Swag.byteSwap(initial)
        }
    }

    // Reads 256 bytes in the MSB-first coefficient order.
    #[Swag.Inline]
    func readQuadGroup(target: [..] u8, bytes: [..] const u8)
    {
        for block in 16
        {
            Slice.storeAt(target, block * 16, readFoldBlock!{false}(bytes, block * 16))
        }
    }

    #[Swag.Inline]
    func foldQuadGroup(state: *Crc64FoldQuadState, group: [..] const u8)
    {
        Swag.vecCarrylessMul2XorQuad(ref state.lanes[0], ref state.factors, Slice.viewAt!{Crc64FoldQuad}(group, 0), 0x00, 0x11)
        Swag.vecCarrylessMul2XorQuad(ref state.lanes[1], ref state.factors, Slice.viewAt!{Crc64FoldQuad}(group, 64), 0x00, 0x11)
        Swag.vecCarrylessMul2XorQuad(ref state.lanes[2], ref state.factors, Slice.viewAt!{Crc64FoldQuad}(group, 128), 0x00, 0x11)
        Swag.vecCarrylessMul2XorQuad(ref state.lanes[3], ref state.factors, Slice.viewAt!{Crc64FoldQuad}(group, 192), 0x00, 0x11)
    }

    // Folds the groups of 256 bytes of `input` across the four lanes of `state`. Six rows also shuffle the input.
    #[Swag.Inline]
    func foldQuadGroups!{Rows: u64}(state: *Crc64FoldQuadState, input: [..] const u8)
        when Rows == 5 or Rows == 6
    {
        #[Swag.Trusted("The state is six rows of eight words, and the input has the count of groups that is given")]
        {
            Swag.vecCarrylessMul2XorQuad(cast(*[Rows, 8] u64, state), input.buffer, input.count / 256)
        }
    }

    // Keep four independent ZMM values in aligned memory between the updates.
    func foldQuadBlocks!{Polynomial: u64, Reflected: bool}(bytes: [..] const u8, initial: u64)->u64
    {
        // Use an aligned range for the folding state in an ordinary stack allocation.
        #static if Reflected
        {
            var scratch: [#sizeof(Crc64FoldQuadState) + #alignof(Crc64FoldQuadState) - 1] u8
            let state = alignedFoldState!{Crc64FoldQuadState}(scratch)
        }
        else
        {
            var scratch: [#sizeof(Crc64PreparedFold) + #alignof(Crc64PreparedFold) - 1] u8
            let fold  = alignedFoldState!{Crc64PreparedFold}(scratch)
            let state = ref fold.state
        }

        startQuadFold!{Polynomial, Reflected}(state, bytes, initial)

        let complete = bytes.count & ~255_u64
        var offset   = 256_u64
        while offset < complete
        {
            #static if Reflected
            {
                foldQuadGroup(state, bytes[offset until offset + 256])
                offset += 256
            }
            else
            {
                // Prepare a batch in the MSB-first coefficient order before the ZMM folds.
                let groups = Swag.min((complete - offset) / 256, #sizeof(fold.prepared) / 256)
                for group in groups
                {
                    readQuadGroup(fold.prepared[group * 256 until (group + 1) * 256], bytes[offset + group * 256 until])
                }

                for group in groups
                {
                    foldQuadGroup(state, fold.prepared[group * 256 until (group + 1) * 256])
                }

                offset += groups * 256
            }
        }

        return finishQuadFold!{Polynomial, Reflected}(Slice.asBytes(state.lanes), bytes, complete)
    }

    #[Swag.Inline]
    func finishQuadFold!{Polynomial: u64, Reflected: bool}(lanes: [..] const u8, bytes: [..] const u8, consumed: u64)->u64
    {
        var offset = consumed
        let low    = collapseEightLanes!{Polynomial, Reflected}(lanes[until 128])
        let high   = collapseEightLanes!{Polynomial, Reflected}(lanes[128 until])
        var value  = advanceBlock!{Polynomial, Reflected, 1024}(low) ^ high
        if bytes.count - offset >= 48
        {
            // The first group already has the preceding 16-byte state.
            let grouped = ((bytes.count - offset + 16) & ~63_u64) - 16
            value  = foldTailGroups!{Polynomial, Reflected}(value, bytes[offset until offset + grouped])
            offset += grouped
        }

        return finishWideFold!{Polynomial, Reflected}(value, bytes, offset)
    }

    // Keep the four independent vectors live across complete 256-byte groups.
    #[Swag.NoInline]
    func foldResidentQuadBlocks!{Polynomial: u64, Reflected: bool}(bytes: [..] const u8, initial: u64)->u64
    {
        var scratch: [#sizeof(Crc64FoldQuadState) + #alignof(Crc64FoldQuadState) - 1] u8
        let state = alignedFoldState!{Crc64FoldQuadState}(scratch)
        startQuadFold!{Polynomial, Reflected}(state, bytes, initial)

        let complete = bytes.count & ~255_u64
        #static if Reflected
        {
            foldQuadGroups!{5}(state, bytes[256 until complete])
        }
        else
        {
            const ShuffleLow  = 0x0809_0A0B_0C0D_0E0F_u64
            const ShuffleHigh = 0x0001_0203_0405_0607_u64
            state.shuffle = [ShuffleLow, ShuffleHigh, ShuffleLow, ShuffleHigh, ShuffleLow, ShuffleHigh, ShuffleLow, ShuffleHigh]
            foldQuadGroups!{6}(state, bytes[256 until complete])
        }

        return finishQuadFold!{Polynomial, Reflected}(Slice.asBytes(state.lanes), bytes, complete)
    }

    #[Swag.Inline]
    func foldReflectedQuadBlocks!{Polynomial: u64}(bytes: [..] const u8, initial: u64)->u64
    {
        const ResidentThreshold = Polynomial == EcmaPolynomial ? 1024_u64 : 2048_u64
        if bytes.count >= ResidentThreshold
        {
            return foldResidentQuadBlocks!{Polynomial, true}(bytes, initial)
        }

        return foldQuadBlocks!{Polynomial, true}(bytes, initial)
    }

    #[Swag.NoInline]
    func foldAlignedReflected!{Polynomial: u64}(bytes: [..] const u8, initial, head: u64)->u64
    {
        let table: [..] const ChecksumRow = Polynomial == IsoPolynomial ? IsoTable : XzTable
        let full   = (bytes.count - head) & ~15_u64
        let prefix = updateTable(bytes[until head], initial, table)
        let folded = foldReflectedQuadBlocks!{Polynomial}(bytes[head until head + full], prefix)
        return updateTable(bytes[head + full until], folded, table)
    }

    func foldBlocks!{Polynomial: u64, Reflected: bool}(bytes: [..] const u8, initial: u64)->u64
    {
        #static if Reflected
        {
            // Reflected ECMA identifies CRC-64/XZ here; ISO keeps its original cutoff.
            const WideThreshold = Polynomial == EcmaPolynomial ? 768_u64 : 1024_u64
            if bytes.count >= WideThreshold
            {
                if Swag.hasCpuFeature(.CarrylessMultiply512)
                {
                    if bytes.count >= 256 * 1024_u64
                    {
                        let residue = cast(u64, bytes.buffer) & 63
                        if residue
                        {
                            return foldAlignedReflected!{Polynomial}(bytes, initial, 64 - residue)
                        }
                    }

                    return foldReflectedQuadBlocks!{Polynomial}(bytes, initial)
                }

                if Swag.hasCpuFeature(.WideCarrylessMultiply)
                {
                    return foldWideBlocks!{Polynomial, true}(bytes, initial)
                }
            }
        }
        else
        {
            if bytes.count >= 2048
            {
                if Swag.hasCpuFeature(.CarrylessMultiplyShuffle512)
                {
                    return foldResidentQuadBlocks!{Polynomial, false}(bytes, initial)
                }

                if Swag.hasCpuFeature(.CarrylessMultiply512)
                {
                    return foldQuadBlocks!{Polynomial, false}(bytes, initial)
                }
            }

            if bytes.count >= 1024 and Swag.hasCpuFeature(.WideCarrylessMultiply)
            {
                return foldWideBlocks!{Polynomial, false}(bytes, initial)
            }
        }

        // Advance four independent lanes to hide carry-less multiplication latency.
        var first  = readInitialBlock!{Reflected}(bytes, initial)
        var second = readFoldBlock!{Reflected}(bytes, 16)
        var third  = readFoldBlock!{Reflected}(bytes, 32)
        var fourth = readFoldBlock!{Reflected}(bytes, 48)
        var offset = 64_u64
        while bytes.count - offset >= 64
        {
            first  = advanceBlock!{Polynomial, Reflected, 512}(first) ^ readFoldBlock!{Reflected}(bytes, offset)
            second = advanceBlock!{Polynomial, Reflected, 512}(second) ^ readFoldBlock!{Reflected}(bytes, offset + 16)
            third  = advanceBlock!{Polynomial, Reflected, 512}(third) ^ readFoldBlock!{Reflected}(bytes, offset + 32)
            fourth = advanceBlock!{Polynomial, Reflected, 512}(fourth) ^ readFoldBlock!{Reflected}(bytes, offset + 48)
            offset += 64
        }

        let value = collapseFourBlocks!{Polynomial, Reflected}(first, second, third, fourth)
        return finishWideFold!{Polynomial, Reflected}(value, bytes, offset)
    }

    #[Swag.Inline]
    func foldInput!{Polynomial: u64, Reflected: bool}(bytes: [..] const u8, initial: u64)->u64
    {
        if bytes.count == 64
        {
            return foldFourBlocks!{Polynomial, Reflected}(bytes, initial)
        }

        if bytes.count < 64
        {
            if bytes.count == 32
            {
                return foldSmallBlocks!{Polynomial, Reflected, 2}(bytes, initial)
            }

            if bytes.count == 48
            {
                return foldSmallBlocks!{Polynomial, Reflected, 3}(bytes, initial)
            }

            return foldSmallTail!{Polynomial, Reflected}(bytes, initial)
        }

        return foldBlocks!{Polynomial, Reflected}(bytes, initial)
    }

    #[Swag.NoInline]
    func foldAligned(bytes: [..] const u8, previous: u64, kind: Crc64Kind)->u64
    {
        switch #complete kind
        {
        case .Ecma182: return Swag.byteSwap(foldInput!{EcmaPolynomial, false}(bytes, Swag.byteSwap(previous)))
        case .Iso:     return ~foldInput!{IsoPolynomial, true}(bytes, ~previous)
        case .IsoXz:   return ~foldInput!{EcmaPolynomial, true}(bytes, ~previous)
        }
    }

    #[ConstExpr, Swag.Safety(.Overflow, false)]
    func updateTable(bytes: [..] const u8, initial: u64, table: [..] const ChecksumRow)->u64
    {
        var crc       = initial
        var current   = 0_u64
        var remaining = bytes.count
        while remaining >= 8
        {
            let word  = Math.readLittleEndian!{u64}(bytes, current)
            let mixed = word ^ crc
            crc = table[7][mixed & 0xFF] ^
                  table[6][(mixed >> 8) & 0xFF] ^
                  table[5][(mixed >> 16) & 0xFF] ^
                  table[4][(mixed >> 24) & 0xFF] ^
                  table[3][(mixed >> 32) & 0xFF] ^
                  table[2][(mixed >> 40) & 0xFF] ^
                  table[1][(mixed >> 48) & 0xFF] ^
                  table[0][mixed >> 56]
            current   += 8
            remaining -= 8
        }

        for index in remaining
        {
            crc = (crc >> 8) ^ table[0][(crc & 0xFF) ^ bytes[current + index]]
        }

        return crc
    }

    #[ConstExpr, Swag.Inline]
    func isoProductLow!{Words: u64}(word: u64)->u64
    {
        let third = word ^ (word >> (3 * Words))
        return third ^ (third >> Words)
    }

    #[ConstExpr, Swag.Inline]
    func isoProductOverflow!{Words: u64}(word: u64)->u64
        => (word << (64 - Words)) ^ (word << (64 - 3 * Words)) ^ (word << (64 - 4 * Words))

    #[ConstExpr, Swag.NoInline, Swag.Safety(.Overflow, false)]
    func updateIsoWords(bytes: [..] const u8, initial: u64)->u64
    {
        // Modulo the ISO polynomial, x^64 is (1 + x)(1 + x^3).
        var crc    = initial
        var offset = 0_u64
        while bytes.count - offset >= 16
        {
            let first    = Math.readLittleEndian!{u64}(bytes, offset) ^ crc
            let second   = Math.readLittleEndian!{u64}(bytes, offset + 8)
            let overflow = isoProductOverflow!{2}(first) ^ isoProductOverflow!{1}(second)
            crc    = isoProductLow!{2}(first) ^ isoProductLow!{1}(second) ^ isoProductLow!{1}(overflow)
            offset += 16
        }

        return updateTable(bytes[offset until], crc, IsoTable)
    }

    #[ConstExpr, Swag.Inline, Swag.Safety(.Overflow, false)]
    func updateValue(data: maybe [..] const u8, previous: u64, kind: Crc64Kind)->u64
    {
        var length = data.count
        if length == 0
        {
            return previous
        }

        var crc   = previous
        var bytes = unwrap data
        #static if not BIG_ENDIAN
        {
            if length >= 32
            {
                if Swag.hasCpuFeature(.CarrylessMultiply)
                {
                    let folded = length < 64 ? length : length & ~15_u64
                    crc = foldAligned(bytes[until folded], crc, kind)

                    bytes  = bytes[folded until]
                    length -= folded
                    if length == 0
                    {
                        return crc
                    }
                }
                else if length >= 64 and kind == .Iso
                {
                    return ~updateIsoWords(bytes, ~crc)
                }
            }
        }

        switch #complete kind
        {
        case .Ecma182: return Swag.byteSwap(updateTable(bytes, Swag.byteSwap(crc), Ecma182Table))
        case .Iso:     return ~updateTable(bytes, ~crc, IsoTable)
        case .IsoXz:   return ~updateTable(bytes, ~crc, XzTable)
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
    mtd update(data: maybe [..] const u8)
    {
        .currentValue = updateValue(data, .currentValue, .kind)
    }

    // Returns the checksum accumulated since construction or the latest [[reset]].
    mtd value()->u64 => .currentValue

    // Computes the CRC-64 checksum of `buffer` with the `kind` algorithm in one operation.
    #[Swag.ConstExpr]
    func compute(buffer: [..] const u8, kind = Crc64Kind.Ecma182)->u64 => updateValue(buffer, 0, kind)
}
