#global if #command == Swag.CompilerCommand.Test
#global private

// Parses a lowercase hexadecimal literal into bytes, so the RFC 7693 vectors can
// be written exactly as the specification prints them.
func hexBytes(text: string)->Array!{u8}
{
    var result: #returntype
    result.reserve(text.count / 2)
    var index = 0_u64
    while index + 1 < text.count
    {
        result.add(cast(u8, ((hexDigit(text[index]) << 4) | hexDigit(text[index + 1]))))
        index += 2
    }

    return result
}

func hexDigit(value: u8)->u8
{
    if value >= '0' and value <= '9'
    {
        return value - '0'
    }

    return (value - 'a') + 10
}

func assertBlake2b(data: [..] const u8, expected: string)
{
    let reference = hexBytes(expected)

    var oneShot: Array!{u8}
    oneShot.resize(reference.count)
    expect Hash.Blake2b.compute(data, oneShot.toSlice())
    Swag.require(Crypto.constantTimeEqual(oneShot.toSlice(), reference.toSlice()))

    // The incremental path must agree with the one-shot path, including when the
    // input is split across a block boundary.
    var streamed: Array!{u8}
    streamed.resize(reference.count)
    var hash   = expect Hash.Blake2b.create(reference.count)
    var offset = 0_u64
    while offset < data.count
    {
        let chunk = Math.min(data.count - offset, 7_u64)
        hash.update(data[offset until offset + chunk])
        offset += chunk
    }

    expect hash.finalize(streamed.toSlice())
    Swag.require(Crypto.constantTimeEqual(streamed.toSlice(), reference.toSlice()))
}

#test
{
    // RFC 7693 appendix A, and the reference implementation's empty-input vector.
    assertBlake2b("", "786a02f742015903c6c6fd852552d272912f4740e15847618a86e217f71f5419d25e1031afee585313896444934eb04b903a685b1448b755d56f701afe9be2ce")
    assertBlake2b("abc", "ba80a53f981c4d0d6a2797b69f12f6e94c212f14685ac4b74b12bb6fdbffa2d17d87c5392aab792dc252d5de4533cc9518d38aa8dbf1925ab92386edd4009923")
}

#test
{
    // A digest length is bound into the state, so a shorter digest is not a
    // prefix of a longer one.
    var short: [32] u8
    var long:  [64] u8
    expect Hash.Blake2b.compute("abc", short)
    expect Hash.Blake2b.compute("abc", long)
    Swag.require(not Crypto.constantTimeEqual(short, long[0 until 32]))

    // BLAKE2b-256 of "abc", from the reference implementation.
    let expected = hexBytes("bddd813c634239723171ef3fee98579b94964e3bb1cb3e427262c8c068d52319")
    Swag.require(Crypto.constantTimeEqual(short, expected.toSlice()))
}

#test
{
    // Keyed mode prepends a padded key block, so it never matches the unkeyed
    // digest of the same message.
    let key:     [4] u8 = [1, 2, 3, 4]
    var keyed:   [32] u8
    var unkeyed: [32] u8
    expect Hash.Blake2b.computeKeyed(key, "abc", keyed)
    expect Hash.Blake2b.compute("abc", unkeyed)
    Swag.require(not Crypto.constantTimeEqual(keyed, unkeyed))

    // RFC 7693 appendix E keyed vector: key 00..3f, input 00, 64-byte digest.
    var fullKey: [64] u8
    for i in 64
    {
        fullKey[i] = cast(u8, i)
    }

    let input:  [1] u8 = [0]
    var digest: [64] u8
    expect Hash.Blake2b.computeKeyed(fullKey, input, digest)
    let expected = hexBytes("961f6dd1e4dd30f63901690c512e78e4b45e4742ed197c3c5e45c549fd25f2e4187b0bc9fe30492b16b0d0bc4ef9b0f34c7003fac09a5ef1532e69430234cebd")
    Swag.require(Crypto.constantTimeEqual(digest, expected.toSlice()))
}

