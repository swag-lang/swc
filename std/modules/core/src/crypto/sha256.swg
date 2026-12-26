#global namespace Hash
#global #[Swag.Safety(.Overflow, false)]
#global #[Swag.StrictSafety, Swag.NeverLocks]

internal const Sha256InitialState: [8] u32 = [
    0x6A09E667, 0xBB67AE85, 0x3C6EF372, 0xA54FF53A,
    0x510E527F, 0x9B05688C, 0x1F83D9AB, 0x5BE0CD19]

// Computes a SHA-256 digest incrementally.
public struct Sha256
{
    internal
    {
        data:       [64] u8
        state:      [8] u32 = Sha256InitialState
        dataLength: u32
        bitLength:  u64
    }
}

impl Sha256
{
    const K: [64] u32 = [
        0x428A2F98, 0x71374491, 0xB5C0FBCF, 0xE9B5DBA5, 0x3956C25B, 0x59F111F1, 0x923F82A4, 0xAB1C5ED5,
        0xD807AA98, 0x12835B01, 0x243185BE, 0x550C7DC3, 0x72BE5D74, 0x80DEB1FE, 0x9BDC06A7, 0xC19BF174,
        0xE49B69C1, 0xEFBE4786, 0x0FC19DC6, 0x240CA1CC, 0x2DE92C6F, 0x4A7484AA, 0x5CB0A9DC, 0x76F988DA,
        0x983E5152, 0xA831C66D, 0xB00327C8, 0xBF597FC7, 0xC6E00BF3, 0xD5A79147, 0x06CA6351, 0x14292967,
        0x27B70A85, 0x2E1B2138, 0x4D2C6DFC, 0x53380D13, 0x650A7354, 0x766A0ABB, 0x81C2C92E, 0x92722C85,
        0xA2BFE8A1, 0xA81A664B, 0xC24B8B70, 0xC76C51A3, 0xD192E819, 0xD6990624, 0xF40E3585, 0x106AA070,
        0x19A4C116, 0x1E376C08, 0x2748774C, 0x34B0BCB5, 0x391C0CB3, 0x4ED8AA4A, 0x5B9CCA4F, 0x682E6FF3,
        0x748F82EE, 0x78A5636F, 0x84C87814, 0x8CC70208, 0x90BEFFFA, 0xA4506CEB, 0xBEF9A3F7, 0xC67178F2]

    #[Swag.Inline]
    {
        func ch(x, y, z: u32)  => ((x & y) ^ (~x & z))
        func maj(x, y, z: u32) => ((x & y) ^ (x & z) ^ (y & z))
        func ep0(x: u32)       => (Swag.ror(x, 2) ^ Swag.ror(x, 13) ^ Swag.ror(x, 22))
        func ep1(x: u32)       => (Swag.ror(x, 6) ^ Swag.ror(x, 11) ^ Swag.ror(x, 25))
    }

    #[Swag.Inline]
    mtd const hmacPrefixState()->*const ([8] u32) => ref .state

    // Compresses one digest block from the keyed state `prefix`.
    #[Swag.Inline]
    mtd compressHmacDigestBlock(prefix: *const ([8] u32), block: [..] const u8)->[..] const u32
    {
        .state = deref prefix
        .transformBlocks(block)
        return .state
    }

    #[Swag.Inline]
    mtd finishHmacInner()->[..] const u32
    {
        finalizeShaBlocks(me)
        return .state
    }

    // The keyed prefix occupies one block and the outer input is one digest.
    mtd finishHmacOuter!{DigestWords: u64}(digest: [..] const u32)->[..] const u32
    {
        const DigestSize = DigestWords * #sizeof(u32)
        const BitLength  = (ShaBlockSize + DigestSize) * 8
        Crypto.writeSha2Digest!{u32, DigestWords}(digest, .data)
        .data[DigestSize] = 0x80
        Slice.clear(.data[DigestSize + 1 until ShaLengthOffset])
        Math.writeBigEndian!{u64}(.data, ShaLengthOffset, BitLength)
        .transformBlocks(.data)
        return .state
    }

