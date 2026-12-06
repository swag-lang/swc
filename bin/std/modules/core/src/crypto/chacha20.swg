#global public
#global namespace Crypto

using Math

// Size in bytes of a ChaCha20 key.
const ChaCha20KeySize = 32

// Size in bytes of an IETF ChaCha20 nonce.
const ChaCha20NonceSize = 12

// Size in bytes of one ChaCha20 key-stream block.
const ChaCha20BlockSize = 64

internal func chacha20BuffersOverlap(input: [..] const u8, output: [..] u8)->bool
{
    if not input.count or not output.count
    {
        return false
    }

    let source      = cast(u64, input.buffer)
    let destination = cast(u64, output.buffer)
    return source <= destination ? destination - source < input.count : source - destination < output.count
}

internal func chacha20HasPartialOverlap(input: [..] const u8, output: [..] u8)->bool
{
    return chacha20BuffersOverlap(input, output) and input.buffer != output.buffer
}

// Reads a little-endian word without assuming byte-buffer alignment.
#[Swag.Inline]
private func load32(data: [*] const u8)->u32
{
    var value: u32
    Memory.copy(cast([*] void, ref value), cast([*] const void, data), #sizeof(value))
    return Math.littleEndianToNative(value)
}

private const ChaChaConstants = cast(Simd.U32x4, [0x61707865_u32, 0x3320646E, 0x79622D32, 0x6B206574])

#[Swag.Inline]
private func swapWordBytesOnBigEndian(bytes: Simd.U8x16)->Simd.U8x16
{
    #static if BIG_ENDIAN
    {
        const order = cast(Simd.U8x16, [3_u8, 2, 1, 0, 7, 6, 5, 4, 11, 10, 9, 8, 15, 14, 13, 12])
        return Simd.permute(bytes, order)
    }
    else
    {
        return bytes
    }
}

#[Swag.Inline]
private func rotate32By16(value: Simd.U32x4)->Simd.U32x4
{
    #static if BIG_ENDIAN
    {
        return Math.rol(value, 16)
    }
    else
    {
        const order = cast(Simd.U8x16, [2_u8, 3, 0, 1, 6, 7, 4, 5, 10, 11, 8, 9, 14, 15, 12, 13])
        return cast #bit (Simd.U32x4, Simd.permute(cast #bit (Simd.U8x16, value), order))
    }
}

// Operates on the four vector registers a, b, c and d at the call site.
#[Swag.Mixin]
private func quarterRoundLanes()
{
    a += b
    d = rotate32By16(d ^ a)
    c += d
    b = Math.rol(b ^ c, 12)
    a += b
    d = Math.rol(d ^ a, 8)
    c += d
    b = Math.rol(b ^ c, 7)
}

#[Swag.Inline]
private func roundRows(rows: *[4] Simd.U32x4)
{
    const left1 = cast(Simd.U32x4, [1_u32, 2, 3, 0])
    const left2 = cast(Simd.U32x4, [2_u32, 3, 0, 1])
    const left3 = cast(Simd.U32x4, [3_u32, 0, 1, 2])
    var a = (deref rows)[0]
    var b = (deref rows)[1]
    var c = (deref rows)[2]
    var d = (deref rows)[3]
    for 10
    {
        quarterRoundLanes()

        // Rotate the rows so each lane sees one diagonal, then restore the column order.
        b = Simd.permute(b, left1)
        c = Simd.permute(c, left2)
        d = Simd.permute(d, left3)
        quarterRoundLanes()
        b = Simd.permute(b, left3)
        c = Simd.permute(c, left2)
        d = Simd.permute(d, left1)
    }

    (deref rows)[0] = a
    (deref rows)[1] = b
    (deref rows)[2] = c
    (deref rows)[3] = d
}

#[Swag.Inline]
private func loadChaChaKeyRows(key: [*] const u8, rows: *[4] Simd.U32x4)
{
    (deref rows)[0] = ChaChaConstants
    (deref rows)[1] = cast #bit(Simd.U32x4, swapWordBytesOnBigEndian(Simd.load(key)))
    (deref rows)[2] = cast #bit(Simd.U32x4, swapWordBytesOnBigEndian(Simd.load(key + 16)))
}

// Produces one IETF ChaCha20 key-stream block for `counter`.
//
// Fails with [[Core.Errors.BadParameterError]] when `key` does not hold 32 bytes or `nonce` 12.
func chacha20Block(key: [..] const u8, counter: u32, nonce: [..] const u8)->[ChaCha20BlockSize] u8 fail
{
    if key.count != ChaCha20KeySize
    {
        fail Errors.BadParameterError{"ChaCha20 needs a 32-byte key"}
    }

    if nonce.count != ChaCha20NonceSize
    {
        fail Errors.BadParameterError{"ChaCha20 needs a 12-byte nonce"}
    }

    var initial: [4] Simd.U32x4
    loadChaChaKeyRows(key.buffer, ref initial)
    initial[3] = cast(Simd.U32x4,
                      [counter, load32(nonce.buffer), load32(nonce.buffer + 4), load32(nonce.buffer + 8)])

    var state = initial
    roundRows(ref state)

    var result: #returntype
    for i in 4
    {
        let words = cast #bit (Simd.U8x16, state[i] + initial[i])
        Simd.store(result.buffer + i * #sizeof(Simd.U8x16), swapWordBytesOnBigEndian(words))
    }

    secureClear(initial)
    secureClear(state)
    return result
}

// Derives the XChaCha20 subkey from a 32-byte key and the first 16 nonce bytes.
internal func hchacha20(key: [..] const u8, nonce: [..] const u8)->[ChaCha20KeySize] u8 fail
{
    if key.count != ChaCha20KeySize
    {
        fail Errors.BadParameterError{"HChaCha20 needs a 32-byte key"}
    }

    if nonce.count != 16
    {
        fail Errors.BadParameterError{"HChaCha20 needs a 16-byte nonce"}
    }

    var state: [4] Simd.U32x4
    state[0] = ChaChaConstants
    state[1] = cast #bit (Simd.U32x4, swapWordBytesOnBigEndian(Simd.load(key.buffer)))
    state[2] = cast #bit (Simd.U32x4, swapWordBytesOnBigEndian(Simd.load(key.buffer + 16)))
    state[3] = cast #bit (Simd.U32x4, swapWordBytesOnBigEndian(Simd.load(nonce.buffer)))
    roundRows(ref state)

    var subkey: #returntype
    Simd.store(subkey.buffer, swapWordBytesOnBigEndian(cast #bit (Simd.U8x16, state[0])))
    Simd.store(subkey.buffer + 16, swapWordBytesOnBigEndian(cast #bit (Simd.U8x16, state[3])))
    secureClear(state)
    return subkey
}

#[Swag.Mixin]
private func quarterRoundPair()
{
    a += b
    e += f
    d = rotate32By16(d ^ a)
    h = rotate32By16(h ^ e)
    c += d
    g += h
    b = Math.rol(b ^ c, 12)
    f = Math.rol(f ^ g, 12)
    a += b
    e += f
    d = Math.rol(d ^ a, 8)
    h = Math.rol(h ^ e, 8)
    c += d
    g += h
    b = Math.rol(b ^ c, 7)
    f = Math.rol(f ^ g, 7)
}

#[Swag.Inline]
private func roundRowsPair(zero, first: *[4] Simd.U32x4)
{
    const left1 = cast(Simd.U32x4, [1_u32, 2, 3, 0])
    const left2 = cast(Simd.U32x4, [2_u32, 3, 0, 1])
    const left3 = cast(Simd.U32x4, [3_u32, 0, 1, 2])
    var a = (deref zero)[0]
    var b = (deref zero)[1]
    var c = (deref zero)[2]
    var d = (deref zero)[3]
    var e = (deref first)[0]
    var f = (deref first)[1]
    var g = (deref first)[2]
    var h = (deref first)[3]
    for 10
    {
        quarterRoundPair()
        b = Simd.permute(b, left1)
        c = Simd.permute(c, left2)
        d = Simd.permute(d, left3)
        f = Simd.permute(f, left1)
        g = Simd.permute(g, left2)
        h = Simd.permute(h, left3)
        quarterRoundPair()
        b = Simd.permute(b, left3)
        c = Simd.permute(c, left2)
        d = Simd.permute(d, left1)
        f = Simd.permute(f, left3)
        g = Simd.permute(g, left2)
        h = Simd.permute(h, left1)
    }

    (deref zero)[0]  = a
    (deref zero)[1]  = b
    (deref zero)[2]  = c
    (deref zero)[3]  = d
    (deref first)[0] = e
    (deref first)[1] = f
    (deref first)[2] = g
    (deref first)[3] = h
}

// Produces the Poly1305 key and ciphertext for a short AEAD message.
internal func chacha20SealShort(key, nonce, plaintext: [..] const u8, ciphertext: [..] u8, authKey: *[Poly1305KeySize] u8) fail
{
    if key.count != ChaCha20KeySize
    {
        fail Errors.BadParameterError{"ChaCha20 needs a 32-byte key"}
    }

    if nonce.count != ChaCha20NonceSize
    {
        fail Errors.BadParameterError{"ChaCha20 needs a 12-byte nonce"}
    }

    if plaintext.count > ChaCha20BlockSize
    {
        chacha20XorBatches!{true}(key, nonce, 0, plaintext.buffer, ciphertext.buffer, 1, plaintext.count, (deref authKey).buffer)
        return
    }

    var scratch: struct
    {
        initial, zero, first: [4] Simd.U32x4
        tail: [16] u8
    }

    with scratch
    {
        loadChaChaKeyRows(key.buffer, ref .initial)
        .initial[3] = cast(Simd.U32x4, [0_u32, load32(nonce.buffer), load32(nonce.buffer + 4), load32(nonce.buffer + 8)])
        let counterStep = cast(Simd.U32x4, [1_u32, 0, 0, 0])
        .zero     = .initial
        .first    = .initial
        .first[3] += counterStep
        roundRowsPair(ref .zero, ref .first)
        .first[3] += counterStep

        for row in Poly1305KeySize / #sizeof(Simd.U8x16)
        {
            let stream = swapWordBytesOnBigEndian(cast #bit(Simd.U8x16, .zero[row] + .initial[row]))
            Simd.store((deref authKey).buffer + row * #sizeof(Simd.U8x16), stream)
        }

        let rowCount = plaintext.count / #sizeof(Simd.U8x16)
        for row in rowCount
        {
            let offset = row * #sizeof(Simd.U8x16)
            let stream = swapWordBytesOnBigEndian(cast #bit(Simd.U8x16, .first[row] + .initial[row]))
            Simd.store(ciphertext.buffer + offset, Simd.load(plaintext.buffer + offset) ^ stream)
        }

        let remaining = plaintext.count % #sizeof(Simd.U8x16)
        if remaining
        {
            let offset = rowCount * #sizeof(Simd.U8x16)
            let stream = swapWordBytesOnBigEndian(cast #bit(Simd.U8x16, .first[rowCount] + .initial[rowCount]))
            Simd.store(.tail.buffer, stream)
            for byte in remaining
            {
                ciphertext.buffer[offset + byte] = plaintext.buffer[offset + byte] ^ .tail[byte]
            }
        }
    }

    secureClear(Swag.makeSlice(ref scratch, 1))
}

#[Swag.Inline]
private func xorRows(initial, state: *const ([4] Simd.U32x4), source: [*] const u8, destination: [*] u8, length: u64, tail: *[16] u8)
{
    let rowCount = length / #sizeof(Simd.U8x16)
    for row in rowCount
    {
        let offset = row * #sizeof(Simd.U8x16)
        let stream = swapWordBytesOnBigEndian(cast #bit(Simd.U8x16, (deref state)[row] + (deref initial)[row]))
        Simd.store(destination + offset, Simd.load(source + offset) ^ stream)
    }

    let remaining = length % #sizeof(Simd.U8x16)
    if remaining
    {
        let offset = rowCount * #sizeof(Simd.U8x16)
        let stream = swapWordBytesOnBigEndian(cast #bit(Simd.U8x16, (deref state)[rowCount] + (deref initial)[rowCount]))
        Simd.store((deref tail).buffer, stream)
        for byte in remaining
        {
            destination[offset + byte] = source[offset + byte] ^ (deref tail)[byte]
        }
    }
}

private func chacha20XorTail(key, nonce, source: [*] const u8, destination: [*] u8, length: u64, counter: u32)
{
    var scratch: struct
    {
        initial, state: [4] Simd.U32x4
        tail: [16] u8
    }

    with scratch
    {
        loadChaChaKeyRows(key, ref .initial)
        .initial[3] = cast(Simd.U32x4, [counter, load32(nonce), load32(nonce + 4), load32(nonce + 8)])
        .state      = .initial
        roundRows(ref .state)
        xorRows(ref .initial, ref .state, source, destination, length, ref .tail)
    }

    secureClear(Swag.makeSlice(ref scratch, 1))
}

private func chacha20XorTailPairs(key, nonce, source: [*] const u8, destination: [*] u8, length: u64, counter: u32)
{
    var scratch: struct
    {
        initial, first, second: [4] Simd.U32x4
        tail: [16] u8
    }

    with scratch
    {
        loadChaChaKeyRows(key, ref .initial)
        const CounterStep = cast(Simd.U32x4, [1_u32, 0, 0, 0])
        var lastRow: [4] u32 = [counter, load32(nonce), load32(nonce + 4), load32(nonce + 8)]
        var offset = 0_u64
        while length - offset > ChaCha20BlockSize
        {
            .initial[3] = cast(Simd.U32x4, lastRow)
            .first      = .initial
            .second     = .initial
            .second[3]  += CounterStep
            roundRowsPair(ref .first, ref .second)
            .second[3] += CounterStep

            xorRows(ref .initial, ref .first, source + offset, destination + offset, ChaCha20BlockSize, ref .tail)
            offset += ChaCha20BlockSize
            let count = Math.min(length - offset, ChaCha20BlockSize)
            xorRows(ref .initial, ref .second, source + offset, destination + offset, count, ref .tail)
            offset += count
            if offset < length
            {
                lastRow[0] += 2
            }
        }

        if offset < length
        {
            .initial[3] = cast(Simd.U32x4, lastRow)
            .first      = .initial
            roundRows(ref .first)
            xorRows(ref .initial, ref .first, source + offset, destination + offset, length - offset, ref .tail)
        }
    }

    secureClear(Swag.makeSlice(ref scratch, 1))
}

private alias ChaChaWide = #simd [8] u32
private const ChaChaPackLowWords:  ChaChaWide = [0, 8, 1, 9, 4, 12, 5, 13]
private const ChaChaPackHighWords: ChaChaWide = [2, 10, 3, 11, 6, 14, 7, 15]
private const ChaChaPackLowPairs:  ChaChaWide = [0, 1, 8, 9, 4, 5, 12, 13]
private const ChaChaPackHighPairs: ChaChaWide = [2, 3, 10, 11, 6, 7, 14, 15]

#[Swag.Inline]
private func chacha20PackWideWords(output: [*] ChaChaWide, first, second, third, fourth: ChaChaWide)
{
    let low01 = Swag.vecShuffle2(first, second, ChaChaPackLowWords)
    let hi01  = Swag.vecShuffle2(first, second, ChaChaPackHighWords)
    let low23 = Swag.vecShuffle2(third, fourth, ChaChaPackLowWords)
    let hi23  = Swag.vecShuffle2(third, fourth, ChaChaPackHighWords)
    output[0] = Swag.vecShuffle2(low01, low23, ChaChaPackLowPairs)
    output[1] = Swag.vecShuffle2(low01, low23, ChaChaPackHighPairs)
    output[2] = Swag.vecShuffle2(hi01, hi23, ChaChaPackLowPairs)
    output[3] = Swag.vecShuffle2(hi01, hi23, ChaChaPackHighPairs)
}

#[Swag.Inline]
private func chacha20XorWidePair(first, second: ChaChaWide, source: [*] const u8, destination: [*] u8)
{
    const Low:  ChaChaWide = [0, 1, 2, 3, 8, 9, 10, 11]
    const High: ChaChaWide = [4, 5, 6, 7, 12, 13, 14, 15]
    const UpperOffset      = 4 * ChaCha20BlockSize
    cast([*] ChaChaWide, destination)[0] =
        cast([*] const ChaChaWide, source)[0] ^ Swag.vecShuffle2(first, second, Low)
    cast([*] ChaChaWide, destination + UpperOffset)[0] =
        cast([*] const ChaChaWide, source + UpperOffset)[0] ^ Swag.vecShuffle2(first, second, High)
}

#[Swag.Inline]
private func chacha20PackAndXorWideWords(firstRow: [*] ChaChaWide, source: [*] const u8, destination: [*] u8, first, second, third, fourth: ChaChaWide)
{
    const Step = ChaCha20BlockSize

    let low01 = Swag.vecShuffle2(first, second, ChaChaPackLowWords)
    let low23 = Swag.vecShuffle2(third, fourth, ChaChaPackLowWords)
    chacha20XorWidePair(firstRow[0], Swag.vecShuffle2(low01, low23, ChaChaPackLowPairs), source, destination)
    chacha20XorWidePair(firstRow[1], Swag.vecShuffle2(low01, low23, ChaChaPackHighPairs), source + Step, destination + Step)

    let high01 = Swag.vecShuffle2(first, second, ChaChaPackHighWords)
    let high23 = Swag.vecShuffle2(third, fourth, ChaChaPackHighWords)
    chacha20XorWidePair(firstRow[2], Swag.vecShuffle2(high01, high23, ChaChaPackLowPairs), source + 2 * Step, destination + 2 * Step)
    chacha20XorWidePair(firstRow[3], Swag.vecShuffle2(high01, high23, ChaChaPackHighPairs), source + 3 * Step, destination + 3 * Step)
}

#[Swag.Inline]
private func chacha20RotateWideLeft!{PackedRotate: bool, Count: u8}(value: ChaChaWide)->ChaChaWide
{
    #static if PackedRotate
    {
        return Swag.vecRotateRight(value, 32 - Count)
    }
    else
    {
        return Swag.rol(value, Count)
    }
}

#[Swag.Inline]
private func chacha20WideQuarterRound!{PackedRotate: bool}(a, c: *ChaChaWide, b, d: [*] ChaChaWide)
{
    var wordB = b[0]
    deref a += wordB
    let firstD = chacha20RotateWideLeft!{PackedRotate, 16}(d[0] ^ deref a)
    deref c += firstD
    wordB   = chacha20RotateWideLeft!{PackedRotate, 12}(wordB ^ deref c)
    deref a += wordB
    let secondD = chacha20RotateWideLeft!{PackedRotate, 8}(firstD ^ deref a)
    deref c += secondD
    b[0]    = chacha20RotateWideLeft!{PackedRotate, 7}(wordB ^ deref c)
    d[0]    = secondD
}

#[Swag.Inline]
private func chacha20WideQuarterRoundsPairInterleaved!{PackedRotate: bool}(a0, c0, a1, c1: *ChaChaWide, b0, d0, b1, d1: [*] ChaChaWide)
{
    var wordB0 = b0[0]
    var wordB1 = b1[0]

    deref a0 += wordB0
    deref a1 += wordB1

    var firstD0 = chacha20RotateWideLeft!{PackedRotate, 16}(d0[0] ^ deref a0)
    var firstD1 = chacha20RotateWideLeft!{PackedRotate, 16}(d1[0] ^ deref a1)

    deref c0 += firstD0
    deref c1 += firstD1

    wordB0 = chacha20RotateWideLeft!{PackedRotate, 12}(wordB0 ^ deref c0)
    wordB1 = chacha20RotateWideLeft!{PackedRotate, 12}(wordB1 ^ deref c1)

    deref a0 += wordB0
    deref a1 += wordB1

    firstD0 = chacha20RotateWideLeft!{PackedRotate, 8}(firstD0 ^ deref a0)
    firstD1 = chacha20RotateWideLeft!{PackedRotate, 8}(firstD1 ^ deref a1)

    deref c0 += firstD0
    deref c1 += firstD1

    b0[0] = chacha20RotateWideLeft!{PackedRotate, 7}(wordB0 ^ deref c0)
    b1[0] = chacha20RotateWideLeft!{PackedRotate, 7}(wordB1 ^ deref c1)
    d0[0] = firstD0
    d1[0] = firstD1
}

// Keep D in the caller's cleared scratch. The packed rotates leave enough
// registers for B as well as A and C.
#[Swag.NoInline]
private func chacha20XorEightChunks!{PackedRotate: bool}(seed, slots, stream: [*] ChaChaWide, source: [*] const u8, destination: [*] u8, firstCounter: u32, batches: u64)
{
    const Zero:    ChaChaWide = [0, 0, 0, 0, 0, 0, 0, 0]
    const Offsets: ChaChaWide = [0, 1, 2, 3, 4, 5, 6, 7]
    for batch in batches
    {
        seed[12] = (Zero + (firstCounter + cast(u32, batch * 8))) + Offsets
        var a0 = seed[0]
        var a1 = seed[1]
        var a2 = seed[2]
        var a3 = seed[3]
        var c0 = seed[8]
        var c1 = seed[9]
        var c2 = seed[10]
        var c3 = seed[11]
        slots[0] = seed[12]
        slots[1] = seed[13]
        slots[2] = seed[14]
        slots[3] = seed[15]

        var b0, b1, b2, b3: ChaChaWide
        var b0Slot = slots + 4
        var b1Slot = slots + 5
        var b2Slot = slots + 6
        var b3Slot = slots + 7

        #static if PackedRotate
        {
            b0Slot = cast([*] ChaChaWide, ref b0)
            b1Slot = cast([*] ChaChaWide, ref b1)
            b2Slot = cast([*] ChaChaWide, ref b2)
            b3Slot = cast([*] ChaChaWide, ref b3)
        }

        b0Slot[0] = seed[4]
        b1Slot[0] = seed[5]
        b2Slot[0] = seed[6]
        b3Slot[0] = seed[7]

        for 10
        {
            chacha20WideQuarterRoundsPairInterleaved!{PackedRotate}(
                ref a0, ref c0, ref a1, ref c1, b0Slot, slots, b1Slot, slots + 1)
            chacha20WideQuarterRoundsPairInterleaved!{PackedRotate}(
                ref a2, ref c2, ref a3, ref c3, b2Slot, slots + 2, b3Slot, slots + 3)

            chacha20WideQuarterRoundsPairInterleaved!{PackedRotate}(
                ref a0, ref c2, ref a1, ref c3, b1Slot, slots + 3, b2Slot, slots)
            chacha20WideQuarterRoundsPairInterleaved!{PackedRotate}(
                ref a2, ref c0, ref a3, ref c1, b3Slot, slots + 1, b0Slot, slots + 2)
        }

        let offset = batch * 8 * ChaCha20BlockSize
        let input  = source + offset
        let output = destination + offset
        const RowSize = #sizeof(ChaChaWide)

        // Retain one row while packing and xoring the next row.
        chacha20PackWideWords(stream, a0 + seed[0], a1 + seed[1], a2 + seed[2], a3 + seed[3])
        chacha20PackAndXorWideWords(stream, input, output, b0Slot[0] + seed[4], b1Slot[0] + seed[5], b2Slot[0] + seed[6], b3Slot[0] + seed[7])

        chacha20PackWideWords(stream, c0 + seed[8], c1 + seed[9], c2 + seed[10], c3 + seed[11])
        chacha20PackAndXorWideWords(stream,
                                    input + RowSize,
                                    output + RowSize,
                                    slots[0] + seed[12],
                                    slots[1] + seed[13],
                                    slots[2] + seed[14],
                                    slots[3] + seed[15])
    }
}

#[Swag.NoInline]
internal func chacha20XorWideBatches(key, nonce, source: [*] const u8, destination: [*] u8, firstCounter: u32, batches: u64, packedRotate: bool)
{
    const Zero: ChaChaWide = [0, 0, 0, 0, 0, 0, 0, 0]
    const Constants        = [0x61707865_u32, 0x3320646E, 0x79622D32, 0x6B206574]
    var scratch: struct
    {
        seed:   [16] ChaChaWide
        slots:  [8] ChaChaWide
        stream: [4] ChaChaWide
    }
    for word in 4
    {
        scratch.seed[word] = Zero + Constants[word]
    }

    for word in 8
    {
        scratch.seed[4 + word] = Zero + load32(key + word * 4)
    }

    for word in 3
    {
        scratch.seed[13 + word] = Zero + load32(nonce + word * 4)
    }

    if packedRotate
    {
        chacha20XorEightChunks!{true}(scratch.seed.buffer, scratch.slots.buffer, scratch.stream.buffer,
                                      source, destination, firstCounter, batches)
    }
    else
    {
        chacha20XorEightChunks!{false}(scratch.seed.buffer, scratch.slots.buffer, scratch.stream.buffer,
                                       source, destination, firstCounter, batches)
    }

    secureClear(Swag.makeSlice(ref scratch, 1))
}

private func chacha20XorBatches!{Seal: bool}(key, nonce: [..] const u8, counter: u32, source: [*] const u8, destination: [*] u8, count: u64, payloadSize = 0_u64, authKey: maybe [*] u8 = null)
{
    // Interleave arithmetic from four independent quarter rounds.
    #[Swag.Mixin]
    func quarterRoundColumns(a0, b0, c0, d0, a1, b1, c1, d1, a2, b2, c2, d2, a3, b3, c3, d3: *Simd.U32x4)
    {
        deref a0 += deref b0
        deref a1 += deref b1
        deref a2 += deref b2
        deref a3 += deref b3

        deref d0 = rotate32By16(deref d0 ^ deref a0)
        deref d1 = rotate32By16(deref d1 ^ deref a1)
        deref d2 = rotate32By16(deref d2 ^ deref a2)
        deref d3 = rotate32By16(deref d3 ^ deref a3)

        deref c0 += deref d0
        deref c1 += deref d1
        deref c2 += deref d2
        deref c3 += deref d3

        deref b0 = Math.rol(deref b0 ^ deref c0, 12)
        deref b1 = Math.rol(deref b1 ^ deref c1, 12)
        deref b2 = Math.rol(deref b2 ^ deref c2, 12)
        deref b3 = Math.rol(deref b3 ^ deref c3, 12)

        deref a0 += deref b0
        deref a1 += deref b1
        deref a2 += deref b2
        deref a3 += deref b3

        deref d0 = Math.rol(deref d0 ^ deref a0, 8)
        deref d1 = Math.rol(deref d1 ^ deref a1, 8)
        deref d2 = Math.rol(deref d2 ^ deref a2, 8)
        deref d3 = Math.rol(deref d3 ^ deref a3, 8)

        deref c0 += deref d0
        deref c1 += deref d1
        deref c2 += deref d2
        deref c3 += deref d3

        deref b0 = Math.rol(deref b0 ^ deref c0, 7)
        deref b1 = Math.rol(deref b1 ^ deref c1, 7)
        deref b2 = Math.rol(deref b2 ^ deref c2, 7)
        deref b3 = Math.rol(deref b3 ^ deref c3, 7)
    }

    var initial: [16] Simd.U32x4
    initial[0] = Simd.splat(0x61707865_u32)
    initial[1] = Simd.splat(0x3320646E_u32)
    initial[2] = Simd.splat(0x79622D32_u32)
    initial[3] = Simd.splat(0x6B206574_u32)
    for i in 8
    {
        initial[4 + i] = Simd.splat(load32(key.buffer + i * 4))
    }

    initial[13] = Simd.splat(load32(nonce.buffer))
    initial[14] = Simd.splat(load32(nonce.buffer + 4))
    initial[15] = Simd.splat(load32(nonce.buffer + 8))

    const counterOffsets = cast(Simd.U32x4, [0_u32, 1, 2, 3])
    var state: [16] Simd.U32x4
    var words: [4] Simd.U32x4
    for batch in count
    {
        initial[12] = Simd.splat(counter + cast(u32, (batch * 4))) + counterOffsets
        var a0 = initial[0]
        var a1 = initial[1]
        var a2 = initial[2]
        var a3 = initial[3]
        var b0 = initial[4]
        var b1 = initial[5]
        var b2 = initial[6]
        var b3 = initial[7]
        var c0 = initial[8]
        var c1 = initial[9]
        var c2 = initial[10]
        var c3 = initial[11]
        var d0 = initial[12]
        var d1 = initial[13]
        var d2 = initial[14]
        var d3 = initial[15]

        for 10
        {
            quarterRoundColumns(ref a0, ref b0, ref c0, ref d0, ref a1, ref b1, ref c1, ref d1, ref a2, ref b2, ref c2, ref d2, ref a3, ref b3, ref c3, ref d3)

            quarterRoundColumns(ref a0, ref b1, ref c2, ref d3, ref a1, ref b2, ref c3, ref d0, ref a2, ref b3, ref c0, ref d1, ref a3, ref b0, ref c1, ref d2)
        }

        state[0]  = a0
        state[1]  = a1
        state[2]  = a2
        state[3]  = a3
        state[4]  = b0
        state[5]  = b1
        state[6]  = b2
        state[7]  = b3
        state[8]  = c0
        state[9]  = c1
        state[10] = c2
        state[11] = c3
        state[12] = d0
        state[13] = d1
        state[14] = d2
        state[15] = d3

        // Transpose each four-word group from lanes of independent blocks into
        // consecutive words, so it can be applied directly to the input.
        for group in 4
        {
            for word in 4
            {
                words[word] = state[group * 4 + word] + initial[group * 4 + word]
            }

            Simd.transpose4x4(ref words)
            #static if Seal
            {
                const RowSize = #sizeof(Simd.U8x16)
                if group < Poly1305KeySize / RowSize
                {
                    let stream = swapWordBytesOnBigEndian(cast #bit(Simd.U8x16, words[0]))
                    Simd.store((unwrap authKey) + group * RowSize, stream)
                }

                for block in 1 to 3
                {
                    let offset = cast(u64, block - 1) * ChaCha20BlockSize + cast(u64, group) * RowSize
                    if offset < payloadSize
                    {
                        let remaining = payloadSize - offset
                        let stream    = swapWordBytesOnBigEndian(cast #bit(Simd.U8x16, words[block]))
                        if remaining >= RowSize
                        {
                            Simd.store(destination + offset, Simd.load(source + offset) ^ stream)
                        }
                        else
                        {
                            var tail: [RowSize] u8
                            Simd.store(tail.buffer, stream)
                            for byte in remaining
                            {
                                destination[offset + byte] = source[offset + byte] ^ tail[byte]
                            }

                            secureClear(tail)
                        }
                    }
                }
            }
            else
            {
                for block in 4
                {
                    let offset = (batch * 4 + block) * ChaCha20BlockSize + group * #sizeof(Simd.U8x16)
                    let stream = swapWordBytesOnBigEndian(cast #bit (Simd.U8x16, words[block]))
                    Simd.store(destination + offset, Simd.load(source + offset) ^ stream)
                }
            }
        }
    }

    secureClear(initial)
    secureClear(state)
    secureClear(words)
}

private func chacha20XorWide(key, nonce, source: [..] const u8, destination: [..] u8, counterStart: u32)
{
    const WideBatchSize        = 8 * ChaCha20BlockSize
    const WideBatchesPerChunk  = 8_u64
    const LargeInputThreshold  = 1_048_576_u64
    const LargeInputBatchCount = 32_u64
    const MaxSerialBytes       = 32 * 1024
    let packedRotate    = Swag.hasCpuFeature(.PackedRotate)
    let wideBatches     = source.count / WideBatchSize
    let batchesPerChunk = source.count >= LargeInputThreshold ? LargeInputBatchCount : WideBatchesPerChunk
    let chunks          = (wideBatches + batchesPerChunk - 1) / batchesPerChunk
    if wideBatches and (source.count <= MaxSerialBytes or Swag.workerCount() <= 1)
    {
        chacha20XorWideBatches(key.buffer, nonce.buffer, source.buffer, destination.buffer, counterStart, wideBatches, packedRotate)
    }
    else if wideBatches
    {
        parallel for |ref key, ref nonce, ref source, ref destination, counterStart, wideBatches, packedRotate,
            batchesPerChunk| chunk in chunks
        {
            let first   = chunk * batchesPerChunk
            let count   = Math.min(wideBatches - first, batchesPerChunk)
            let start   = first * WideBatchSize
            let counter = counterStart + cast(u32, (first * 8))
            chacha20XorWideBatches(key.buffer, nonce.buffer, source.buffer + start, destination.buffer + start, counter, count, packedRotate)
        }
    }

    const NarrowBatchSize = 4 * ChaCha20BlockSize
    let wideBytes = wideBatches * WideBatchSize
    let batches   = (source.count - wideBytes) / NarrowBatchSize
    if batches
    {
        let counter = counterStart + cast(u32, (wideBatches * 8))
        chacha20XorBatches!{false}(key, nonce, counter, source.buffer + wideBytes,
                                   destination.buffer + wideBytes, batches)
    }

    let offset = wideBytes + batches * NarrowBatchSize

    // The last legal counter need not have a successor when there is no tail.
    if offset < source.count
    {
        let counter = counterStart + cast(u32, offset / ChaCha20BlockSize)
        let length  = source.count - offset
        if length > ChaCha20BlockSize
        {
            chacha20XorTailPairs(key.buffer, nonce.buffer, source.buffer + offset, destination.buffer + offset, length, counter)
        }
        else
        {
            chacha20XorTail(key.buffer, nonce.buffer, source.buffer + offset, destination.buffer + offset, length, counter)
        }
    }
}

#[Swag.Inline]
internal func validateChaCha20Xor(key, nonce: [..] const u8, sourceSize, destinationSize: u64, initialCounter: u32) fail
{
    if key.count != ChaCha20KeySize
    {
        fail Errors.BadParameterError{"ChaCha20 needs a 32-byte key"}
    }

    if nonce.count != ChaCha20NonceSize
    {
        fail Errors.BadParameterError{"ChaCha20 needs a 12-byte nonce"}
    }

    if sourceSize != destinationSize
    {
        fail Errors.BadParameterError{"ChaCha20 source and destination need the same length"}
    }

    let blockCount = sourceSize ? ((sourceSize - 1) / ChaCha20BlockSize) + 1 : 0
    if blockCount and blockCount - 1 > Swag.U32.Max - initialCounter
    {
        fail Errors.OverflowError{"ChaCha20 input exceeds the counter range"}
    }
}

// XORs `source` with the IETF ChaCha20 key stream into `destination`.
//
// The first block uses the key-stream counter `initialCounter`. Source and destination can be
// the same slice; partial overlap is not supported. Destination must be disjoint from the key
// and nonce. Large inputs share the runtime worker pool, and all output is complete before the
// call returns.
//
// Fails with [[Core.Errors.BadParameterError]] when `key` does not hold 32 bytes, `nonce` 12,
// or `destination` as many bytes as `source`, when source and destination partially overlap, or
// when destination overlaps the key or nonce, and with [[Core.Errors.OverflowError]] when the
// input needs more blocks than the counter range starting at `initialCounter` provides.
func chacha20Xor(key, nonce, source: [..] const u8, destination: [..] u8, initialCounter = 0_u32) fail
{
    try validateChaCha20Xor(key, nonce, source.count, destination.count, initialCounter)

    if chacha20HasPartialOverlap(source, destination) or
       chacha20BuffersOverlap(key, destination) or
       chacha20BuffersOverlap(nonce, destination)
    {
        fail Errors.BadParameterError{"ChaCha20 destination overlaps another input buffer"}
    }

    #static if not #safety(Swag.SafetyWhat.ValueBorrow)
    {
        if source.count >= 8 * ChaCha20BlockSize
        {
            chacha20XorWide(key, nonce, source, destination, initialCounter)
            return
        }
    }

    const BatchesPerChunk = 16
    const BatchSize       = 4 * ChaCha20BlockSize
    let batches = source.count / BatchSize
    let chunks  = (batches + BatchesPerChunk - 1) / BatchesPerChunk

    // A chunk reuses its initial state and scratch for several complete batches.
    // Chunks own disjoint ranges, so exact in-place XOR remains valid.
    if batches == 1
    {
        chacha20XorBatches!{false}(key, nonce, initialCounter, source.buffer, destination.buffer, 1)
    }
    else if batches
    {
        parallel for |ref key, ref nonce, ref source, ref destination, initialCounter, batches| chunk in chunks
        {
            let first   = chunk * BatchesPerChunk
            let count   = Math.min(batches - first, BatchesPerChunk)
            let start   = first * BatchSize
            let counter = initialCounter + cast(u32, (first * 4))
            chacha20XorBatches!{false}(key, nonce, counter, source.buffer + start, destination.buffer + start, count)
        }
    }

    let offset = batches * BatchSize

    // The last legal counter need not have a successor when there is no tail.
    if offset < source.count
    {
        let counter = initialCounter + cast(u32, (batches * 4))
        let length  = source.count - offset
        if length > ChaCha20BlockSize
        {
            chacha20XorTailPairs(key.buffer, nonce.buffer, source.buffer + offset, destination.buffer + offset, length, counter)
        }
        else
        {
            chacha20XorTail(key.buffer, nonce.buffer, source.buffer + offset, destination.buffer + offset, length, counter)
        }
    }
}
