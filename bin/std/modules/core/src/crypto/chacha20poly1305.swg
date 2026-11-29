#global namespace Crypto

// Size in bytes of a ChaCha20-Poly1305 key.
public const ChaCha20Poly1305KeySize = ChaCha20KeySize

// Size in bytes of a ChaCha20-Poly1305 nonce.
public const ChaCha20Poly1305NonceSize = ChaCha20NonceSize

// Size in bytes of a ChaCha20-Poly1305 authentication tag.
public const ChaCha20Poly1305TagSize = Poly1305TagSize

// Feeds one authenticated part, padding its end to a sixteen-byte block boundary.
private func updatePadded(mac: *Poly1305, data: const [..] u8)
{
    mac.update(data)

    let remainder = data.count % Poly1305BlockSize
    if remainder
    {
        var padding: [Poly1305BlockSize] u8
        mac.update(padding[0 until Poly1305BlockSize - remainder])
    }
}

private func authenticatePolyKey(authKey, associatedData, ciphertext: const [..] u8)->Poly1305Tag fail
{
    let lengths = [Math.nativeToLittleEndian(associatedData.count),
                   Math.nativeToLittleEndian(ciphertext.count)]
    const ShortAadLimit        = 64
    const ShortCiphertextLimit = 128
    if associatedData.count <= ShortAadLimit and ciphertext.count <= ShortCiphertextLimit
    {
        // Each section starts at its own block boundary before the two RFC length words.
        const BlockMask = Poly1305BlockSize - 1
        let ciphertextOffset = (associatedData.count + BlockMask) & ~cast(u64, BlockMask)
        let lengthOffset     = ciphertextOffset + ((ciphertext.count + BlockMask) & ~cast(u64, BlockMask))
        var frame: [ShortAadLimit + ShortCiphertextLimit + #sizeof(lengths)] u8
        defer secureClear(frame)
        if associatedData.count
        {
            Swag.memcpy(frame.buffer, associatedData.buffer, associatedData.count)
        }

        if ciphertext.count
        {
            Swag.memcpy(frame.buffer + ciphertextOffset, ciphertext.buffer, ciphertext.count)
        }

        Swag.memcpy(frame.buffer + lengthOffset, lengths.buffer, #sizeof(lengths))
        return try Poly1305.compute(authKey, frame[until lengthOffset + #sizeof(lengths)])
    }

    var mac = try Poly1305.create(authKey)
    updatePadded(&mac, associatedData)
    updatePadded(&mac, ciphertext)
    mac.update(Swag.makeSlice(cast(const [*] u8, lengths.buffer), #sizeof(lengths)))
    return mac.finalize()
}

// Computes the authentication tag over the associated data and the ciphertext.
//
// The trailing lengths are what stop an attacker from moving bytes between the
// two parts while keeping the tag valid.
func chacha20Poly1305Authenticate(key, nonce, associatedData, ciphertext: const [..] u8)->Poly1305Tag fail
{
    // The one-time Poly1305 key is the first half of key-stream block zero, so
    // every nonce gets a key it never shares with the payload it protects.
    var stream = try chacha20Block(key, 0, nonce)
    defer secureClear(stream)

    return try authenticatePolyKey(stream[until Poly1305KeySize], associatedData, ciphertext)
}

// Encrypts and authenticates `plaintext` with ChaCha20-Poly1305, RFC 8439.
//
// `key` holds 32 bytes, `nonce` 12, `tag` 16, and `ciphertext` exactly as many
// bytes as `plaintext`. `associatedData` is authenticated but not encrypted; pass
// an empty slice when there is none. `ciphertext` and `plaintext` can be the same
// slice; any other overlap is not supported.
//
// A nonce must never repeat under one key. Repeating it reveals the relationship
// between the two plaintexts and lets an observer forge tags for that key.
//
// This is a single pass over the data in each direction, unlike encrypting and
// then authenticating with separate primitives. Fails with
// [[Core.Errors.BadParameterError]] when a buffer has the wrong size.
//
// ```swag
// var nonce: [Crypto.ChaCha20Poly1305NonceSize] u8
// try Crypto.randomBytes(nonce)
//
// var ciphertext: [5] u8
// var tag: Crypto.Poly1305Tag
// try Crypto.chacha20Poly1305Seal(key, nonce, "hello", "", ciphertext, tag)
// ```
public func chacha20Poly1305Seal(key, nonce, plaintext, associatedData: const [..] u8, ciphertext: [..] u8, tag: [..] u8) fail
{
    if tag.count != ChaCha20Poly1305TagSize
    {
        fail Errors.BadParameterError{"ChaCha20-Poly1305 needs a 16-byte tag"}
    }

    if ciphertext.count != plaintext.count
    {
        fail Errors.BadParameterError{"ChaCha20-Poly1305 needs matching plaintext and ciphertext lengths"}

        // Block zero produced the one-time authentication key, so the payload starts
        // at block one.
    }

    var computed: Poly1305Tag
    if plaintext.count and plaintext.count <= 3 * ChaCha20BlockSize
    {
        var authKey: [Poly1305KeySize] u8
        defer secureClear(authKey)
        try chacha20SealShort(key, nonce, plaintext, ciphertext, &authKey)
        computed = try authenticatePolyKey(authKey, associatedData, ciphertext)
    }
    else
    {
        // Block zero supplies the authentication key, so payload starts at block one.
        try chacha20Xor(key, nonce, plaintext, ciphertext, 1)
        computed = try chacha20Poly1305Authenticate(key, nonce, associatedData, ciphertext)
    }

    Swag.memcpy(tag.buffer, &computed[0], ChaCha20Poly1305TagSize)
    secureClear(computed)
}

// Verifies and decrypts `ciphertext` with ChaCha20-Poly1305, RFC 8439.
//
// Returns whether the tag was valid. `plaintext` is only written when it was, so
// a caller never observes unauthenticated bytes. A false result means the key,
// the nonce, the associated data, the ciphertext, or the tag does not match what
// was sealed; it does not say which. A wrong tag size or a `plaintext` of another
// length than `ciphertext` also returns false. Fails with
// [[Core.Errors.BadParameterError]] when `key` does not hold 32 bytes or `nonce` 12.
public func chacha20Poly1305Open(key, nonce, ciphertext, tag, associatedData: const [..] u8, plaintext: [..] u8)->bool fail
{
    if tag.count != ChaCha20Poly1305TagSize or ciphertext.count != plaintext.count
    {
        return false
    }

    var computed = try chacha20Poly1305Authenticate(key, nonce, associatedData, ciphertext)
    defer secureClear(computed)
    if not constantTimeEqual(computed, tag)
    {
        return false
    }

    try chacha20Xor(key, nonce, ciphertext, plaintext, 1)
    return true
}