    mtd transformBlocks(blocks: [..] const u8)
    {
        if Swag.hasCpuFeature(.Sha)
        {
            .transformShaExtensions(blocks)
            return
        }

        for i in blocks.count / ShaBlockSize
        {
            .transformPortable(blocks[i * ShaBlockSize until (i + 1) * ShaBlockSize])
        }
    }

    #[Swag.Inline]
    func shaRoundWords(words, roundConstants: Math.Simd.U32x4, abef, cdgh: *Math.Simd.U32x4)
    {
        const UpperPair = cast(Math.Simd.U32x4, [2_u32, 3, 0, 0])
        let input = words + roundConstants
        deref cdgh = Swag.vecSha256Rounds2(deref cdgh, deref abef, input)
        deref abef = Swag.vecSha256Rounds2(deref abef, deref cdgh, Math.Simd.permute(input, UpperPair))
    }

    #[Swag.Inline]
    func shaExtendWords(oldest, older, newer, newest: Math.Simd.U32x4)->Math.Simd.U32x4
    {
        let partial = Swag.vecSha256Schedule1(oldest, older) + Math.Simd.align(newer, newest, 4)
        return Swag.vecSha256Schedule2(partial, newest)
    }

    #[Swag.Inline]
    internal func compressShaWords(abef, cdgh: *Math.Simd.U32x4, first, second, third, fourth: Math.Simd.U32x4)
    {
        using Math

        let savedAbef = deref abef
        let savedCdgh = deref cdgh
        var w0        = first
        var w1        = second
        var w2        = third
        var w3        = fourth

        shaRoundWords(w0, Slice.loadAt!{Simd.U32x4}(K, 0), abef, cdgh)
        shaRoundWords(w1, Slice.loadAt!{Simd.U32x4}(K, 4), abef, cdgh)
        shaRoundWords(w2, Slice.loadAt!{Simd.U32x4}(K, 8), abef, cdgh)
        shaRoundWords(w3, Slice.loadAt!{Simd.U32x4}(K, 12), abef, cdgh)

        w0 = shaExtendWords(w0, w1, w2, w3)
        shaRoundWords(w0, Slice.loadAt!{Simd.U32x4}(K, 16), abef, cdgh)
        w1 = shaExtendWords(w1, w2, w3, w0)
        shaRoundWords(w1, Slice.loadAt!{Simd.U32x4}(K, 20), abef, cdgh)
        w2 = shaExtendWords(w2, w3, w0, w1)
        shaRoundWords(w2, Slice.loadAt!{Simd.U32x4}(K, 24), abef, cdgh)
        w3 = shaExtendWords(w3, w0, w1, w2)
        shaRoundWords(w3, Slice.loadAt!{Simd.U32x4}(K, 28), abef, cdgh)

        w0 = shaExtendWords(w0, w1, w2, w3)
        shaRoundWords(w0, Slice.loadAt!{Simd.U32x4}(K, 32), abef, cdgh)
        w1 = shaExtendWords(w1, w2, w3, w0)
        shaRoundWords(w1, Slice.loadAt!{Simd.U32x4}(K, 36), abef, cdgh)
        w2 = shaExtendWords(w2, w3, w0, w1)
        shaRoundWords(w2, Slice.loadAt!{Simd.U32x4}(K, 40), abef, cdgh)
        w3 = shaExtendWords(w3, w0, w1, w2)
        shaRoundWords(w3, Slice.loadAt!{Simd.U32x4}(K, 44), abef, cdgh)

        w0 = shaExtendWords(w0, w1, w2, w3)
        shaRoundWords(w0, Slice.loadAt!{Simd.U32x4}(K, 48), abef, cdgh)
        w1 = shaExtendWords(w1, w2, w3, w0)
        shaRoundWords(w1, Slice.loadAt!{Simd.U32x4}(K, 52), abef, cdgh)
        w2 = shaExtendWords(w2, w3, w0, w1)
        shaRoundWords(w2, Slice.loadAt!{Simd.U32x4}(K, 56), abef, cdgh)
        w3 = shaExtendWords(w3, w0, w1, w2)
        shaRoundWords(w3, Slice.loadAt!{Simd.U32x4}(K, 60), abef, cdgh)

        deref abef += savedAbef
        deref cdgh += savedCdgh
    }

