#global public
#global namespace Crypto
#global #[Swag.StrictSafety]

// Size in bytes of an XChaCha20-Poly1305 key.
public const XChaCha20Poly1305KeySize = ChaCha20KeySize

// Size in bytes of an XChaCha20-Poly1305 nonce.
public const XChaCha20Poly1305NonceSize = 24

// Size in bytes of an XChaCha20-Poly1305 authentication tag.
public const XChaCha20Poly1305TagSize = Poly1305TagSize

// The last eight bytes of the extended nonce follow four zero bytes.
private func xchacha20ShortNonce(nonce: [..] const u8)->[ChaCha20NonceSize] u8
{
    var result: #returntype
    Slice.copy(result[4 until], nonce[16 until 24])
    return result
}

// Encrypts and authenticates `plaintext` with XChaCha20-Poly1305.
//
// `key` holds 32 bytes, `nonce` 24, `tag` 16, and `ciphertext` exactly as many bytes as
// `plaintext`. `associatedData` is authenticated but not encrypted. Source and destination can
// be the same slice or disjoint; other overlaps are not supported. Associated data and ciphertext
// must be disjoint, as must the tag and ciphertext. A nonce must never repeat under one key. The
// extended nonce reduces accidental reuse risk but does not make reuse safe.
// Fails with [[Core.Errors.BadParameterError]] when a buffer has the wrong size.
public func xchacha20Poly1305Seal(key, nonce, plaintext, associatedData: [..] const u8, ciphertext: [..] u8, tag: [..] u8) fail
    where lends ciphertext
{
    if key.count != XChaCha20Poly1305KeySize or
       nonce.count != XChaCha20Poly1305NonceSize
    {
        fail Errors.BadParameterError{"XChaCha20-Poly1305 needs a 32-byte key and 24-byte nonce"}
    }

    if tag.count != XChaCha20Poly1305TagSize
    {
        fail Errors.BadParameterError{"XChaCha20-Poly1305 needs a 16-byte tag"}
    }

    if ciphertext.count != plaintext.count
    {
        fail Errors.BadParameterError{"XChaCha20-Poly1305 needs matching plaintext and ciphertext lengths"}
    }

    if partiallyOverlap(plaintext, ciphertext) or
       buffersOverlap(key, ciphertext) or
       buffersOverlap(nonce, ciphertext) or
       buffersOverlap(associatedData, ciphertext) or
       buffersOverlap(tag, ciphertext)
    {
        fail Errors.BadParameterError{"XChaCha20-Poly1305 ciphertext overlaps another buffer"}
    }

    var subkey = try hchacha20(key, nonce[until 16])
    defer secureClear(subkey)
    var shortNonce = xchacha20ShortNonce(nonce)
    defer secureClear(shortNonce)

    try chacha20Poly1305Seal(subkey, shortNonce, plaintext, associatedData, ciphertext, tag)
}

// Verifies and decrypts XChaCha20-Poly1305 ciphertext.
//
// Returns false for an invalid tag, a wrong tag size, or a plaintext buffer of another length;
// destination bytes are untouched when authentication fails. Plaintext may be the same slice
// as ciphertext or disjoint; partial overlap is unsupported. Fails with
// [[Core.Errors.BadParameterError]] when `key` does not hold 32 bytes or `nonce` 24.
public func xchacha20Poly1305Open(key, nonce, ciphertext, tag, associatedData: [..] const u8, plaintext: [..] u8)->bool fail
    where lends plaintext
{
    if key.count != XChaCha20Poly1305KeySize or
       nonce.count != XChaCha20Poly1305NonceSize
    {
        fail Errors.BadParameterError{"XChaCha20-Poly1305 needs a 32-byte key and 24-byte nonce"}
    }

    if tag.count != XChaCha20Poly1305TagSize or ciphertext.count != plaintext.count
    {
        return false
    }

    if partiallyOverlap(ciphertext, plaintext)
    {
        fail Errors.BadParameterError{"XChaCha20-Poly1305 plaintext partially overlaps ciphertext"}
    }

    var subkey = try hchacha20(key, nonce[until 16])
    defer secureClear(subkey)
    var shortNonce = xchacha20ShortNonce(nonce)
    defer secureClear(shortNonce)

    return try chacha20Poly1305Open(subkey, shortNonce, ciphertext, tag, associatedData, plaintext)
}
