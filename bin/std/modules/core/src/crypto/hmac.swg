#global internal
#global namespace Crypto

private const HmacInnerPad = 0x36_u8
private const HmacOuterPad = 0x5C_u8

// Writes the words of a SHA-2 digest in network order, or combines them into `output` with XOR.
#[Swag.Inline]
func writeSha2Digest!{Word, Words: u64, Accumulate: bool = false}(digest: [*] const Word, output: [*] u8)
{
    const Lanes  = #sizeof(Math.Simd.U8x16) / #sizeof(Word)
    const Groups = Words / Lanes

    let destination = cast([*] Word, output)
    for group in Groups
    {
        let index = group * Lanes
        var words = Math.nativeToBigEndian(Math.Simd.load(digest + index))
        #static if Accumulate
        {
            words ^= Math.Simd.load(destination + index)
        }

        Math.Simd.store(destination + index, words)
    }

    for index in Groups * Lanes until Words
    {
        let word = Math.nativeToBigEndian(digest[index])
        destination[index] = Accumulate ? destination[index] ^ word : word
    }
}

// Returns the bytes of a SHA-2 digest in network order.
#[Swag.Inline]
func sha2DigestBytes!{Word, Words: u64}(digest: [Words] Word)->[Words * #sizeof(Word)] u8
{
    var result: #returntype
    writeSha2Digest!{Word, Words}(digest.buffer, result.buffer)
    return result
}

// Hashes `data` with SHA-256 and returns the digest in network order.
#[Swag.Inline]
func sha256Bytes(data: [..] const u8)->[32] u8 => sha2DigestBytes(Hash.Sha256.compute(data))

// Starts the inner and outer hashes of a SHA-2 HMAC with the padded `key`.
func keySha2Hmac!{Hmac, BlockSize: u64}(hmac: *Hmac, key: [..] const u8)
{
    #[Swag.Inline]
    func xorPad!{Mask: u8}(pad: [*] u8)
    {
        const Width = #sizeof(Math.Simd.U8x16)
        for group in BlockSize / Width
        {
            let block = pad + group * Width
            Math.Simd.store(block, Math.Simd.load(block) ^ Math.Simd.splat(Mask))
        }
    }

    hmac.inner.reset()
    hmac.outer.reset()

    var pad: [BlockSize] u8
    defer secureClear(pad)
    if key.count > BlockSize
    {
        hmac.inner.update(key)
        var hashed = sha2DigestBytes(hmac.inner.finalize())
        Swag.memcpy(pad.buffer, hashed.buffer, hashed.count)
        secureClear(hashed)
        hmac.inner.reset()
    }
    else if key.count
    {
        Swag.memcpy(pad.buffer, key.buffer, key.count)
    }

    xorPad!{HmacInnerPad}(pad.buffer)
    hmac.inner.update(pad)

    // Convert the inner pad into the outer pad in the same buffer.
    xorPad!{HmacInnerPad ^ HmacOuterPad}(pad.buffer)
    hmac.outer.update(pad)
    hmac.initialized = true
}

// Restarts `hmac` from the keyed state of `prefix`.
#[Swag.Inline]
func restoreHmacPrefix!{T}(hmac: *T, prefix: *const T)
{
    hmac.inner       = prefix.inner
    hmac.outer       = prefix.outer
    hmac.initialized = true
}