    // Both message blocks start from the same keyed prefix.
    #[Swag.NoInline]
    internal func compressShaDigestPair(prefix: *const ([2] Math.Simd.U32x4),
                                        digest: *const ([2][2] Math.Simd.U32x4),
                                        third,
                                        fourth: Math.Simd.U32x4)->[2][2] Math.Simd.U32x4
    {
        using Math

        let abef      = (deref prefix)[0]
        let cdgh      = (deref prefix)[1]
        var leftAbef  = abef
        var leftCdgh  = cdgh
        var rightAbef = abef
        var rightCdgh = cdgh
        var left0     = (deref digest)[0][0]
        var left1     = (deref digest)[0][1]
        var left2     = third
        var left3     = fourth
        var right0    = (deref digest)[1][0]
        var right1    = (deref digest)[1][1]
        var right2    = third
        var right3    = fourth

        let constants0 = Slice.loadAt!{Simd.U32x4}(K, 0)
        shaRoundWords(left0, constants0, ref leftAbef, ref leftCdgh)
        shaRoundWords(right0, constants0, ref rightAbef, ref rightCdgh)
        let constants1 = Slice.loadAt!{Simd.U32x4}(K, 4)
        shaRoundWords(left1, constants1, ref leftAbef, ref leftCdgh)
        shaRoundWords(right1, constants1, ref rightAbef, ref rightCdgh)
        let constants2 = Slice.loadAt!{Simd.U32x4}(K, 8)
        shaRoundWords(left2, constants2, ref leftAbef, ref leftCdgh)
        shaRoundWords(right2, constants2, ref rightAbef, ref rightCdgh)
        let constants3 = Slice.loadAt!{Simd.U32x4}(K, 12)
        shaRoundWords(left3, constants3, ref leftAbef, ref leftCdgh)
        shaRoundWords(right3, constants3, ref rightAbef, ref rightCdgh)

        left0  = shaExtendWords(left0, left1, left2, left3)
        right0 = shaExtendWords(right0, right1, right2, right3)
        let constants4 = Slice.loadAt!{Simd.U32x4}(K, 16)
        shaRoundWords(left0, constants4, ref leftAbef, ref leftCdgh)
        shaRoundWords(right0, constants4, ref rightAbef, ref rightCdgh)
        left1  = shaExtendWords(left1, left2, left3, left0)
        right1 = shaExtendWords(right1, right2, right3, right0)
        let constants5 = Slice.loadAt!{Simd.U32x4}(K, 20)
        shaRoundWords(left1, constants5, ref leftAbef, ref leftCdgh)
        shaRoundWords(right1, constants5, ref rightAbef, ref rightCdgh)
        left2  = shaExtendWords(left2, left3, left0, left1)
        right2 = shaExtendWords(right2, right3, right0, right1)
        let constants6 = Slice.loadAt!{Simd.U32x4}(K, 24)
        shaRoundWords(left2, constants6, ref leftAbef, ref leftCdgh)
        shaRoundWords(right2, constants6, ref rightAbef, ref rightCdgh)
        left3  = shaExtendWords(left3, left0, left1, left2)
        right3 = shaExtendWords(right3, right0, right1, right2)
        let constants7 = Slice.loadAt!{Simd.U32x4}(K, 28)
        shaRoundWords(left3, constants7, ref leftAbef, ref leftCdgh)
        shaRoundWords(right3, constants7, ref rightAbef, ref rightCdgh)

        left0  = shaExtendWords(left0, left1, left2, left3)
        right0 = shaExtendWords(right0, right1, right2, right3)
        let constants8 = Slice.loadAt!{Simd.U32x4}(K, 32)
        shaRoundWords(left0, constants8, ref leftAbef, ref leftCdgh)
        shaRoundWords(right0, constants8, ref rightAbef, ref rightCdgh)
        left1  = shaExtendWords(left1, left2, left3, left0)
        right1 = shaExtendWords(right1, right2, right3, right0)
        let constants9 = Slice.loadAt!{Simd.U32x4}(K, 36)
        shaRoundWords(left1, constants9, ref leftAbef, ref leftCdgh)
        shaRoundWords(right1, constants9, ref rightAbef, ref rightCdgh)
        left2  = shaExtendWords(left2, left3, left0, left1)
        right2 = shaExtendWords(right2, right3, right0, right1)
        let constants10 = Slice.loadAt!{Simd.U32x4}(K, 40)
        shaRoundWords(left2, constants10, ref leftAbef, ref leftCdgh)
        shaRoundWords(right2, constants10, ref rightAbef, ref rightCdgh)
        left3  = shaExtendWords(left3, left0, left1, left2)
        right3 = shaExtendWords(right3, right0, right1, right2)
        let constants11 = Slice.loadAt!{Simd.U32x4}(K, 44)
        shaRoundWords(left3, constants11, ref leftAbef, ref leftCdgh)
        shaRoundWords(right3, constants11, ref rightAbef, ref rightCdgh)

        left0  = shaExtendWords(left0, left1, left2, left3)
        right0 = shaExtendWords(right0, right1, right2, right3)
        let constants12 = Slice.loadAt!{Simd.U32x4}(K, 48)
        shaRoundWords(left0, constants12, ref leftAbef, ref leftCdgh)
        shaRoundWords(right0, constants12, ref rightAbef, ref rightCdgh)
        left1  = shaExtendWords(left1, left2, left3, left0)
        right1 = shaExtendWords(right1, right2, right3, right0)
        let constants13 = Slice.loadAt!{Simd.U32x4}(K, 52)
        shaRoundWords(left1, constants13, ref leftAbef, ref leftCdgh)
        shaRoundWords(right1, constants13, ref rightAbef, ref rightCdgh)
        left2  = shaExtendWords(left2, left3, left0, left1)
        right2 = shaExtendWords(right2, right3, right0, right1)
        let constants14 = Slice.loadAt!{Simd.U32x4}(K, 56)
        shaRoundWords(left2, constants14, ref leftAbef, ref leftCdgh)
        shaRoundWords(right2, constants14, ref rightAbef, ref rightCdgh)
        left3  = shaExtendWords(left3, left0, left1, left2)
        right3 = shaExtendWords(right3, right0, right1, right2)
        let constants15 = Slice.loadAt!{Simd.U32x4}(K, 60)
        shaRoundWords(left3, constants15, ref leftAbef, ref leftCdgh)
        shaRoundWords(right3, constants15, ref rightAbef, ref rightCdgh)

        return [[leftAbef, leftCdgh], [rightAbef, rightCdgh]]
    }

