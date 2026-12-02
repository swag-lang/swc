#global namespace Hash
#global #[Swag.Safety(.Overflow, false)]

// Computes a SHA-1 digest incrementally.
//
// SHA-1 is suitable for compatibility and non-adversarial checksums only. Do not
// use it for signatures or other collision-resistant security decisions.
public struct Sha1
{
    internal
    {
        data:       [64] u8
        state:      [5] u32 = [0x67452301, 0xEFCDAB89, 0x98BADCFE, 0x10325476, 0xC3D2E1F0]
        dataLength: u32
        bitLength:  u64
    }
}

impl Sha1
{
    #[Swag.Inline]
    {
        func f1(x, y, z: u32) => ((x & y) | (~x & z))
        func f2(x, y, z: u32) => (x ^ y ^ z)
        func f3(x, y, z: u32) => ((x & y) | (x & z) | (y & z))
        func f4(x, y, z: u32) => (x ^ y ^ z)
    }

    // Compresses the complete 512-bit blocks at `buf`.
    mtd transformBlocks(buf: const [*] u8, blocks: u64)
    {
        if Swag.hasCpuFeature(.Sha)
        {
            .transformShaExtensions(buf, blocks)
            return
        }

        var input = buf
        for blocks
        {
            .transformPortable(input)
            input += 64
        }
    }

    mtd transformShaExtensions(buf: const [*] u8, blocks: u64)
    {
        using Math

        #[Swag.Inline]
        func(phase: u8) advance(words: Simd.U32x4, abcd, previous: *Simd.U32x4)
        {
            let withE = Swag.vecSha1NextE(previous[], words)
            previous[] = abcd[]
            abcd[]     = Swag.vecSha1Rounds4(abcd[], withE, phase)
        }

        #[Swag.Inline]
        func extend(oldest, older, newer, newest: Simd.U32x4)->Simd.U32x4
        {
            let partial = Swag.vecSha1Schedule1(oldest, older) ^ newer
            return Swag.vecSha1Schedule2(partial, newest)
        }

        const ReverseWords = cast(Simd.U32x4, [3_u32, 2, 1, 0])
        const ReverseBytes = cast(Simd.U8x16, [15_u8, 14, 13, 12, 11, 10, 9, 8, 7, 6, 5, 4, 3, 2, 1, 0])
        var abcd  = Simd.permute(Simd.load(.state.buffer), ReverseWords)
        var e     = cast(Simd.U32x4, [0_u32, 0, 0, .state[4]])
        var input = buf
        for blocks
        {
            let savedAbcd = abcd
            var previous  = abcd
            var w0        = cast #bit (Simd.U32x4, Simd.shuffle(Simd.load(input), ReverseBytes))
            var w1        = cast #bit (Simd.U32x4, Simd.shuffle(Simd.load(input + 16), ReverseBytes))
            var w2        = cast #bit (Simd.U32x4, Simd.shuffle(Simd.load(input + 32), ReverseBytes))
            var w3        = cast #bit (Simd.U32x4, Simd.shuffle(Simd.load(input + 48), ReverseBytes))

            abcd = Swag.vecSha1Rounds4(abcd, e + w0, 0)
            advance!{0}(w1, &abcd, &previous)
            advance!{0}(w2, &abcd, &previous)
            advance!{0}(w3, &abcd, &previous)
            w0 = extend(w0, w1, w2, w3)
            advance!{0}(w0, &abcd, &previous)

            w1 = extend(w1, w2, w3, w0)
            advance!{1}(w1, &abcd, &previous)
            w2 = extend(w2, w3, w0, w1)
            advance!{1}(w2, &abcd, &previous)
            w3 = extend(w3, w0, w1, w2)
            advance!{1}(w3, &abcd, &previous)
            w0 = extend(w0, w1, w2, w3)
            advance!{1}(w0, &abcd, &previous)
            w1 = extend(w1, w2, w3, w0)
            advance!{1}(w1, &abcd, &previous)

            w2 = extend(w2, w3, w0, w1)
            advance!{2}(w2, &abcd, &previous)
            w3 = extend(w3, w0, w1, w2)
            advance!{2}(w3, &abcd, &previous)
            w0 = extend(w0, w1, w2, w3)
            advance!{2}(w0, &abcd, &previous)
            w1 = extend(w1, w2, w3, w0)
            advance!{2}(w1, &abcd, &previous)
            w2 = extend(w2, w3, w0, w1)
            advance!{2}(w2, &abcd, &previous)

            w3 = extend(w3, w0, w1, w2)
            advance!{3}(w3, &abcd, &previous)
            w0 = extend(w0, w1, w2, w3)
            advance!{3}(w0, &abcd, &previous)
            w1 = extend(w1, w2, w3, w0)
            advance!{3}(w1, &abcd, &previous)
            w2 = extend(w2, w3, w0, w1)
            advance!{3}(w2, &abcd, &previous)
            w3 = extend(w3, w0, w1, w2)
            advance!{3}(w3, &abcd, &previous)

            e     = Swag.vecSha1NextE(previous, e)
            abcd  += savedAbcd
            input += 64
        }

        Simd.store(.state.buffer, Simd.permute(abcd, ReverseWords))
        .state[4] = e[3]
    }