#test
{
    // The digest length is validated at both ends of the sequence.
    var uninitialized:        Hash.Blake2b
    var emptyOutput:          Array!{u8}
    var uninitializedOutcome: Swag.Error
    discard catch uninitialized.finalize(emptyOutput.toSlice()) into uninitializedOutcome
    Swag.require(uninitializedOutcome.value() is Errors.BadParameterError)

    var emptyDigestOutcome: Swag.Error
    discard catch Hash.Blake2b.create(0) into emptyDigestOutcome
    let emptyDigest = emptyDigestOutcome.value()
    Swag.require(emptyDigest != null)
    var hugeDigestOutcome: Swag.Error
    discard catch Hash.Blake2b.create(Hash.Blake2bMaxDigestSize + 1) into hugeDigestOutcome
    let hugeDigest = hugeDigestOutcome.value()
    Swag.require(hugeDigest != null)

    var hash = expect Hash.Blake2b.create(32)
    var wrong: [16] u8
    var lengthMismatchOutcome: Swag.Error
    discard catch hash.finalize(wrong) into lengthMismatchOutcome
    let lengthMismatch = lengthMismatchOutcome.value()
    Swag.require(lengthMismatch != null)

    var oversizedKey:   [Hash.Blake2bMaxKeySize + 1] u8
    var digest:         [32] u8
    var hugeKeyOutcome: Swag.Error
    discard catch Hash.Blake2b.computeKeyed(oversizedKey, "abc", digest) into hugeKeyOutcome
    let hugeKey = hugeKeyOutcome.value()
    Swag.require(hugeKey != null)
}

// An input ending exactly on a block boundary leaves the last block buffered and full when the
// sequence is finalized.
#test
{
    var data: [256] u8
    for index in data.count
    {
        data[index] = cast(u8, index)
    }

    assertBlake2b(data[0 until 128], "2319e3789c47e2daa5fe807f61bec2a1a6537fa03f19ff32e87eecbfd64b7e0e8ccff439ac333b040f19b0c4ddd11a61e24ac1fe0f10a039806c5dcc0da3d115")
    assertBlake2b(data[0 until 256], "1ecc896f34d3f9cac484c73f75f6a5fb58ee6784be41b35f46067b9c65c63a6794d3d744112c653f73dd7deb6666204c5a9bfa5b46081fc10fdbe7884fa5cbf8")
    assertBlake2b(data[1 until 130], "86485b4d1f048b2ba9603cc5cdd5b4ae6fe3eae791450c987ec14629163b646151b53e33c659ff7f012f77ea865c5ee7fb04c66aecc95f435f2f7e98031df7ce")
}

// A failed finalize leaves the current sequence intact, and reset can reuse a
// finalized value for either unkeyed or empty-key operation.
#test
{
    var hash = expect Hash.Blake2b.create(32)
    hash.update("discarded prefix")
    expect hash.reset(32)
    hash.update("abc")

    var wrongLength:     [16] u8
    var mismatchOutcome: Swag.Error
    discard catch hash.finalize(wrongLength) into mismatchOutcome
    let mismatch = mismatchOutcome.value()
    Swag.require(mismatch is Errors.BadParameterError)

    var digest: [32] u8
    expect hash.finalize(digest)
    var emptyOutput:      Array!{u8}
    var finalizedOutcome: Swag.Error
    discard catch hash.finalize(emptyOutput.toSlice()) into finalizedOutcome
    Swag.require(finalizedOutcome.value() is Errors.BadParameterError)
    let expected = hexBytes("bddd813c634239723171ef3fee98579b94964e3bb1cb3e427262c8c068d52319")
    Swag.require(Crypto.constantTimeEqual(digest, expected.toSlice()))

    expect hash.resetKeyed("", 32)
    hash.update("abc")
    expect hash.finalize(digest)
    Swag.require(Crypto.constantTimeEqual(digest, expected.toSlice()))
}
