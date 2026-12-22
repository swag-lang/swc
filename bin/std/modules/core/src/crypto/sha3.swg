#global namespace Hash
#global #[Swag.Safety(.Overflow, false)]

// Largest rate used by the SHA-3 and SHAKE sponge functions, in bytes.
public const Sha3MaxRate = 168

// Stores a SHA-3 sequence that selects one of four standard digest sizes.
//
// The digest size is bound by the domain separator and padding.
#[Swag.NoCopy, Swag.Opaque]
public struct Sha3
{
    sponge:     KeccakSponge
    digestSize: u64
}

// The absorbing state shared by SHA-3 and SHAKE. A zero `rate` marks a sequence that is not started.
internal struct KeccakSponge
{
    state:      [25] u64
    buffer:     [Sha3MaxRate] u8
    bufferSize: u64
    rate:       u64
}

// Rates of the two SHAKE and KMAC security strengths, in bytes.
internal const Shake128Rate = 168_u64
internal const Shake256Rate = 136_u64

// The domain bits that follow the message, with the first padding bit.
private const Sha3Suffix  = 0x06_u8
private const ShakeSuffix = 0x1F_u8
private const KmacSuffix  = 0x04_u8

private const KeccakRoundConstants: [24] u64 = [
    0x0000000000000001, 0x0000000000008082, 0x800000000000808A, 0x8000000080008000,
    0x000000000000808B, 0x0000000080000001, 0x8000000080008081, 0x8000000000008009,
    0x000000000000008A, 0x0000000000000088, 0x0000000080008009, 0x000000008000000A,
    0x000000008000808B, 0x800000000000008B, 0x8000000000008089, 0x8000000000008003,
    0x8000000000008002, 0x8000000000000080, 0x000000000000800A, 0x800000008000000A,
    0x8000000080008081, 0x8000000000008080, 0x0000000080000001, 0x8000000080008008]

#[Swag.Inline]
private func keccakChiValue!{T}(a, b, c: T)->T
{
    #static if T == u64
    {
        // Use the masked lane as the XOR accumulator and keep the input lanes live.
        return (~b & c) ^ a
    }
    else
    {
        // Form both terms independently before combining the paired lanes.
        return (a ^ c) ^ (b & c)
    }
}

#[Swag.Inline]
private func keccakChi!{T, Iota: bool}(row: [*] T, a, b, c, d, e, roundConstant: T)
{
    #static if Iota
    {
        row[0] = keccakChiValue(a, b, c) ^ roundConstant
    }
    else
    {
        discard roundConstant
        row[0] = keccakChiValue(a, b, c)
    }

    row[1] = keccakChiValue(b, c, d)
    row[2] = keccakChiValue(c, d, e)
    row[3] = keccakChiValue(d, e, a)
    row[4] = keccakChiValue(e, a, b)
}

