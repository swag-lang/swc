#global #[Swag.StrictSafety]
#global private

func assertAesVector(keyText, expectedText: string)
{
    let key       = hexBytes(keyText)
    let plaintext = hexBytes("00112233445566778899aabbccddeeff")
    let expected  = hexBytes(expectedText)
    var ciphertext: [Crypto.AesBlockSize] u8
    var decrypted:  [Crypto.AesBlockSize] u8
    var aes       = expect Crypto.Aes.create(key.toSlice())
    expect aes.encryptBlock(plaintext.toSlice(), ciphertext)
    Swag.require(Crypto.constantTimeEqual(ciphertext, expected.toSlice()))
    expect aes.decryptBlock(ciphertext, decrypted)
    Swag.require(Crypto.constantTimeEqual(decrypted, plaintext.toSlice()))
}

#test
{
    // FIPS 197 test block for AES-128, AES-192, and AES-256.
    assertAesVector("000102030405060708090a0b0c0d0e0f", "69c4e0d86a7b0430d8cdb78070b4c55a")
    assertAesVector("000102030405060708090a0b0c0d0e0f1011121314151617", "dda97ca4864cdfe06eaf70a0ec0d7191")
    assertAesVector("000102030405060708090a0b0c0d0e0f101112131415161718191a1b1c1d1e1f", "8ea2b7ca516745bfeafc49904b496089")
}

#test
{
    var invalidKey: [17] u8
    requireError(try Crypto.Aes.create(invalidKey), Errors.BadParameterError)

    var aes:    Crypto.Aes
    var block:  [16] u8
    var output: [16] u8
    requireError(try aes.encryptBlock(block, output), Errors.BadParameterError)

    var key: [16] u8
    expect aes.reset(key)
    var shortBlock: [15] u8
    requireError(try aes.encryptBlock(shortBlock, output), Errors.BadParameterError)
}

#test
{
    let key       = hexBytes("000102030405060708090a0b0c0d0e0f")
    let plaintext = hexBytes("00112233445566778899aabbccddeeff")
    let expected  = hexBytes("69c4e0d86a7b0430d8cdb78070b4c55a")
    var aes       = expect Crypto.Aes.create(key.toSlice())
    var inPlace: [16] u8
    Slice.copy(inPlace[to], plaintext.toSlice())
    expect aes.encryptBlock(inPlace, inPlace)
    Swag.require(Crypto.constantTimeEqual(inPlace, expected.toSlice()))
    expect aes.decryptBlock(inPlace, inPlace)
    Swag.require(Crypto.constantTimeEqual(inPlace, plaintext.toSlice()))
    aes.clear()
}