    mtd transformShaExtensions(blocks: [..] const u8)
    {
        using Math

        // The SHA rounds consume two halves in reverse lane order.
        let abcd = Slice.loadAt!{Simd.U32x4}(.state, 0)
        let efgh = Slice.loadAt!{Simd.U32x4}(.state, 4)
        var abef = Simd.permute2(abcd, efgh, cast(Simd.U32x4, [5_u32, 4, 1, 0]))
        var cdgh = Simd.permute2(abcd, efgh, cast(Simd.U32x4, [7_u32, 6, 3, 2]))
        for i in blocks.count / ShaBlockSize
        {
            let block = blocks[i * ShaBlockSize until (i + 1) * ShaBlockSize]
            let w0    = Math.byteSwap(Slice.loadAt!{Simd.U32x4}(block, 0))
            let w1    = Math.byteSwap(Slice.loadAt!{Simd.U32x4}(block, 16))
            let w2    = Math.byteSwap(Slice.loadAt!{Simd.U32x4}(block, 32))
            let w3    = Math.byteSwap(Slice.loadAt!{Simd.U32x4}(block, 48))
            compressShaWords(ref abef, ref cdgh, w0, w1, w2, w3)
        }

        Slice.storeAt(.state, 0, Simd.permute2(abef, cdgh, cast(Simd.U32x4, [3_u32, 2, 7, 6])))
        Slice.storeAt(.state, 4, Simd.permute2(abef, cdgh, cast(Simd.U32x4, [1_u32, 0, 5, 4])))
    }