#[Swag.Inline]
private func keccakRound!{T}(lanes: [*] const T, output: [*] T, roundConstant: T)
{
    // Retain the diagonal that rotates into the first destination row.
    let a0 = lanes[0]
    let a1 = lanes[6]
    let a2 = lanes[12]
    let a3 = lanes[18]
    let a4 = lanes[24]

    // Theta mixes the parity of each column into the neighboring columns.
    let c0 = a0 ^ lanes[5] ^ lanes[10] ^ lanes[15] ^ lanes[20]
    let c1 = a1 ^ lanes[1] ^ lanes[11] ^ lanes[16] ^ lanes[21]
    let c2 = a2 ^ lanes[2] ^ lanes[7] ^ lanes[17] ^ lanes[22]
    let c3 = a3 ^ lanes[3] ^ lanes[8] ^ lanes[13] ^ lanes[23]
    let c4 = a4 ^ lanes[4] ^ lanes[9] ^ lanes[14] ^ lanes[19]

    let d0 = c4 ^ Math.rol(c1, 1)
    let d1 = c0 ^ Math.rol(c2, 1)
    let d2 = c1 ^ Math.rol(c3, 1)
    let d3 = c2 ^ Math.rol(c4, 1)
    let d4 = c3 ^ Math.rol(c0, 1)

    // Rotate each set of theta-adjusted lanes into its destination row, then apply Chi.
    let b00 = a0 ^ d0
    let b10 = Math.rol(a1 ^ d1, 44)
    let b20 = Math.rol(a2 ^ d2, 43)
    let b30 = Math.rol(a3 ^ d3, 21)
    let b40 = Math.rol(a4 ^ d4, 14)
    keccakChi!{T, true}(output, b00, b10, b20, b30, b40, roundConstant)

    let b01 = Math.rol(lanes[3] ^ d3, 28)
    let b11 = Math.rol(lanes[9] ^ d4, 20)
    let b21 = Math.rol(lanes[10] ^ d0, 3)
    let b31 = Math.rol(lanes[16] ^ d1, 45)
    let b41 = Math.rol(lanes[22] ^ d2, 61)
    keccakChi!{T, false}(output + 5, b01, b11, b21, b31, b41, roundConstant)

    let b02 = Math.rol(lanes[1] ^ d1, 1)
    let b12 = Math.rol(lanes[7] ^ d2, 6)
    let b22 = Math.rol(lanes[13] ^ d3, 25)
    let b32 = Math.rol(lanes[19] ^ d4, 8)
    let b42 = Math.rol(lanes[20] ^ d0, 18)
    keccakChi!{T, false}(output + 10, b02, b12, b22, b32, b42, roundConstant)

    let b03 = Math.rol(lanes[4] ^ d4, 27)
    let b13 = Math.rol(lanes[5] ^ d0, 36)
    let b23 = Math.rol(lanes[11] ^ d1, 10)
    let b33 = Math.rol(lanes[17] ^ d2, 15)
    let b43 = Math.rol(lanes[23] ^ d3, 56)
    keccakChi!{T, false}(output + 15, b03, b13, b23, b33, b43, roundConstant)

    let b04 = Math.rol(lanes[2] ^ d2, 62)
    let b14 = Math.rol(lanes[8] ^ d3, 55)
    let b24 = Math.rol(lanes[14] ^ d4, 39)
    let b34 = Math.rol(lanes[15] ^ d0, 41)
    let b44 = Math.rol(lanes[21] ^ d1, 2)
    keccakChi!{T, false}(output + 20, b04, b14, b24, b34, b44, roundConstant)
}

private func permuteKeccak!{EraseScratch: bool}(state: *[25] u64)
{
    var buffer: [25] u64
    let lanes = (deref state).buffer

    // Each round writes rows into the other state, keeping only one row of rotations live.
    for group in 6
    {
        let round = group * 4
        keccakRound(lanes, buffer.buffer, KeccakRoundConstants[round])
        keccakRound(buffer.buffer, lanes, KeccakRoundConstants[round + 1])
        keccakRound(lanes, buffer.buffer, KeccakRoundConstants[round + 2])
        keccakRound(buffer.buffer, lanes, KeccakRoundConstants[round + 3])
    }

    #static if EraseScratch
    {
        Crypto.secureClear(buffer)
    }
}

#[Swag.NoInline]
private func permuteKeccakPair(state, scratch: *[25] Math.Simd.U64x2)
{
    using Math.Simd

    let lanes  = (deref state).buffer
    let buffer = (deref scratch).buffer
    for pair in 12
    {
        let round = pair * 2
        keccakRound(lanes, buffer, splat(KeccakRoundConstants[round]))
        keccakRound(buffer, lanes, splat(KeccakRoundConstants[round + 1]))
    }
}

#[Swag.Inline]
private func absorbKeccakWords(state: *[25] u64, data: [*] const u8, count: u64)
{
    let words = cast([*] const u64, data)
    for lane in count
    {
        (deref state)[lane] ^= Math.littleEndianToNative(words[lane])
    }
}

