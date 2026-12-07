#global if #command == Swag.CompilerCommand.Test
#global private

using Swag

func aesXtsHexDigit(value: u8)->u8
{
    if value >= '0' and value <= '9'
    {
        return value - '0'
    }

    return (value - 'a') + 10
}

func aesXtsHexBytes(text: string)->Array!{u8}
{
    var result: #returntype
    result.reserve(text.count / 2)
    var index = 0_u64
    while index + 1 < text.count
    {
        result.add(cast(u8, (aesXtsHexDigit(text[index]) << 4) | aesXtsHexDigit(text[index + 1])))
        index += 2
    }

    return result
}

#test
{
    // AES-128-XTS ciphertext stealing vector, cross-checked with OpenSSL EVP XTS.
    let key       = aesXtsHexBytes("000102030405060708090a0b0c0d0e0f101112131415161718191a1b1c1d1e1f")
    let tweak     = aesXtsHexBytes("000102030405060708090a0b0c0d0e0f")
    let plaintext = aesXtsHexBytes("000102030405060708090a0b0c0d0e0f101112131415161718191a1b1c1d1e")
    let expected  = aesXtsHexBytes("6893fb9867b3982bf0415031253b1cacb62412371f8d7cf1e27c05af1a83d9")
    var ciphertext: [31] u8
    expect Crypto.aesXtsCrypt(key.toSlice(), tweak.toSlice(), plaintext.toSlice(), ciphertext, false)
    Swag.require(Crypto.constantTimeEqual(ciphertext, expected.toSlice()))
    expect Crypto.aesXtsCrypt(key.toSlice(), tweak.toSlice(), ciphertext, ciphertext, true)
    Swag.require(Crypto.constantTimeEqual(ciphertext, plaintext.toSlice()))
}

#test
{
    // AES-256-XTS verifies the other standard combined key size over full blocks.
    let key      = aesXtsHexBytes("000102030405060708090a0b0c0d0e0f101112131415161718191a1b1c1d1e1f202122232425262728292a2b2c2d2e2f303132333435363738393a3b3c3d3e3f")
    let tweak    = aesXtsHexBytes("000102030405060708090a0b0c0d0e0f")
    let data     = aesXtsHexBytes("000102030405060708090a0b0c0d0e0f101112131415161718191a1b1c1d1e1f")
    let expected = aesXtsHexBytes("b82298441f93d2a0ad34668c7df66e4c9ce4d6a936a41f0f8983a38c00a32efd")
    var output: [32] u8
    expect Crypto.aesXtsCrypt(key.toSlice(), tweak.toSlice(), data.toSlice(), output, false)
    Swag.require(Crypto.constantTimeEqual(output, expected.toSlice()))
    expect Crypto.aesXtsCrypt(key.toSlice(), tweak.toSlice(), output, output, true)
    Swag.require(Crypto.constantTimeEqual(output, data.toSlice()))
}

#test
{
    // OpenSSL EVP XTS vector over two groups of four blocks and a stolen final byte.
    let key      = #stringof("0123456789abcdefghijklmnopqrstuv", "vutsrqponmlkjihgfedcba9876543210")
    let expected = aesXtsHexBytes(#stringof(
        "6fdd01b99ad3db1052fbee3c26842937d6da671e360e5f32d5ba3ba463c2f25d",
        "a588ff2057d1b34357b82562a141b2e725bf347707d851508733c416adb9b122",
        "4c0e115d99478ed45c34238c1b6537e1e3b9f7b36ea225846393b9e432c2e2ff",
        "c5f40c2ab7627043df834ffda2708412153932b5f1c86ed1102bfc0802c4f41b",
        "4354f7ffb7803a7f47d277574401b799a7"))
    var storage: [147] u8
    storage[0]   = 0xA5
    storage[146] = 0x5A
    let data = storage[1 until 146]
    for index in data.count
    {
        data[index] = cast(u8, (index * 13 + 7) & 0xFF)
    }

    expect Crypto.aesXtsCrypt(key, "0123456789abcdef", data, data, false)
    Swag.require(Crypto.constantTimeEqual(data, expected.toSlice()))
    expect Crypto.aesXtsCrypt(key, "0123456789abcdef", data, data, true)
    for index in data.count
    {
        Swag.require(data[index] == cast(u8, (index * 13 + 7) & 0xFF))
    }

    Swag.require(storage[0] == 0xA5 and storage[146] == 0x5A)
}

#test
{
    var key:    [32] u8
    var tweak:  [Crypto.AesXtsTweakSize] u8
    var input:  [15] u8
    var output: [15] u8
    var error:  Swag.Error
    discard catch Crypto.aesXtsCrypt(key, tweak, input, output, false) into error
    Swag.require(error.value() is Errors.BadParameterError)

    var shortKey: [48] u8
    var block:    [16] u8
    discard catch Crypto.aesXtsCrypt(shortKey, tweak, block, block, false) into error
    Swag.require(error.value() is Errors.BadParameterError)
}