    mtd transformPortable(block: [..] const u8)
    {
        using Math

        #[Swag.Inline]
        func smallSigma1(words: Simd.U32x4)->Simd.U32x4
        {
            return Swag.ror(words, 17_u8) ^ Swag.ror(words, 19_u8) ^ (words >> 10)
        }

        #[Swag.Inline]
        func expandSchedule(oldest, older, newer, newest: Simd.U32x4)->Simd.U32x4
        {
            let zero     = Simd.splat(0_u32)
            let x        = Swag.vecAlign(oldest, older, 4)
            let sigma0   = Swag.ror(x, 7_u8) ^ Swag.ror(x, 18_u8) ^ (x >> 3)
            let previous = Swag.vecAlign(newest, zero, 8)
            let partial  = oldest + sigma0 + Swag.vecAlign(newer, newest, 4) + smallSigma1(previous)

            // The final two words also use the first two newly computed words.
            return partial + Swag.vecAlign(zero, smallSigma1(partial), 8)
        }

        var words0 = Math.bigEndianToNative(Slice.loadAt!{Simd.U32x4}(block, 0))
        var words1 = Math.bigEndianToNative(Slice.loadAt!{Simd.U32x4}(block, 16))
        var words2 = Math.bigEndianToNative(Slice.loadAt!{Simd.U32x4}(block, 32))
        var words3 = Math.bigEndianToNative(Slice.loadAt!{Simd.U32x4}(block, 48))

        var a = .state[0]
        var b = .state[1]
        var c = .state[2]
        var d = .state[3]
        var e = .state[4]
        var f = .state[5]
        var g = .state[6]
        var h = .state[7]

        // Two groups restore the roles of the eight chaining words.
        #[Swag.Mixin]
        func runFour(words: Simd.U32x4, a, b, c, d, e, f, g, h: *u32)
        {
            scope
            {
                let first0 = deref h + Sha256.ep1(deref e) + Sha256.ch(deref e, deref f, deref g) + words[0]
                deref d += first0
                deref h = first0 + Sha256.ep0(deref a) + Sha256.maj(deref a, deref b, deref c)

                let first1 = deref g + Sha256.ep1(deref d) + Sha256.ch(deref d, deref e, deref f) + words[1]
                deref c += first1
                deref g = first1 + Sha256.ep0(deref h) + Sha256.maj(deref h, deref a, deref b)

                let first2 = deref f + Sha256.ep1(deref c) + Sha256.ch(deref c, deref d, deref e) + words[2]
                deref b += first2
                deref f = first2 + Sha256.ep0(deref g) + Sha256.maj(deref g, deref h, deref a)

                let first3 = deref e + Sha256.ep1(deref b) + Sha256.ch(deref b, deref c, deref d) + words[3]
                deref a += first3
                deref e = first3 + Sha256.ep0(deref f) + Sha256.maj(deref f, deref g, deref h)
            }
        }

        runFour(words0 + Slice.loadAt!{Simd.U32x4}(K, 0), ref a, ref b, ref c, ref d, ref e, ref f, ref g, ref h)
        runFour(words1 + Slice.loadAt!{Simd.U32x4}(K, 4), ref e, ref f, ref g, ref h, ref a, ref b, ref c, ref d)
        runFour(words2 + Slice.loadAt!{Simd.U32x4}(K, 8), ref a, ref b, ref c, ref d, ref e, ref f, ref g, ref h)
        runFour(words3 + Slice.loadAt!{Simd.U32x4}(K, 12), ref e, ref f, ref g, ref h, ref a, ref b, ref c, ref d)

        for scheduleGroup in 3
        {
            let index = 16 + scheduleGroup * 16
            words0 = expandSchedule(words0, words1, words2, words3)
            runFour(words0 + Slice.loadAt!{Simd.U32x4}(K, index), ref a, ref b, ref c, ref d, ref e, ref f, ref g, ref h)
            words1 = expandSchedule(words1, words2, words3, words0)
            runFour(words1 + Slice.loadAt!{Simd.U32x4}(K, index + 4), ref e, ref f, ref g, ref h, ref a, ref b, ref c, ref d)
            words2 = expandSchedule(words2, words3, words0, words1)
            runFour(words2 + Slice.loadAt!{Simd.U32x4}(K, index + 8), ref a, ref b, ref c, ref d, ref e, ref f, ref g, ref h)
            words3 = expandSchedule(words3, words0, words1, words2)
            runFour(words3 + Slice.loadAt!{Simd.U32x4}(K, index + 12), ref e, ref f, ref g, ref h, ref a, ref b, ref c, ref d)
        }

        .state[0] += a
        .state[1] += b
        .state[2] += c
        .state[3] += d
        .state[4] += e
        .state[5] += f
        .state[6] += g
        .state[7] += h
    }
}

