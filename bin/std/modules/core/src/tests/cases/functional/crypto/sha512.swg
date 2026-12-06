#global if #command == Swag.CompilerCommand.Test
#global private

func sha512HexDigit(value: u8)->u8
{
    if value >= '0' and value <= '9'
    {
        return value - '0'
    }

    return (value - 'a') + 10
}

func sha512HexBytes(text: string)->Array!{u8}
{
    var result: #returntype
    result.reserve(text.count / 2)
    var index = 0_u64
    while index + 1 < text.count
    {
        result.add(cast(u8, ((sha512HexDigit(text[index]) << 4) | sha512HexDigit(text[index + 1]))))
        index += 2
    }

    return result
}

func sha512DigestBytes(digest: Hash.Sha512.Digest)->[64] u8
{
    var result: #returntype
    for index in digest.count
    {
        for byte in 8
        {
            result[index * 8 + byte] = Math.byteAt(digest[index], 7 - byte)
        }
    }

    return result
}

func sha384DigestBytes(digest: Hash.Sha384.Digest)->[48] u8
{
    var result: #returntype
    for index in digest.count
    {
        for byte in 8
        {
            result[index * 8 + byte] = Math.byteAt(digest[index], 7 - byte)
        }
    }

    return result
}

func sha512_224DigestBytes(digest: Hash.Sha512_224.Digest)->[28] u8
{
    var result: #returntype
    for index in digest.count
    {
        for byte in 4
        {
            result[index * 4 + byte] = Math.byteAt(digest[index], 3 - byte)
        }
    }

    return result
}

func sha512_256DigestBytes(digest: Hash.Sha512_256.Digest)->[32] u8
{
    var result: #returntype
    for index in digest.count
    {
        for byte in 8
        {
            result[index * 8 + byte] = Math.byteAt(digest[index], 7 - byte)
        }
    }

    return result
}

#test
{
    let empty512 = sha512HexBytes("cf83e1357eefb8bdf1542850d66d8007d620e4050b5715dc83f4a921d36ce9ce47d0d13c5d85f2b0ff8318d2877eec2f63b931bd47417a81a538327af927da3e")
    let abc512   = sha512HexBytes("ddaf35a193617abacc417349ae20413112e6fa4e89a97ea20a9eeee64b55d39a2192992a274fc1a836ba3c23a3feebbd454d4423643ce80e2a9ac94fa54ca49f")
    let empty384 = sha512HexBytes("38b060a751ac96384cd9327eb1b1e36a21fdb71114be07434c0cc7bf63f6e1da274edebfe76f65fbd51ad2f14898b95b")
    let abc384   = sha512HexBytes("cb00753f45a35e8bb5a03d699ac65007272c32ab0eded1631a8b605a43ff5bed8086072ba1e7cc2358baeca134c825a7")

    Swag.require(Crypto.constantTimeEqual(sha512DigestBytes(Hash.Sha512.compute("")), empty512.toSlice()))
    Swag.require(Crypto.constantTimeEqual(sha512DigestBytes(Hash.Sha512.compute("abc")), abc512.toSlice()))
    Swag.require(Crypto.constantTimeEqual(sha384DigestBytes(Hash.Sha384.compute("")), empty384.toSlice()))
    Swag.require(Crypto.constantTimeEqual(sha384DigestBytes(Hash.Sha384.compute("abc")), abc384.toSlice()))
}

#test
{
    var input: [400] u8
    for index in input.count
    {
        input[index] = cast(u8, ((index * 29 + 7) & 0xFF))
    }

    for split in [0_u64, 1, 111, 112, 113, 127, 128, 129, 255, 256, 399, 400]
    {
        var sha512: Hash.Sha512
        sha512.update(input[until split])
        sha512.update(input[split to])
        let expected512 = Hash.Sha512.compute(input)
        Swag.require(Crypto.constantTimeEqual(sha512DigestBytes(sha512.finalize()), sha512DigestBytes(expected512)))

        var sha384: Hash.Sha384
        sha384.update(input[until split])
        sha384.update(input[split to])
        let expected384 = Hash.Sha384.compute(input)
        Swag.require(Crypto.constantTimeEqual(sha384DigestBytes(sha384.finalize()), sha384DigestBytes(expected384)))
    }
}