private func absorbKeccak(state: *[25] u64, data: [*] const u8, rate: u64)
{
    absorbKeccakWords(state, data, rate / 8)
    permuteKeccak!{true}(state)
}

private func buildEmptyKmacPrefixState(rate: u64)->[25] u64
{
    // bytepad(encode_string("KMAC") || encode_string(""), rate)
    var prefix: [Sha3MaxRate] u8
    prefix[0] = 1
    prefix[1] = cast(u8, rate)
    prefix[2] = 1
    prefix[3] = 32
    prefix[4] = 'K'
    prefix[5] = 'M'
    prefix[6] = 'A'
    prefix[7] = 'C'
    prefix[8] = 1

    var state: #returntype
    absorbKeccakWords(ref state, prefix.buffer, rate / 8)
    permuteKeccak!{false}(ref state)
    return state
}

private const EmptyKmac128PrefixState = #run buildEmptyKmacPrefixState(Shake128Rate)
private const EmptyKmac256PrefixState = #run buildEmptyKmacPrefixState(Shake256Rate)

#[Swag.Inline]
private func xorKeccakBytes(state: *[25] u64, offset: u64, data: [..] const u8)
{
    #static if BIG_ENDIAN
    {
        for byte, index in data
        {
            let position = offset + index
            (deref state)[position / 8] ^= cast(u64, byte) << cast(u32, (position % 8) * 8)
        }
    }
    else
    {
        // Native words preserve lane byte order here, even at an unaligned offset.
        let bytes    = cast([*] u8, (deref state).buffer) + offset
        let lanes    = cast([*] u64, bytes)
        let words    = cast([*] const u64, data.buffer)
        let complete = data.count / 8
        for index in complete
        {
            lanes[index] ^= words[index]
        }

        for index in complete * 8 until data.count
        {
            bytes[index] ^= data[index]
        }
    }
}

#[Swag.Inline]
private func finishKeccak(state: *[25] u64, rate, complete, last: u64)
{
    (deref state)[complete]     ^= last
    (deref state)[rate / 8 - 1] ^= 0x8000000000000000
    permuteKeccak!{true}(state)
}

#[Swag.Inline]
private func finalizeKeccak(state: *[25] u64, tail: [..] const u8, rate: u64, suffix: u8)
{
    let complete = tail.count / 8
    absorbKeccakWords(state, tail.buffer, complete)

    // Pack the last partial lane and apply the two padding markers in little-endian lane order.
    let remaining = tail.count % 8
    var last: u64
    for index in remaining
    {
        last |= cast(u64, tail[complete * 8 + index]) << cast(u32, index * 8)
    }

    last |= cast(u64, suffix) << cast(u32, remaining * 8)
    finishKeccak(state, rate, complete, last)
}

#[Swag.Inline]
private func absorbFullKeccakBlocks(state: *[25] u64, rate: u64, data: [..] const u8)->[..] const u8
{
    let input  = data.buffer
    var offset = 0_u64
    while data.count - offset >= rate
    {
        absorbKeccak(state, input + offset, rate)
        offset += rate
    }

    return data[offset to]
}

impl KeccakSponge
{
    mtd update(data: [..] const u8)
    {
        if not data.count
        {
            return
        }

        let input  = data.buffer
        var offset = 0_u64
        if .bufferSize
        {
            offset = Math.min(data.count, .rate - .bufferSize)
            Swag.memcpy(.buffer.buffer + .bufferSize, input, offset)
            .bufferSize += offset
            if .bufferSize < .rate
            {
                return
            }

            absorbKeccak(ref .state, .buffer.buffer, .rate)
            Crypto.secureClear(.buffer)
            .bufferSize = 0
        }

        let tail = absorbFullKeccakBlocks(ref .state, .rate, data[offset to])
        if tail.count
        {
            .bufferSize = tail.count
            Swag.memcpy(.buffer.buffer, tail.buffer, tail.count)
        }
    }

