#global namespace Hash
#global #[Swag.Safety(.Overflow, false)]
#global #[Swag.StrictSafety, Swag.NeverLocks]

// Computes an MD5 digest incrementally.
//
// MD5 is suitable for compatibility and non-adversarial-regular checksums only. Do not
// use it for passwords, signatures, or other security-sensitive verification.
public struct Md5
{
    internal
    {
        state:  [4] u32 = [0x67452301, 0xEFCDAB89, 0x98BADCFE, 0x10325476]
        length: u64
        buffer: [64] u8
    }
}

public impl Md5
{
    // Holds a 128-bit MD5 digest.
    alias Digest = [16] u8

    // Finalizes the current sequence and returns its 128-bit digest.
    //
    // Call [[reset]] before reusing this value after finalization.
    mtd finalize()->Digest
    {
        var used = .length % BlockSize
        .buffer[used] = 0x80
        used += 1
        if used > LengthOffset
        {
            Slice.clear(.buffer[used until BlockSize])
            transform(.state, .buffer)
            used = 0
        }

        Slice.clear(.buffer[used until LengthOffset])
        Math.writeLittleEndian!{u64}(.buffer, LengthOffset, .length * 8)
        transform(.state, .buffer)
        return encodeDigest(.state)
    }

    // Resets the sequence to the standard MD5 initial state.
    mtd reset()
    {
        Swag.init(me, 1)
    }

    // Includes `data` in the running digest.
    mtd update(data: [..] const u8)
    {
        var input     = data
        var remaining = data.count
        var used      = .length % BlockSize
        .length += remaining
        if used and remaining >= BlockSize - used
        {
            let copied = BlockSize - used
            Slice.copy(.buffer[used until used + copied], input[until copied])
            transform(.state, .buffer)
            input     = input[copied until]
            remaining -= copied
            used      = 0
        }

        let blocks = remaining / BlockSize
        if blocks
        {
            transform(.state, input[until blocks * BlockSize])
            input     = input[blocks * BlockSize until]
            remaining -= blocks * BlockSize
        }

        Slice.copy(.buffer[used until used + remaining], input)
    }

    // Computes the MD5 digest of `buffer` in one operation.
    func compute(buffer: [..] const u8)->Digest
    {
        var hash: Md5
        if buffer.count >= BlockSize + LengthOffset
        {
            hash.update(buffer)
            return hash.finalize()
        }

        // Batch the input and final padded blocks through one transform call.
        var padded: [BlockSize * 2] u8
        if buffer.count
        {
            Slice.copy(padded[until buffer.count], buffer)
        }

        padded[buffer.count] = 0x80
        let blocks = padded[until buffer.count < LengthOffset ? BlockSize : 2 * BlockSize]
        Math.writeLittleEndian!{u64}(blocks, blocks.count - #sizeof(u64), buffer.count * 8)
        transform(hash.state, blocks)
        return encodeDigest(hash.state)
    }

    // Formats `digest` as 32 uppercase hexadecimal digits.
    func toString(digest: Digest)->String
    {
        const CONV = "0123456789ABCDEF"

        var result: #returntype
        result.reserve(33)

        for v in digest
        {
            result += CONV[v >> 4]
            result += CONV[v & 0x0F]
        }

        return result
    }
}

impl Md5
{
    const BlockSize = 64_u64

    // A message of this size or more needs a second block for its length.
    const LengthOffset = 56_u64

    #[Swag.Inline]
    func f1(x, y, z: u32)->u32 => (x & y) | (~x & z)

    #[Swag.Inline]
    func f2(x, y, z: u32)->u32 => (x & z) | (y & ~z)

    #[Swag.Inline]
    func f3(x, y, z: u32)->u32 => x ^ (y ^ z)

    #[Swag.Inline]
    func f4(x, y, z: u32)->u32 => y ^ (x | ~z)

    #[Swag.Inline]
    func ff1(a, b, c, d, x: u32, shift: u8, constant: u32)->u32 => b + Math.rol((a + x + constant) + f1(b, c, d), shift)

    #[Swag.Inline]
    func ff2(a, b, c, d, x: u32, shift: u8, constant: u32)->u32 => b + Math.rol((a + x + constant) + f2(b, c, d), shift)

