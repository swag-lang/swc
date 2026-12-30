#global internal
#global namespace Pdf

using Core, Core.Errors

func passwordError(rejected: bool)->PasswordError
{
    if rejected
    {
        return PasswordError{"PDF user password was rejected", rejected: true}
    }

    return PasswordError{"PDF requires a user password"}
}

private const Aes256PasswordLimit = 127

private func storeDigest!{T}(target: [..] u8, words: [..] const T)->u64
    when T == u32 or T == u64
{
    const WordSize = #sizeof(T)
    for word, i in words
    {
        for byte in WordSize
        {
            target[i * WordSize + byte] = Math.byteAt(word, WordSize - 1 - byte)
        }
    }

    return words.count * WordSize
}

// Algorithm 2.B repeats the password and digest, encrypts the repeated input, then
// chooses a SHA-2 digest family from the first ciphertext block.
private func aes256PasswordHash(password, salt: [..] const u8, revision: s64)->[32] u8 fail
{
    var input: [Aes256PasswordLimit + 8] u8
    defer Crypto.secureClear(input)
    Memory.copy(ref input[0], password.buffer, password.count)
    Memory.copy(ref input[password.count], salt.buffer, salt.count)
    var initialWords = Hash.Sha256.compute(input[until password.count + salt.count])
    defer Crypto.secureClear(initialWords)
    var initial: [32] u8
    defer Crypto.secureClear(initial)
    discard storeDigest(initial, initialWords)
    if revision == 5
    {
        return initial
    }

    var digest: [64] u8
    defer Crypto.secureClear(digest)
    Memory.copy(ref digest[0], ref initial[0], initial.count)
    var digestLength = cast(u64, initial.count)
    var ciphertext: [(Aes256PasswordLimit + 64) * 64] u8
    defer Crypto.secureClear(ciphertext)
    var block: [16] u8
    defer Crypto.secureClear(block)
    var previous: [16] u8
    defer Crypto.secureClear(previous)

    // At round 287 the last ciphertext byte is always at most round - 32.
    for round in 1 until 288
    {
        let repeatLength = password.count + digestLength
        let length       = repeatLength * 64
        for i in 64_u32
        {
            let start = i * repeatLength
            Memory.copy(ref ciphertext[start], password.buffer, password.count)
            Memory.copy(ref ciphertext[start + password.count], ref digest[0], digestLength)
        }

        var aes = try Crypto.Aes.create(digest[until 16])
        Memory.copy(ref previous[0], ref digest[16], 16)
        for blockIndex in length / 16
        {
            let offset = blockIndex * 16
            for i in 16_u32
            {
                block[i] = ciphertext[offset + i] ^ previous[i]
            }

            try aes.encryptBlock(block, previous)
            Memory.copy(ref ciphertext[offset], ref previous[0], 16)
        }

        // The first block interpreted as a big-endian integer modulo three is its byte sum modulo three.
        var hashChoice: u64
        for byte in ciphertext[until 16]
        {
            hashChoice += byte
        }

        let data = ciphertext[until length]
        switch hashChoice % 3
        {
        case 0:
            var next = Hash.Sha256.compute(data)
            digestLength = storeDigest(digest, next)
            Crypto.secureClear(next)

        case 1:
            var next = Hash.Sha384.compute(data)
            digestLength = storeDigest(digest, next)
            Crypto.secureClear(next)

        default:
            var next = Hash.Sha512.compute(data)
            digestLength = storeDigest(digest, next)
            Crypto.secureClear(next)
        }

        if round >= 64 and cast(s32, ciphertext[length - 1]) <= round - 32
        {
            break
        }
    }

    // Only the first 32 bytes are used even when a round selected SHA-384 or SHA-512.
    var result: #returntype
    Memory.copy(ref result[0], ref digest[0], result.count)
    return result
}

impl PdfParser
{
    mtd initializeAes256(dictionary: u32, password: [..] const u8) fail
        where ends .nodes
    {
        let user        = .dict(dictionary, "U")
        let encrypted   = .dict(dictionary, "UE")
        let permissions = .dict(dictionary, "Perms")
        if user == InvalidNode or
           encrypted == InvalidNode or
           permissions == InvalidNode or
           .nodes[user].text.count != 48 or
           .nodes[encrypted].text.count != 32 or
           .nodes[permissions].text.count != 16
        {
            fail InvalidFormatError{"PDF AES-256 security parameters are incomplete"}
        }

        let authentication = .nodes[user].text.toSlice()
        let credential     = password[until Math.min(password.count, Aes256PasswordLimit)]
        var validation     = try aes256PasswordHash(credential, authentication[32 until 40], .encryptionRevision)
        defer Crypto.secureClear(validation)
        if not Crypto.constantTimeEqual(validation, authentication[until 32])
        {
            fail passwordError(password.count != 0)
        }

        var wrappingKey = try aes256PasswordHash(credential, authentication[40 until 48], .encryptionRevision)
        defer Crypto.secureClear(wrappingKey)
        var wrappingAes = try Crypto.Aes.create(wrappingKey)
        let wrapped     = .nodes[encrypted].text.toSlice()
        try wrappingAes.decryptBlock(wrapped[until 16], .encryptionKey[until 16])
        try wrappingAes.decryptBlock(wrapped[16 until], .encryptionKey[16 until])
        for i in 16
        {
            .encryptionKey[i + 16] ^= wrapped[i]
        }

        var keyAes = try Crypto.Aes.create(.encryptionKey)
        var decoded: [16] u8
        defer Crypto.secureClear(decoded)
        try keyAes.decryptBlock(.nodes[permissions].text.toSlice(), decoded)
        let flags = try .encryptionPermissionMask(dictionary)
        if Math.make32(decoded[3], decoded[2], decoded[1], decoded[0]) != flags or
           decoded[4] != 255 or
           decoded[5] != 255 or
           decoded[6] != 255 or
           decoded[7] != 255 or
           decoded[8] != (.encryptMetadata ? 'T' : 'F') or
           decoded[9] != 'a' or
           decoded[10] != 'd' or
           decoded[11] != 'b'
        {
            fail InvalidFormatError{"PDF AES-256 document permissions do not match the security dictionary"}
        }

        .encryptionKeyLength = .encryptionKey.count
    }
}