#test
{
    // OpenSSL AES-128-XTS vector spanning eight-block groups, a single block and ciphertext stealing.
    let key = aesXtsHexBytes("000102030405060708090a0b0c0d0e0f101112131415161718191a1b1c1d1e1f")
    let expected: Hash.Sha256.Digest = [0x409AAD0B, 0x63EEA71A, 0xCCBE094F, 0x78267DCA, 0xDAD2AE8F, 0xFF68499A, 0x27D1BE0C, 0x859130CC]
    var storage:  [4131] u8
    storage[0]    = 0xA5
    storage[4130] = 0x5A
    let data = storage[1 until 4130]
    for index in data.count
    {
        data[index] = cast(u8, (index * 13 + 7) & 0xFF)
    }

    expect Crypto.aesXtsCrypt(key.toSlice(), "0123456789abcdef", data, data, false)
    Swag.require(Slice.equals(Hash.Sha256.compute(data), expected))
    expect Crypto.aesXtsCrypt(key.toSlice(), "0123456789abcdef", data, data, true)
    for index in data.count
    {
        Swag.require(data[index] == cast(u8, (index * 13 + 7) & 0xFF))
    }

    Swag.require(storage[0] == 0xA5 and storage[4130] == 0x5A)
}

#test
{
    // Cover immediately before, at and after the 432-block wide-key cutoff.
    let key = #stringof("0123456789abcdefghijklmnopqrstuv", "vutsrqponmlkjihgfedcba9876543210")
    let expected6911: Hash.Sha256.Digest = [0x6776F6AB, 0x03DB0375, 0x1A1E73C7, 0x6421BFAC, 0x134A1655, 0x946E2E14, 0xF2CE93EA, 0x469DEE43]
    var storage6911:  [6913] u8
    storage6911[0]    = 0xA5
    storage6911[6912] = 0x5A
    let data6911 = storage6911[1 until 6912]
    for index in data6911.count
    {
        data6911[index] = cast(u8, (index * 13 + 7) & 0xFF)
    }

    expect Crypto.aesXtsCrypt(key, "0123456789abcdef", data6911, data6911, false)
    Swag.require(Slice.equals(Hash.Sha256.compute(storage6911[0 until 6913]), expected6911))
    expect Crypto.aesXtsCrypt(key, "0123456789abcdef", data6911, data6911, true)
    for index in data6911.count
    {
        Swag.require(data6911[index] == cast(u8, (index * 13 + 7) & 0xFF))
    }

    Swag.require(storage6911[0] == 0xA5 and storage6911[6912] == 0x5A)

    let expected6912: Hash.Sha256.Digest = [0x4EBBCD90, 0xBDDF2125, 0x5F7FAA30, 0xAD81E866, 0x2392324B, 0xF76A1AA8, 0x7C921F17, 0x0A0CB806]
    var storage6912:  [6914] u8
    storage6912[0]    = 0xA5
    storage6912[6913] = 0x5A
    let data6912 = storage6912[1 until 6913]
    for index in data6912.count
    {
        data6912[index] = cast(u8, (index * 13 + 7) & 0xFF)
    }

    expect Crypto.aesXtsCrypt(key, "0123456789abcdef", data6912, data6912, false)
    Swag.require(Slice.equals(Hash.Sha256.compute(storage6912[0 until 6914]), expected6912))
    expect Crypto.aesXtsCrypt(key, "0123456789abcdef", data6912, data6912, true)
    for index in data6912.count
    {
        Swag.require(data6912[index] == cast(u8, (index * 13 + 7) & 0xFF))
    }

    Swag.require(storage6912[0] == 0xA5 and storage6912[6913] == 0x5A)

    let expected6913: Hash.Sha256.Digest = [0xA09C321D, 0x56D5B82C, 0x3CAC4733, 0x943E086F, 0xEA7C6DFF, 0xA619AA23, 0x26559156, 0x5AFAA225]
    var storage6913:  [6915] u8
    storage6913[0]    = 0xA5
    storage6913[6914] = 0x5A
    let data6913 = storage6913[1 until 6914]
    for index in data6913.count
    {
        data6913[index] = cast(u8, (index * 13 + 7) & 0xFF)
    }

    expect Crypto.aesXtsCrypt(key, "0123456789abcdef", data6913, data6913, false)
    Swag.require(Slice.equals(Hash.Sha256.compute(storage6913[0 until 6915]), expected6913))
    expect Crypto.aesXtsCrypt(key, "0123456789abcdef", data6913, data6913, true)
    for index in data6913.count
    {
        Swag.require(data6913[index] == cast(u8, (index * 13 + 7) & 0xFF))
    }

    Swag.require(storage6913[0] == 0xA5 and storage6913[6914] == 0x5A)
}