    #[Swag.Inline]
    func ff3(a, b, c, d, x: u32, shift: u8, constant: u32)->u32 => b + Math.rol((a + x + constant) + f3(b, c, d), shift)

    #[Swag.Inline]
    func ff4(a, b, c, d, x: u32, shift: u8, constant: u32)->u32 => b + Math.rol((a + x + constant) + f4(b, c, d), shift)

    #[Swag.Inline]
    func loadWord(block: [..] const u8, index: u32)->u32 => Math.readLittleEndian!{u32}(block, index * #sizeof(u32))

    func transform(state: [4] u32, blocks: [..] const u8)
    {
        var a = state[0]
        var b = state[1]
        var c = state[2]
        var d = state[3]
        for index in blocks.count / BlockSize
        {
            let startA = a
            let startB = b
            let startC = c
            let startD = d
            let x      = blocks[index * BlockSize until (index + 1) * BlockSize]

            // Round 1
            a = ff1(a, b, c, d, loadWord(x, 0), 7, 0xD76AA478)       // 1
            d = ff1(d, a, b, c, loadWord(x, 1), 12, 0xE8C7B756)      // 2
            c = ff1(c, d, a, b, loadWord(x, 2), 17, 0x242070DB)      // 3
            b = ff1(b, c, d, a, loadWord(x, 3), 22, 0xC1BDCEEE)      // 4
            a = ff1(a, b, c, d, loadWord(x, 4), 7, 0xF57C0FAF)       // 5
            d = ff1(d, a, b, c, loadWord(x, 5), 12, 0x4787C62A)      // 6
            c = ff1(c, d, a, b, loadWord(x, 6), 17, 0xA8304613)      // 7
            b = ff1(b, c, d, a, loadWord(x, 7), 22, 0xFD469501)      // 8
            a = ff1(a, b, c, d, loadWord(x, 8), 7, 0x698098D8)       // 9
            d = ff1(d, a, b, c, loadWord(x, 9), 12, 0x8B44F7AF)      // 10
            c = ff1(c, d, a, b, loadWord(x, 10), 17, 0xFFFF5BB1)     // 11
            b = ff1(b, c, d, a, loadWord(x, 11), 22, 0x895CD7BE)     // 12
            a = ff1(a, b, c, d, loadWord(x, 12), 7, 0x6B901122)      // 13
            d = ff1(d, a, b, c, loadWord(x, 13), 12, 0xFD987193)     // 14
            c = ff1(c, d, a, b, loadWord(x, 14), 17, 0xA679438E)     // 15
            b = ff1(b, c, d, a, loadWord(x, 15), 22, 0x49B40821)     // 16

            // Round 2
            a = ff2(a, b, c, d, loadWord(x, 1), 5, 0xF61E2562)       // 17
            d = ff2(d, a, b, c, loadWord(x, 6), 9, 0xC040B340)       // 18
            c = ff2(c, d, a, b, loadWord(x, 11), 14, 0x265E5A51)     // 19
            b = ff2(b, c, d, a, loadWord(x, 0), 20, 0xE9B6C7AA)      // 20
            a = ff2(a, b, c, d, loadWord(x, 5), 5, 0xD62F105D)       // 21
            d = ff2(d, a, b, c, loadWord(x, 10), 9, 0x2441453)       // 22
            c = ff2(c, d, a, b, loadWord(x, 15), 14, 0xD8A1E681)     // 23
            b = ff2(b, c, d, a, loadWord(x, 4), 20, 0xE7D3FBC8)      // 24
            a = ff2(a, b, c, d, loadWord(x, 9), 5, 0x21E1CDE6)       // 25
            d = ff2(d, a, b, c, loadWord(x, 14), 9, 0xC33707D6)      // 26
            c = ff2(c, d, a, b, loadWord(x, 3), 14, 0xF4D50D87)      // 27
            b = ff2(b, c, d, a, loadWord(x, 8), 20, 0x455A14ED)      // 28
            a = ff2(a, b, c, d, loadWord(x, 13), 5, 0xA9E3E905)      // 29
            d = ff2(d, a, b, c, loadWord(x, 2), 9, 0xFCEFA3F8)       // 30
            c = ff2(c, d, a, b, loadWord(x, 7), 14, 0x676F02D9)      // 31
            b = ff2(b, c, d, a, loadWord(x, 12), 20, 0x8D2A4C8A)     // 32

            // Round 3
            a = ff3(a, b, c, d, loadWord(x, 5), 4, 0xFFFA3942)       // 33
            d = ff3(d, a, b, c, loadWord(x, 8), 11, 0x8771F681)      // 34
            c = ff3(c, d, a, b, loadWord(x, 11), 16, 0x6D9D6122)     // 35
            b = ff3(b, c, d, a, loadWord(x, 14), 23, 0xFDE5380C)     // 36
            a = ff3(a, b, c, d, loadWord(x, 1), 4, 0xA4BEEA44)       // 37
            d = ff3(d, a, b, c, loadWord(x, 4), 11, 0x4BDECFA9)      // 38
            c = ff3(c, d, a, b, loadWord(x, 7), 16, 0xF6BB4B60)      // 39
            b = ff3(b, c, d, a, loadWord(x, 10), 23, 0xBEBFBC70)     // 40
            a = ff3(a, b, c, d, loadWord(x, 13), 4, 0x289B7EC6)      // 41
            d = ff3(d, a, b, c, loadWord(x, 0), 11, 0xEAA127FA)      // 42
            c = ff3(c, d, a, b, loadWord(x, 3), 16, 0xD4EF3085)      // 43
            b = ff3(b, c, d, a, loadWord(x, 6), 23, 0x4881D05)       // 44
            a = ff3(a, b, c, d, loadWord(x, 9), 4, 0xD9D4D039)       // 45
            d = ff3(d, a, b, c, loadWord(x, 12), 11, 0xE6DB99E5)     // 46
            c = ff3(c, d, a, b, loadWord(x, 15), 16, 0x1FA27CF8)     // 47
            b = ff3(b, c, d, a, loadWord(x, 2), 23, 0xC4AC5665)      // 48

            // Round 4
            a = ff4(a, b, c, d, loadWord(x, 0), 6, 0xF4292244)       // 49
            d = ff4(d, a, b, c, loadWord(x, 7), 10, 0x432AFF97)      // 50
            c = ff4(c, d, a, b, loadWord(x, 14), 15, 0xAB9423A7)     // 51
            b = ff4(b, c, d, a, loadWord(x, 5), 21, 0xFC93A039)      // 52
            a = ff4(a, b, c, d, loadWord(x, 12), 6, 0x655B59C3)      // 53
            d = ff4(d, a, b, c, loadWord(x, 3), 10, 0x8F0CCC92)      // 54
            c = ff4(c, d, a, b, loadWord(x, 10), 15, 0xFFEFF47D)     // 55
            b = ff4(b, c, d, a, loadWord(x, 1), 21, 0x85845DD1)      // 56
            a = ff4(a, b, c, d, loadWord(x, 8), 6, 0x6FA87E4F)       // 57
            d = ff4(d, a, b, c, loadWord(x, 15), 10, 0xFE2CE6E0)     // 58
            c = ff4(c, d, a, b, loadWord(x, 6), 15, 0xA3014314)      // 59
            b = ff4(b, c, d, a, loadWord(x, 13), 21, 0x4E0811A1)     // 60
            a = ff4(a, b, c, d, loadWord(x, 4), 6, 0xF7537E82)       // 61
            d = ff4(d, a, b, c, loadWord(x, 11), 10, 0xBD3AF235)     // 62
            c = ff4(c, d, a, b, loadWord(x, 2), 15, 0x2AD7D2BB)      // 63
            b = ff4(b, c, d, a, loadWord(x, 9), 21, 0xEB86D391)      // 64

            a += startA
            b += startB
            c += startC
            d += startD
        }

        state[0] = a
        state[1] = b
        state[2] = c
        state[3] = d
    }

    #[Swag.Inline]
    func encodeDigest(input: [4] u32)->Digest
    {
        using Math
        var result: #returntype
        Slice.storeAt(result, 0, Math.nativeToLittleEndian(Slice.loadAt!{Simd.U32x4}(input)))
        return result
    }
}
