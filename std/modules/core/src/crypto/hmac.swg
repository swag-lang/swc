#global internal
#global namespace Crypto
#global #[Swag.StrictSafety, Swag.NeverLocks]

private const HmacInnerPad = 0x36_u8
private const HmacOuterPad = 0x5C_u8

// Writes the words of a SHA-2 digest in network order, or combines them into `output` with XOR.
#[Swag.Inline]
func writeSha2Digest!{Word, Words: u64, Accumulate: bool = false}(digest: [..] const Word, output: [..] u8)
{
    const Lanes  = #sizeof(Math.Simd.U8x16) / #sizeof(Word)
    const Groups = Words / Lanes

    for group in Groups
    {
        let index = group * Lanes
        var words = Math.nativeToBigEndian(Slice.loadAt!{#simd [Lanes] Word}(digest, index))
        #static if Accumulate
        {
            words ^= Slice.loadAt!{#simd [Lanes] Word}(output, index * #sizeof(Word))
        }

        Slice.storeAt(output, index * #sizeof(Word), words)
    }

    for index in Groups * Lanes until Words
    {
        var word = Math.nativeToBigEndian(digest[index])
        #static if Accumulate
        {
            word ^= Slice.loadAt!{Word}(output, index * #sizeof(Word))
        }

        Slice.storeAt(output, index * #sizeof(Word), word)
    }
}

// Returns the bytes of a SHA-2 digest in network order.
#[Swag.Inline]
func sha2DigestBytes!{Word, Words: u64}(digest: [Words] Word)->[Words * #sizeof(Word)] u8
{
    var result: #returntype
    writeSha2Digest!{Word, Words}(digest, result)
    return result
}

// Hashes `data` with SHA-256 and returns the digest in network order.
#[Swag.Inline]
func sha256Bytes(data: [..] const u8)->[32] u8 => sha2DigestBytes(Hash.Sha256.compute(data))

// Starts the inner and outer hashes of a SHA-2 HMAC with the padded `key`.
func keySha2Hmac!{Hmac, BlockSize: u64}(hmac: *Hmac, key: [..] const u8)
{
    #[Swag.Inline]
    func xorPad!{Mask: u8}(pad: [..] u8)
    {
        const Width = #sizeof(Math.Simd.U8x16)
        for group in BlockSize / Width
        {
            let block = Slice.loadAt!{Math.Simd.U8x16}(pad, group * Width)
            Slice.storeAt(pad, group * Width, block ^ Math.Simd.splat(Mask))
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
        Slice.copy(pad[until hashed.count], hashed)
        secureClear(hashed)
        hmac.inner.reset()
    }
    else if key.count
    {
        Slice.copy(pad[until key.count], key)
    }

    xorPad!{HmacInnerPad}(pad)
    hmac.inner.update(pad)

    // Convert the inner pad into the outer pad in the same buffer.
    xorPad!{HmacInnerPad ^ HmacOuterPad}(pad)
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