    // Pads the pending bytes and absorbs the last block.
    #[Swag.Inline]
    mtd finishInput(suffix: u8)
    {
        finalizeKeccak(ref .state, .buffer[until .bufferSize], .rate, suffix)
    }

    mtd finalize(suffix: u8, destination: [..] u8)
    {
        .finishInput(suffix)
        squeezeKeccak(ref .state, .rate, destination)
        .clear()
    }

    mtd clear()
    {
        if .rate
        {
            Crypto.secureClear(me)
        }
    }
}

private func squeezeKeccak(state: *[25] u64, rate: u64, destination: [..] u8)
{
    var written = 0_u64
    while written < destination.count
    {
        let count = Math.min(destination.count - written, rate)
        #static if BIG_ENDIAN
        {
            for index in count
            {
                destination[written + index] = cast(u8, (deref state)[index / 8] >> cast(u32, (index % 8) * 8))
            }
        }
        else
        {
            Swag.memcpy(destination.buffer + written, (deref state).buffer, count)
        }

        written += count
        if written < destination.count
        {
            permuteKeccak!{true}(state)
        }
    }
}

private func computeKeccak(data: [..] const u8, rate: u64, suffix: u8, destination: [..] u8)
{
    var state: [25] u64
    let tail = absorbFullKeccakBlocks(ref state, rate, data)
    finalizeKeccak(ref state, tail, rate, suffix)
    squeezeKeccak(ref state, rate, destination)
    Crypto.secureClear(state)
}

private const HmacSha3InnerPad = 0x3636363636363636_u64
private const HmacSha3OuterPad = 0x5C5C5C5C5C5C5C5C_u64

#[Swag.NoInline]
private func seedHmacSha3Sponges(inner, outer: *[25] u64, key: [..] const u8, rate, digestSize: u64)
{
    let bytes = cast([*] u8, (deref inner).buffer)
    if key.count > rate
    {
        computeKeccak(key, rate, Sha3Suffix, Swag.makeSlice(bytes, digestSize))
    }
    else if key.count
    {
        Swag.memcpy(bytes, key.buffer, key.count)
    }

    // Corresponding lanes in the two padded keys use the same Keccak rotations.
    const Pads = cast(Math.Simd.U64x2, [HmacSha3InnerPad, HmacSha3OuterPad])

    // Clear both buffers after the permutation has restored its working registers.
    var scratch: [2][25] Math.Simd.U64x2
    defer Crypto.secureClear(scratch)
    let paired = ref scratch[0]
    for lane in rate / 8
    {
        let word = Math.littleEndianToNative((deref inner)[lane])
        (deref paired)[lane] = Math.Simd.splat(word) ^ Pads
    }

    permuteKeccakPair(paired, ref scratch[1])
    let left  = (deref inner).buffer
    let right = (deref outer).buffer
    for group in 12
    {
        let lane = group * 2
        let a    = (deref paired)[lane]
        let b    = (deref paired)[lane + 1]
        Math.Simd.store(left + lane, Math.Simd.interleaveLow(a, b))
        Math.Simd.store(right + lane, Math.Simd.interleaveHigh(a, b))
    }

    let last = cast([*] const u64, (deref paired).buffer + 24)
    left[24]  = last[0]
    right[24] = last[1]
}

internal func resetHmacSha3Sponges(inner, outer: *Sha3, key: [..] const u8, digestSize: u64)
{
    let rate = sha3Rate(digestSize)
    inner.clear()
    outer.clear()
    inner.sponge.rate = rate
    outer.sponge.rate = rate
    inner.digestSize  = digestSize
    outer.digestSize  = digestSize
    seedHmacSha3Sponges(ref inner.sponge.state, ref outer.sponge.state, key, rate, digestSize)
}