#test
{
    let key         = cast([..] const u8, "Jefe")
    let data        = cast([..] const u8, "what do ya want for nothing?")
    let expected512 = sha512HexBytes("164b7a7bfcf819e2e395fbe73b56e0a387bd64222e831fd610270cd7ea2505549758bf75c05a994a6d034f65f8f0e6fdcaeab1a34d4a6b4b636e070a38bce737")
    let expected384 = sha512HexBytes("af45d2e376484031617f78d2b58a6b1b9c7ef464f5a01b47e42ec3736322445e8e2240ca5e69e2c78b3239ecfab21649")
    Swag.require(Crypto.constantTimeEqual(Crypto.HmacSha512.compute(key, data), expected512.toSlice()))
    Swag.require(Crypto.constantTimeEqual(Crypto.HmacSha384.compute(key, data), expected384.toSlice()))

    var incremental = Crypto.HmacSha512.create(key)
    incremental.update(data[until 9])
    incremental.update(data[9 to])
    Swag.require(Crypto.constantTimeEqual(incremental.finalize(), expected512.toSlice()))
    Swag.require(not incremental.initialized)
}

#test
{
    var key: [131] u8
    Memory.set(key.buffer, 0xAA_u8, key.count)
    let data        = cast([..] const u8, "Test Using Larger Than Block-Size Key - Hash Key First")
    let expected512 = sha512HexBytes("80b24263c7c1a3ebb71493c1dd7be8b49b46d1f41b4aeec1121b013783f8f3526b56d037e05f2598bd0fd2215d6a1e5295e64f73f63f0aec8b915a985d786598")
    let expected384 = sha512HexBytes("4ece084485813e9088d2c63a041bc5b44f9ef1012a2b588f3cd11f05033ac4c60c2ef6ab4030fe8296248df163f44952")
    Swag.require(Crypto.constantTimeEqual(Crypto.HmacSha512.compute(key, data), expected512.toSlice()))
    Swag.require(Crypto.constantTimeEqual(Crypto.HmacSha384.compute(key, data), expected384.toSlice()))
}

#test
{
    let empty512_224 = sha512HexBytes("6ed0dd02806fa89e25de060c19d3ac86cabb87d6a0ddd05c333b84f4")
    let abc512_224   = sha512HexBytes("4634270f707b6a54daae7530460842e20e37ed265ceee9a43e8924aa")
    let empty512_256 = sha512HexBytes("c672b8d1ef56ed28ab87c3622c5114069bdd3ad7b8f9737498d0c01ecef0967a")
    let abc512_256   = sha512HexBytes("53048e2681941ef99b2e29b76b4c7dabe4c2d0c634fc6d46e0e2f13107e7af23")
    Swag.require(Crypto.constantTimeEqual(sha512_224DigestBytes(Hash.Sha512_224.compute("")), empty512_224.toSlice()))
    Swag.require(Crypto.constantTimeEqual(sha512_224DigestBytes(Hash.Sha512_224.compute("abc")), abc512_224.toSlice()))
    Swag.require(Crypto.constantTimeEqual(sha512_256DigestBytes(Hash.Sha512_256.compute("")), empty512_256.toSlice()))
    Swag.require(Crypto.constantTimeEqual(sha512_256DigestBytes(Hash.Sha512_256.compute("abc")), abc512_256.toSlice()))

    var input: [400] u8
    for index in input.count
    {
        input[index] = cast(u8, (index * 29 + 7) & 0xFF)
    }

    let expected224 = sha512_224DigestBytes(Hash.Sha512_224.compute(input))
    let expected256 = sha512_256DigestBytes(Hash.Sha512_256.compute(input))
    for split in [0_u64, 1, 111, 112, 113, 127, 128, 129, 255, 256, 399, 400]
    {
        var sha512_224: Hash.Sha512_224
        sha512_224.update(input[until split])
        sha512_224.update(input[split to])
        Swag.require(Crypto.constantTimeEqual(sha512_224DigestBytes(sha512_224.finalize()), expected224))

        var sha512_256: Hash.Sha512_256
        sha512_256.update(input[until split])
        sha512_256.update(input[split to])
        Swag.require(Crypto.constantTimeEqual(sha512_256DigestBytes(sha512_256.finalize()), expected256))
    }
}

