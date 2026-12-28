#global #[Swag.StrictSafety, Swag.NeverLocks]
#global public
#global namespace Crypto

// Maximum output size for HKDF-SHA-256, in bytes.
public const HkdfSha256MaxOutputSize = 255 * 32

// Maximum output size for HKDF-SHA-512, in bytes.
public const HkdfSha512MaxOutputSize = 255 * 64

// Maximum output size for HKDF-SHA-224, in bytes.
public const HkdfSha224MaxOutputSize = 255 * 28

// Maximum output size for HKDF-SHA-384, in bytes.
public const HkdfSha384MaxOutputSize = 255 * 48

private func deriveHkdf!{Hmac, Digest}(salt, inputKeyMaterial, info: [..] const u8, destination: [..] u8)
{
    if not destination.count
    {
        return
    }

    var pseudoRandomKey = Hmac.compute(salt, inputKeyMaterial)
    defer secureClear(pseudoRandomKey)
    if buffersOverlap(info, destination)
    {
        var infoCopy: Array!{u8}
        infoCopy.add(info)
        defer secureClear(infoCopy.toSlice())
        expandHkdf!{Hmac, Digest}(pseudoRandomKey, infoCopy.toSlice(), destination)
    }
    else
    {
        expandHkdf!{Hmac, Digest}(pseudoRandomKey, info, destination)
    }
}

// Writes the output blocks of a key. `info` shares no storage with `destination`.
private func expandHkdf!{Hmac, Digest}(pseudoRandomKey, info: [..] const u8, destination: [..] u8)
{
    // Expansion uses the same inner and outer pad state for every block.
    let keyed = Hmac.create(pseudoRandomKey)
    var hmac:     Hmac
    var previous: Digest
    defer secureClear(previous)

    let blockCount = (destination.count - 1) / #sizeof(Digest) + 1
    for block in 1 to blockCount
    {
        restoreHmacPrefix(ref hmac, ref keyed)
        if block > 1
        {
            hmac.update(previous)
        }

        let blockIndex = [cast(u8, block)]
        hmac.update(info)
        hmac.update(blockIndex)
        previous = hmac.finalize()

        let offset = (block - 1) * #sizeof(Digest)
        let count  = Math.min(destination.count - offset, #sizeof(Digest))
        Slice.copy(destination[offset until offset + count], previous[until count])
    }
}

// Derives key material with HKDF-SHA-256 as specified by RFC 5869.
//
// `destination` may be empty. Output may overlap `info`; the original info bytes are preserved.
// An empty salt uses the RFC 5869 zero-filled default. Fails when output exceeds 255 SHA-256 blocks.
func hkdfSha256(salt, inputKeyMaterial, info: [..] const u8, destination: [..] u8) fail
{
    if destination.count > HkdfSha256MaxOutputSize
    {
        fail Errors.BadParameterError{"HKDF-SHA-256 output exceeds 255 digest blocks"}
    }

    deriveHkdf!{HmacSha256, HmacSha256Digest}(salt, inputKeyMaterial, info, destination)
}

// Derives key material with HKDF-SHA-512 as specified by RFC 5869.
//
// `destination` may be empty. Output may overlap `info`; the original info bytes are preserved.
// An empty salt uses the RFC 5869 zero-filled default. Fails when output exceeds 255 SHA-512 blocks.
func hkdfSha512(salt, inputKeyMaterial, info: [..] const u8, destination: [..] u8) fail
{
    if destination.count > HkdfSha512MaxOutputSize
    {
        fail Errors.BadParameterError{"HKDF-SHA-512 output exceeds 255 digest blocks"}
    }

    deriveHkdf!{HmacSha512, HmacSha512Digest}(salt, inputKeyMaterial, info, destination)
}

// Derives key material with HKDF-SHA-224 as specified by RFC 5869.
//
// `destination` may be empty. Output may overlap `info`; the original info bytes are preserved.
// An empty salt uses the RFC 5869 zero-filled default. Fails when output exceeds 255 SHA-224 blocks.
func hkdfSha224(salt, inputKeyMaterial, info: [..] const u8, destination: [..] u8) fail
{
    if destination.count > HkdfSha224MaxOutputSize
    {
        fail Errors.BadParameterError{"HKDF-SHA-224 output exceeds 255 digest blocks"}
    }

    deriveHkdf!{HmacSha224, HmacSha224Digest}(salt, inputKeyMaterial, info, destination)
}

// Derives key material with HKDF-SHA-384 as specified by RFC 5869.
//
// `destination` may be empty. Output may overlap `info`; the original info bytes are preserved.
// An empty salt uses the RFC 5869 zero-filled default. Fails when output exceeds 255 SHA-384 blocks.
func hkdfSha384(salt, inputKeyMaterial, info: [..] const u8, destination: [..] u8) fail
{
    if destination.count > HkdfSha384MaxOutputSize
    {
        fail Errors.BadParameterError{"HKDF-SHA-384 output exceeds 255 digest blocks"}
    }

    deriveHkdf!{HmacSha384, HmacSha384Digest}(salt, inputKeyMaterial, info, destination)
}