#[Swag.Inline]
private func finalizeHmacSha3Outer(inner: *const ([25] u64), outer: *[25] u64, rate: u64, destination: [..] u8)
{
    let digestSize = destination.count

    // Both states use numeric little-endian lanes, so the outer digest needs no byte buffer.
    let complete = digestSize / 8
    for lane in complete
    {
        (deref outer)[lane] ^= (deref inner)[lane]
    }

    let tailBits = cast(u32, (digestSize % 8) * 8)
    let tailMask = (1_u64 << tailBits) - 1
    let last     = ((deref inner)[complete] & tailMask) | (cast(u64, Sha3Suffix) << tailBits)
    finishKeccak(outer, rate, complete, last)
    squeezeKeccak(outer, rate, destination)
}

internal func computeHmacSha3(key, data: [..] const u8, destination: [..] u8)
{
    let digestSize = destination.count
    let rate       = sha3Rate(digestSize)
    var state: [2] [25] u64
    defer Crypto.secureClear(state)

    let inner = ref state[0]
    let outer = ref state[1]
    seedHmacSha3Sponges(inner, outer, key, rate, digestSize)

    let tail = absorbFullKeccakBlocks(inner, rate, data)
    finalizeKeccak(inner, tail, rate, Sha3Suffix)

    finalizeHmacSha3Outer(inner, outer, rate, destination)
}

internal func finalizeHmacSha3Sponges(inner, outer: *Sha3, destination: [..] u8)
{
    inner.sponge.finishInput(Sha3Suffix)
    finalizeHmacSha3Outer(ref inner.sponge.state, ref outer.sponge.state, inner.sponge.rate, destination)
    inner.clear()
    outer.clear()
}

#[Swag.Inline]
internal func seedEmptyKmacKeccak(state: *[25] u64, rate: u64)
{
    if rate == Shake128Rate
    {
        deref state = EmptyKmac128PrefixState
    }
    else
    {
        deref state = EmptyKmac256PrefixState
    }
}

internal func absorbKmacBytepad(state: *[25] u64, rate: u64, header, data: [..] const u8)
{
    // Zero padding leaves the remaining bytes of each block untouched.
    let first = Math.min(data.count, rate - header.count)
    xorKeccakBytes(state, 0, header)
    xorKeccakBytes(state, header.count, data[until first])
    permuteKeccak!{true}(state)

    let tail = absorbFullKeccakBlocks(state, rate, data[first to])
    if tail.count
    {
        xorKeccakBytes(state, 0, tail)
        permuteKeccak!{true}(state)
    }
}

internal func finalizeKmacKeccak(state: *[25] u64, rate: u64, data, trailer: [..] const u8, destination: [..] u8)
{
    let tail = absorbFullKeccakBlocks(state, rate, data)
    xorKeccakBytes(state, 0, tail)
    let room = rate - tail.count

    // An encoded length that reaches the rate boundary needs another padding block.
    if trailer.count >= room
    {
        xorKeccakBytes(state, tail.count, trailer[until room])
        permuteKeccak!{true}(state)
        finalizeKeccak(state, trailer[room to], rate, KmacSuffix)
    }
    else
    {
        xorKeccakBytes(state, tail.count, trailer)
        let size   = tail.count + trailer.count
        let marker = cast(u64, KmacSuffix) << cast(u32, (size % 8) * 8)
        finishKeccak(state, rate, size / 8, marker)
    }

    squeezeKeccak(state, rate, destination)
}

// The capacity is twice the digest size, and the rate takes the rest of the 200-byte state.
#[Swag.Inline]
private func sha3Rate(digestSize: u64)->u64 => 200 - 2 * digestSize

private func checkSha3DigestSize(digestSize: u64) fail
{
    if digestSize != 28 and digestSize != 32 and digestSize != 48 and digestSize != 64
    {
        fail Errors.BadParameterError{"SHA-3 digest size must be 28, 32, 48, or 64 bytes"}
    }
}