// Fills `count` bytes from a linear congruential sequence, so no two blocks repeat.
#[Swag.Safety(.Overflow, false)]
func sha512PatternBytes(count: u64)->Array!{u8}
{
    var result: #returntype
    result.resize(count)
    var state = 1_u32
    for index in count
    {
        state         = state * 1664525 + 1013904223
        result[index] = cast(u8, state >> 24)
    }

    return result
}

// One block per update takes the single-block path, while one call with many blocks pairs them.
func sha512BlockByBlock(data: [..] const u8)->Hash.Sha512.Digest
{
    var hash: Hash.Sha512
    var start = 0_u64
    while start < data.count
    {
        let stop = Math.min(start + Hash.Sha512BlockSize, data.count)
        hash.update(data[start until stop])
        start = stop
    }

    return hash.finalize()
}

func sha384BlockByBlock(data: [..] const u8)->Hash.Sha384.Digest
{
    var hash: Hash.Sha384
    var start = 0_u64
    while start < data.count
    {
        let stop = Math.min(start + Hash.Sha512BlockSize, data.count)
        hash.update(data[start until stop])
        start = stop
    }

    return hash.finalize()
}

#test
{
    var million: Array!{u8}
    million.resize(1_000_000)
    for index in million.count
    {
        million[index] = 'a'
    }

    let message = million.toSlice()
    let key     = cast([..] const u8, "Jefe")

    let expected512     = sha512HexBytes("e718483d0ce769644e2e42c7bc15b4638e1f98b13b2044285632a803afa973ebde0ff244877ea60a4cb0432ce577c31beb009c5c2c49aa2e4eadb217ad8cc09b")
    let expected384     = sha512HexBytes("9d0e1809716474cb086e834e310a4a1ced149e9c00f248527972cec5704c2a5b07b8b3dc38ecc4ebae97ddd87f3d8985")
    let expected224     = sha512HexBytes("37ab331d76f0d36de422bd0edeb22a28accd487b7a8453ae965dd287")
    let expected256     = sha512HexBytes("9a59a052930187a97038cae692f30708aa6491923ef5194394dc68d56c74fb21")
    let expectedHmac512 = sha512HexBytes("ce26a5405bb0a65fc083f606fa5878c8bf9793b2078d1872f94c52b7dd165cbf6b1ab71e807a4b43a593ee89d6c8f72ab603b68d83d60ce9fb8e2d4e29f6999d")
    let expectedHmac384 = sha512HexBytes("94bfff6e616011a463a4a788691e4fc7ee5d7a78229d17c6346d63d6a27adebcbb6251916ea2d99221b08642bd9c2f86")
    Swag.require(Crypto.constantTimeEqual(sha512DigestBytes(Hash.Sha512.compute(message)), expected512.toSlice()))
    Swag.require(Crypto.constantTimeEqual(sha384DigestBytes(Hash.Sha384.compute(message)), expected384.toSlice()))
    Swag.require(Crypto.constantTimeEqual(sha512_224DigestBytes(Hash.Sha512_224.compute(message)), expected224.toSlice()))
    Swag.require(Crypto.constantTimeEqual(sha512_256DigestBytes(Hash.Sha512_256.compute(message)), expected256.toSlice()))
    Swag.require(Crypto.constantTimeEqual(Crypto.HmacSha512.compute(key, message), expectedHmac512.toSlice()))
    Swag.require(Crypto.constantTimeEqual(Crypto.HmacSha384.compute(key, message), expectedHmac384.toSlice()))
}