    mtd transformPortable(buf: const [*] u8)
    {
        using Math

        var w: [80] u32
        let words = w.buffer
        let input = cast(const [*] u32, buf)
        for group in 4
        {
            let index = group * 4
            Simd.store(words + index, Math.bigEndianToNative(Simd.load(input + index)))
        }

        let zero = Simd.splat(0_u32)
        for group in 16
        {
            let index = 16 + group * 4
            let previous = Simd.align(Simd.load(words + index - 4), zero, 4)
            let older = Simd.load(words + index - 8) ^ Simd.load(words + index - 14) ^ Simd.load(words + index - 16)
            let first = Swag.rol(previous ^ older, 1_u8)

            // The fourth lane also depends on the newly computed first lane.
            let correction = Simd.align(zero, Swag.rol(first, 1_u8), 4)
            Simd.store(words + index, first ^ correction)
        }

        var a = .state[0]
        var b = .state[1]
        var c = .state[2]
        var d = .state[3]
        var e = .state[4]

        #[Swag.Inline]
        func(Phase: u64) roundValue(a, b, c, d, e, word: u32)->u32
        {
            const Constants = [0x5A827999_u32, 0x6ED9EBA1_u32, 0x8F1BBCDC_u32, 0xCA62C1D6_u32]
            var mixed: u32
            #static if Phase == 0
            {
                mixed = Sha1.f1(b, c, d)
            }
            else if Phase == 1
            {
                mixed = Sha1.f2(b, c, d)
            }
            else if Phase == 2
            {
                mixed = Sha1.f3(b, c, d)
            }
            else
            {
                mixed = Sha1.f4(b, c, d)
            }

            return (Swag.rol(a, 5) + mixed) + (e + word + Constants[Phase])
        }

        // Five rounds restore the original roles of the five chaining words.
        #[Swag.Mixin]
        func(Phase: u64) runGroup(index: u64)
        {
            e = roundValue!{Phase}(a, b, c, d, e, w[index])
            b = Swag.rol(b, 30)
            d = roundValue!{Phase}(e, a, b, c, d, w[index + 1])
            a = Swag.rol(a, 30)
            c = roundValue!{Phase}(d, e, a, b, c, w[index + 2])
            e = Swag.rol(e, 30)
            b = roundValue!{Phase}(c, d, e, a, b, w[index + 3])
            d = Swag.rol(d, 30)
            a = roundValue!{Phase}(b, c, d, e, a, w[index + 4])
            c = Swag.rol(c, 30)
        }

        for group in 4
        {
            runGroup!{0}(group * 5)
        }

        for group in 4
        {
            runGroup!{1}(20 + group * 5)
        }

        for group in 4
        {
            runGroup!{2}(40 + group * 5)
        }

        for group in 4
        {
            runGroup!{3}(60 + group * 5)
        }

        .state[0] += a
        .state[1] += b
        .state[2] += c
        .state[3] += d
        .state[4] += e
    }
}

public impl Sha1
{
    // Stores a SHA-1 digest as five 32-bit words.
    alias Digest = [5] u32

    // Finalizes the current sequence and returns its 160-bit digest.
    //
    // Call [[reset]] before reusing this value after finalization.
    mtd finalize()->Digest
    {
        .bitLength         += .dataLength * 8
        .data[.dataLength] = 0x80
        var used = .dataLength + 1
        if used > 56
        {
            Swag.memset(.data.buffer + used, 0, 64 - used)
            .transformBlocks(.data, 1)
            used = 0
        }

        Swag.memset(.data.buffer + used, 0, 56 - used)
        cast([*] u64, .data.buffer)[7] = Math.nativeToBigEndian(.bitLength)
        .transformBlocks(.data, 1)
        return .state
    }

    // Resets the sequence to the standard SHA-1 initial state.
    mtd reset()
    {
        Swag.init(me, 1)
    }

    // Includes `buffer` in the running digest.
    mtd update(buffer: const [..] u8)
    {
        var remaining = buffer.count
        if remaining == 0
        {
            return
        }

        var input = buffer.buffer

        if .dataLength
        {
            let copied = Math.min(remaining, 64 - cast(u64, .dataLength))
            Swag.memcpy(.data.buffer + .dataLength, input, copied)
            .dataLength += cast(u32, copied)
            if .dataLength < 64
            {
                return
            }

            .transformBlocks(.data, 1)
            .bitLength  += 512
            .dataLength = 0
            input       += copied
            remaining   -= copied
        }

        let blocks = remaining / 64
        if blocks
        {
            .transformBlocks(input, blocks)
            let processed = blocks * 64
            .bitLength += processed * 8
            input      += processed
            remaining  -= processed
        }

        if remaining
        {
            Swag.memcpy(.data.buffer, input, remaining)
            .dataLength = cast(u32, remaining)
        }
    }

    // Computes the SHA-1 digest of `buffer` in one operation.
    func compute(buffer: const [..] u8)->Digest
    {
        var v: Sha1
        if buffer.count < 184
        {
            // Batch the input and final padded blocks through one transform call.
            var padding: [192] u8
            if buffer.count
            {
                Swag.memcpy(padding.buffer, buffer.buffer, buffer.count)
            }

            padding[buffer.count] = 0x80
            let blocks = (buffer.count + 8) / 64 + 1
            cast([*] u64, padding.buffer)[blocks * 8 - 1] = Math.nativeToBigEndian(buffer.count * 8)
            v.transformBlocks(padding, blocks)
            return v.state
        }

        v.update(buffer)
        return v.finalize()
    }
}