public impl Sha3
{
    // Creates a SHA-3 sequence for one of the standard digest sizes: 28, 32, 48, or 64 bytes.
    func create(digestSize: u64)->Sha3 fail
    {
        var result: #returntype
        try result.reset(digestSize)
        return result
    }

    // Replaces prior state and starts a SHA-3 sequence for a supported digest size.
    mtd reset(digestSize: u64) fail
    {
        try checkSha3DigestSize(digestSize)
        .clear()
        .sponge.rate = sha3Rate(digestSize)
        .digestSize  = digestSize
    }

    // Includes `data` in the running SHA-3 digest.
    mtd update(data: [..] const u8)
    {
        Swag.assert(.digestSize != 0, "SHA-3 needs an initialized sequence")
        .sponge.update(data)
    }

    // Finalizes the sequence into a destination of exactly the configured digest size and clears the sponge state.
    mtd finalize(destination: [..] u8) fail
    {
        if not .digestSize
        {
            fail Errors.BadParameterError{"SHA-3 needs an initialized sequence"}
        }

        if destination.count != .digestSize
        {
            fail Errors.BadParameterError{"SHA-3 destination length must match the configured digest size"}
        }

        .sponge.finalize(Sha3Suffix, destination)
        .digestSize = 0
    }

    // Clears the sponge state and configured output length.
    mtd clear()
    {
        .sponge.clear()
        .digestSize = 0
    }

    // Computes a SHA-3 digest in one operation.
    //
    // `destination.count` selects the standard digest size: 28, 32, 48, or 64 bytes.
    func compute(data: [..] const u8, destination: [..] u8) fail
    {
        try checkSha3DigestSize(destination.count)
        computeKeccak(data, sha3Rate(destination.count), Sha3Suffix, destination)
    }

    // Clears state when this value leaves scope.
    mtd opDrop()
    {
        .clear()
    }
}

// Stores a SHAKE extendable-output sequence.
//
// Output bytes are generated only when `finalize` is called, so callers choose any output length at that point.
#[Swag.NoCopy, Swag.Opaque]
public struct Shake
{
    sponge: KeccakSponge
}

private func shakeRate(securityBits: u64)->u64 fail
{
    if securityBits != 128 and securityBits != 256
    {
        fail Errors.BadParameterError{"SHAKE security strength must be 128 or 256 bits"}
    }

    return securityBits == 128 ? Shake128Rate : Shake256Rate
}

public impl Shake
{
    // Creates a SHAKE128 or SHAKE256 sequence.
    func create(securityBits: u64)->Shake fail
    {
        var result: #returntype
        try result.reset(securityBits)
        return result
    }

    // Replaces prior state and selects SHAKE128 or SHAKE256 with 128 or 256 security bits.
    mtd reset(securityBits: u64) fail
    {
        let rate = try shakeRate(securityBits)
        .clear()
        .sponge.rate = rate
    }

    // Includes `data` in the running SHAKE input.
    mtd update(data: [..] const u8)
    {
        Swag.assert(.sponge.rate != 0, "SHAKE needs an initialized sequence")
        .sponge.update(data)
    }

    // Finalizes the input into any requested number of output bytes, then clears the sponge state.
    mtd finalize(destination: [..] u8) fail
    {
        if not .sponge.rate
        {
            fail Errors.BadParameterError{"SHAKE needs an initialized sequence"}
        }

        .sponge.finalize(ShakeSuffix, destination)
    }

    // Clears the sponge state and selected variant.
    mtd clear()
    {
        .sponge.clear()
    }

    // Computes SHAKE output in one operation.
    //
    // `securityBits` selects SHAKE128 or SHAKE256; destination length selects the output length.
    func compute(data: [..] const u8, securityBits: u64, destination: [..] u8) fail
    {
        let rate = try shakeRate(securityBits)
        computeKeccak(data, rate, ShakeSuffix, destination)
    }

    // Clears state when this value leaves scope.
    mtd opDrop()
    {
        .clear()
    }
}
