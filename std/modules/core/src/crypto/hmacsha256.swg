#global public
#global namespace Crypto
#global #[Swag.StrictSafety, Swag.NeverLocks]

// Stores an HMAC-SHA-256 result as 32 bytes in network order.
alias HmacSha256Digest = [32] u8

// Computes HMAC-SHA-256 incrementally while keeping its keyed state opaque.
#[Swag.NoCopy, Swag.Opaque]
struct HmacSha256
{
    inner:       Hash.Sha256
    outer:       Hash.Sha256
    initialized: bool
}

impl HmacSha256
{
    // Creates an initialized HMAC-SHA-256 sequence for `key`.
    func create(key: [..] const u8)->HmacSha256
    {
        var result: #returntype
        result.reset(key)
        return result
    }

    // Replaces any previous keyed state and starts a new sequence for `key`.
    mtd reset(key: [..] const u8)
    {
        if .initialized
        {
            .clear()
        }

        keySha2Hmac!{#typeof(deref me), Hash.ShaBlockSize}(me, key)
    }

    // Includes `data` in the running authentication code.
    mtd update(data: [..] const u8)
    {
        Swag.assert(.initialized, "HMAC-SHA-256 needs an initialized sequence")
        .inner.update(data)
    }

    // Finalizes the sequence, returns its authentication code, and clears the keyed state.
    //
    // Call [[reset]] before reusing this value.
    mtd finalize()->HmacSha256Digest
    {
        Swag.assert(.initialized, "HMAC-SHA-256 needs an initialized sequence")
        let innerDigest = .inner.finishHmacInner()
        let outerDigest = .outer.finishHmacOuter!{8}(innerDigest)
        var result: #returntype
        writeSha2Digest!{u32, 8}(outerDigest, result.buffer)
        .clear()
        return result
    }

    // Clears all keyed state held by this value.
    mtd clear()
    {
        secureClear(me)
    }

    // Clears keyed state when this value leaves scope.
    mtd opDrop()
    {
        if .initialized
        {
            .clear()
        }
    }

    // Computes HMAC-SHA-256 for `data` in one operation.
    func compute(key, data: [..] const u8)->HmacSha256Digest
    {
        var hmac = HmacSha256.create(key)
        hmac.update(data)
        return hmac.finalize()
    }
}