#test
{
    let data  = sha512PatternBytes((1 << 20) + 300)
    let bytes = data.toSlice()

    let expected512 = sha512HexBytes("b9023721165c923f2dfad4a61c5ffe9bd4fbb92f7b20a5b04becdf536e0a66453e26b51c673461ec9bfa3ac97a2abdabe86358e8f9161d8d4db073062c992f0a")
    let expected384 = sha512HexBytes("7632bac3cff54d68283e5528b5f661c2517b1fd5094e1e8ffb3748bf6cc237b72cc430e3eb0fb8e5aecb059dcc3e0f59")
    Swag.require(Crypto.constantTimeEqual(sha512DigestBytes(Hash.Sha512.compute(bytes)), expected512.toSlice()))
    Swag.require(Crypto.constantTimeEqual(sha384DigestBytes(Hash.Sha384.compute(bytes[3 to])), expected384.toSlice()))
    Swag.require(Crypto.constantTimeEqual(sha512DigestBytes(sha512BlockByBlock(bytes)), expected512.toSlice()))

    // A buffered prefix leaves the paired blocks unaligned and an odd last block.
    var split: Hash.Sha512
    split.update(bytes[until 5])
    split.update(bytes[5 until 5 + 7 * Hash.Sha512BlockSize])
    split.update(bytes[5 + 7 * Hash.Sha512BlockSize to])
    Swag.require(Crypto.constantTimeEqual(sha512DigestBytes(split.finalize()), expected512.toSlice()))

    let expectedHmac512 = sha512HexBytes("88363c218193dce467f8cac1ecbe12d61165b1911b5d455c75a1a40ccec7c3f402ca12ca16a44daed5315a5ec46561f9af7072ce93912efdb248d2802d991f87")
    let expectedHmac384 = sha512HexBytes("554a1cff694e00331cb142b6f4e3791dd8f1b246397d4419d35cce7413ffff4d20135fa5231cc4f236977844de0e1b48")
    Swag.require(Crypto.constantTimeEqual(Crypto.HmacSha512.compute(bytes[until 131], bytes[131 to]), expectedHmac512.toSlice()))
    Swag.require(Crypto.constantTimeEqual(Crypto.HmacSha384.compute(bytes[until 20], bytes[20 until 4116]), expectedHmac384.toSlice()))

    var hmac = Crypto.HmacSha512.create(bytes[until 131])
    hmac.update(bytes[131 until 200])
    hmac.update(bytes[200 to])
    Swag.require(Crypto.constantTimeEqual(hmac.finalize(), expectedHmac512.toSlice()))

    // Every length around the block boundaries, aligned and not, against the single-block path.
    for offset in [0_u64, 3]
    {
        for length in 0_u64 to 300
        {
            let message = bytes[offset until offset + length]
            Swag.require(Crypto.constantTimeEqual(sha512DigestBytes(Hash.Sha512.compute(message)), sha512DigestBytes(sha512BlockByBlock(message))))
            Swag.require(Crypto.constantTimeEqual(sha384DigestBytes(Hash.Sha384.compute(message)), sha384DigestBytes(sha384BlockByBlock(message))))
        }
    }

    for length in [383_u64, 384, 385, 511, 512, 640, 1000, 4096, 4097, 65664]
    {
        let message = bytes[1 until 1 + length]
        Swag.require(Crypto.constantTimeEqual(sha512DigestBytes(Hash.Sha512.compute(message)), sha512DigestBytes(sha512BlockByBlock(message))))
        Swag.require(Crypto.constantTimeEqual(sha384DigestBytes(Hash.Sha384.compute(message)), sha384DigestBytes(sha384BlockByBlock(message))))
    }
}
