#global #[Swag.StrictSafety]
#global private

using Swag

#test
{
    let expected = hexBytes("77d6576238657b203b19ca42c18a0497f16b4844e3074ae8dfdffa3fede21442fcd0069ded0948f8326a753a0fc81f17e8d3e0fb2e0d3628cf35e20c38d18906")
    var output: [64] u8
    expect Crypto.scrypt("", "", 16, 1, 1, 8192, output)
    Swag.require(Crypto.constantTimeEqual(output, expected.toSlice()))
}

#test
{
    let password = cast([..] const u8, "password")
    let salt     = cast([..] const u8, "NaCl")
    let expected = hexBytes("c247eabb7c5d3894e045edf2a4e992737d953a3b181f2e482c2b7c3a7060a11ca0d5e45a98745bfba7fa549c0db559591b81747c9b37e842ebac53ebdcfdee6d")
    Swag.setWorkerCount(4)
    var output: [64] u8
    expect Crypto.scrypt(password, salt, 16, 1, 2, 8192, output)
    Swag.require(Crypto.constantTimeEqual(output, expected.toSlice()))

    var overlapping: [64] u8
    Slice.copy(overlapping[until password.count], password)
    expect Crypto.scrypt(cast([..] const u8, overlapping[until 8]), salt, 16, 1, 2, 8192, overlapping)
    Swag.require(Crypto.constantTimeEqual(overlapping, expected.toSlice()))
}

#test
{
    var output: [32] u8
    requireError(try Crypto.scrypt("password", "salt", 3, 1, 1, 8192, output), Errors.BadParameterError)
    requireError(try Crypto.scrypt("password", "salt", 16, 1, 1, 1024, output), Errors.BadParameterError)
}

// RFC 7914 asks for a cost below 2^(16 * r): one chunk of Integerify has to name every block.
#test
{
    var output: [32] u8
    requireError(try Crypto.scrypt("password", "salt", 65_536, 1, 1, 16_777_216, output), Errors.BadParameterError)
    expect Crypto.scrypt("password", "salt", 32_768, 1, 1, 16_777_216, output)
}