public impl Sha256
{
    // Stores a SHA-256 digest as eight 32-bit words.
    alias Digest = [8] u32

    // Finalizes the current sequence and returns its 256-bit digest.
    //
    // Call [[reset]] before reusing this value after finalization.
    mtd finalize()->Digest
    {
        finalizeShaBlocks(me)
        return .state
    }

    // Resets the sequence to the standard SHA-256 initial state.
    mtd reset()
    {
        Swag.init(me, 1)
    }

    // Includes `buffer` in the running digest.
    mtd update(buffer: [..] const u8)
    {
        updateShaBlocks(me, buffer)
    }

    // Computes the SHA-256 digest of `buffer` in one operation.
    func compute(buffer: [..] const u8)->Digest
    {
        var hash: Sha256
        computeShaBlocks(ref hash, buffer)
        return hash.state
    }
}

// Computes a SHA-224 digest incrementally.
public struct Sha224
{
    private core:        Sha256
    private initialized: bool
}

impl Sha224
{
    #[Swag.Inline]
    mtd const hmacPrefixState()->*const ([8] u32) => ref .core.state

    #[Swag.Inline]
    mtd finishHmacInner()->[..] const u32 => .core.finishHmacInner()

    #[Swag.Inline]
    mtd finishHmacOuter(digest: [..] const u32)->[..] const u32 => .core.finishHmacOuter!{7}(digest)

    // SHA-224 keeps the first seven words of the SHA-256 state.
    #[Swag.Inline]
    mtd const digest()->Digest => Slice.loadAt!{Digest}(.core.state)
}

public impl Sha224
{
    // Stores a SHA-224 digest as seven 32-bit words in digest order.
    alias Digest = [7] u32

    // Resets the sequence to the SHA-224 initial state.
    mtd reset()
    {
        .core.reset()
        .core.state = [0xC1059ED8, 0x367CD507, 0x3070DD17, 0xF70E5939,
                       0xFFC00B31, 0x68581511, 0x64F98FA7, 0xBEFA4FA4]
        .initialized = true
    }

    // Includes `buffer` in the running digest.
    mtd update(buffer: [..] const u8)
    {
        if not .initialized
        {
            .reset()
        }

        .core.update(buffer)
    }

    // Clears the current sequence state.
    mtd clear()
    {
        Crypto.secureClear(me)
    }

    // Finalizes the current sequence and returns its 224-bit digest.
    mtd finalize()->Digest
    {
        if not .initialized
        {
            .reset()
        }

        finalizeShaBlocks(ref .core)
        return .digest()
    }

    // Computes the SHA-224 digest of `buffer` in one operation.
    func compute(buffer: [..] const u8)->Digest
    {
        var hash: Sha224
        hash.reset()
        computeShaBlocks(ref hash.core, buffer)
        return hash.digest()
    }
}
