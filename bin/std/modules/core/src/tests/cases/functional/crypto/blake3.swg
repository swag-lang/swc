#global if #command == Swag.CompilerCommand.Test
#global private

func blake3HexDigit(value: u8)->u8
{
    if value >= '0' and value <= '9'
    {
        return value - '0'
    }

    return (value - 'a') + 10
}

func blake3HexBytes(text: string)->Array!{u8}
{
    var result: #returntype
    result.reserve(text.count / 2)
    var index = 0_u64
    while index + 1 < text.count
    {
        result.add(cast(u8, (blake3HexDigit(text[index]) << 4) | blake3HexDigit(text[index + 1])))
        index += 2
    }

    return result
}

func blake3Pattern(length: u64)->Array!{u8}
{
    var result: #returntype
    result.resize(length)
    for index in length
    {
        result[index] = cast(u8, index % 251)
    }

    return result
}

func assertBlake3(input: const [..] u8, expected: string)
{
    let reference = blake3HexBytes(expected)
    var actual: [32] u8
    expect Hash.Blake3.compute(input, actual)
    Swag.require(Crypto.constantTimeEqual(actual, reference.toSlice()))
}

func assertBlake3Output(output: const [..] u8, expected: const [..] string)
{
    var offset = 0_u64
    for hex in expected
    {
        let block = blake3HexBytes(hex)
        let end   = offset + block.count
        Swag.require(Crypto.constantTimeEqual(output[offset until end], block.toSlice()))
        offset = end
    }

    Swag.require(offset == output.count)
}

#test
{
    // Official BLAKE3 vectors cover empty input and the 64-byte block boundary.
    assertBlake3("", "af1349b9f5f9a1a6a0404dea36dcc9499bcb25c9adc112b7cc9a93cae41f3262")
    assertBlake3("abc", "6437b3ac38465133ffb63b75273a8db548c558465d79db03fd359c6cd5bd9d85")
    let input63 = blake3Pattern(63)
    assertBlake3(input63.toSlice(), "e9bc37a594daad83be9470df7f7b3798297c3d834ce80ba85d6e207627b7db7b")
    let input64 = blake3Pattern(64)
    assertBlake3(input64.toSlice(), "4eed7141ea4a5cd4b788606bd23f46e212af9cacebacdc7d1f4c6dc7f2511b98")
    let input65 = blake3Pattern(65)
    assertBlake3(input65.toSlice(), "de1e5fa0be70df6d2be8fffd0e99ceaa8eb6e8c93a63f2d8d1c30ecb6b263dee")
}

#test
{
    // Official vectors exercise a full chunk, a partial following chunk, and tree reduction.
    let input1023 = blake3Pattern(1023)
    assertBlake3(input1023.toSlice(), "10108970eeda3eb932baac1428c7a2163b0e924c9a9e25b35bba72b28f70bd11")
    let input1024 = blake3Pattern(1024)
    assertBlake3(input1024.toSlice(), "42214739f095a406f3fc83deb889744ac00df831c10daa55189b5d121c855af7")
    let input1025 = blake3Pattern(1025)
    assertBlake3(input1025.toSlice(), "d00278ae47eb27b34faecf67b4fe263f82d5412916c1ffd97c8cb7fb814b8444")
    let input2048 = blake3Pattern(2048)
    assertBlake3(input2048.toSlice(), "e776b6028c7cd22a4d0ba182a8bf62205d2ef576467e838ed6f2529b85fba24a")
    let input2049 = blake3Pattern(2049)
    assertBlake3(input2049.toSlice(), "5f4d72f40d7a5f82b15ca2b2e44b1de3c2ef86c426c95c1af0b6879522563030")
    let input4096 = blake3Pattern(4096)
    assertBlake3(input4096.toSlice(), "015094013f57a5277b59d8475c0501042c0b642e531b0a1c8f58d2163229e969")
    let input8192 = blake3Pattern(8192)
    assertBlake3(input8192.toSlice(), "aae792484c8efe4f19e2ca7d371d8c467ffb10748d8a5a1ae579948f718a2a63")
}

#test
{
    // Official keyed and context-derivation vectors use the published 32-byte key and context.
    let key = "whats the Elvish word for friend"
    var emptyDigest: [32] u8
    expect Hash.Blake3.computeKeyed(key, "", emptyDigest)
    let keyed = blake3HexBytes("92b2b75604ed3c761f9d6f62392c8a9227ad0ea3f09573e783f1498a4ed60d26")
    Swag.require(Crypto.constantTimeEqual(emptyDigest, keyed.toSlice()))

    let context = "BLAKE3 2019-12-27 16:29:52 test vectors context"
    var derived: [32] u8
    expect Hash.Blake3.deriveKey(context, "", derived)
    let deriveExpected = blake3HexBytes("2cc39783c223154fea8dfb7c1b1660f2ac2dcbd1c1de8277b0b0dd39b7e50d7d")
    Swag.require(Crypto.constantTimeEqual(derived, deriveExpected.toSlice()))

    let input = blake3Pattern(1025)
    var keyedInput: [32] u8
    expect Hash.Blake3.computeKeyed(key, input.toSlice(), keyedInput)
    let keyedExpected = blake3HexBytes("357dc55de0c7e382c900fd6e320acc04146be01db6a8ce7210b7189bd664ea69")
    Swag.require(Crypto.constantTimeEqual(keyedInput, keyedExpected.toSlice()))
}

#test
{
    // Streaming boundaries preserve the same tree and root output as the one-shot API.
    let input = blake3Pattern(4097)
    var expected: [32] u8
    expect Hash.Blake3.compute(input.toSlice(), expected)
    for split in [1_u64, 63, 64, 65, 1023, 1024, 1025, 2048, 4096]
    {
        var hash   = Hash.Blake3.create()
        var offset = 0_u64
        while offset < input.count
        {
            let count = Math.min(split, input.count - offset)
            hash.update(input[offset until offset + count])
            offset += count
        }

        var streamed: [32] u8
        expect hash.finalize(streamed)
        Swag.require(Crypto.constantTimeEqual(streamed, expected))
    }

    // This published vector crosses the parallel threshold and checks multi-level tree merging.
    const LargeDigest = "bc3e3d41a1146b069abffad3c0d44860cf664390afce4d9661f7902e7943e085"
    let large = blake3Pattern(102400)
    assertBlake3(large.toSlice(), LargeDigest)

    // Resume inside a chunk before feeding enough data for a worker range.
    var hash = Hash.Blake3.create()
    hash.update(large.toSlice()[until 1025])
    hash.update(large.toSlice()[1025 to])
    var streamed: [32] u8
    expect hash.finalize(streamed)
    let reference = blake3HexBytes(LargeDigest)
    Swag.require(Crypto.constantTimeEqual(streamed, reference.toSlice()))
}

#test
{
    // Official 131-byte vectors cross two root-output block boundaries.
    let input   = blake3Pattern(8193)
    let key     = "whats the Elvish word for friend"
    let context = "BLAKE3 2019-12-27 16:29:52 test vectors context"
    var digest: [131] u8

    expect Hash.Blake3.compute(input.toSlice(), digest)
    assertBlake3Output(digest, [
        "bab6c09cb8ce8cf459261398d2e7aef35700bf488116ceb94a36d0f5f1b7bc3bb2282aa69be089359ea1154b",
        "9a9286c4a56af4de975a9aa4a5c497654914d279bea60bb6d2cf7225a2fa0ff5ef56bbe4b149f3ed15860f78",
        "b4e2ad04e158e375c1e0c0b551cd7dfc82f1b155c11b6b3ed51ec9edb30d133653bb5709d1dbd55f4e1ff6"])

    let keyed = [
        "954a2a75420c8d6547e3ba5b98d963e6fa6491addc8c023189cc519821b4a1f5f03228648fd983aef045c2fa",
        "8290934b0866b615f585149587dda2299039965328835a2b18f1d63b7e300fc76ff260b571839fe44876a4ea",
        "e66cbac8c67694411ed7e09df51068a22c6e67d6d3dd2cca8ff12e3275384006c80f4db68023f24eebba57"]
    expect Hash.Blake3.computeKeyed(key, input.toSlice(), digest)
    assertBlake3Output(digest, keyed)

    for split in [1025_u64, 4096, 4097, 8193]
    {
        var hash = expect Hash.Blake3.createKeyed(key)
        hash.update(input.toSlice()[until split])
        hash.update(input.toSlice()[split to])
        expect hash.finalize(digest)
        assertBlake3Output(digest, keyed)
    }

    expect Hash.Blake3.deriveKey(context, input.toSlice(), digest)
    assertBlake3Output(digest, [
        "af1e0346e389b17c23200270a64aa4e1ead98c61695d917de7d5b00491c9b0f12f20a01d6d622edf3de026a4",
        "db4e4526225debb93c1237934d71c7340bb5916158cbdafe9ac3225476b6ab57a12357db3abbad7a26c6e662",
        "90e44034fb08a20a8d0ec264f309994d2810c49cfba6989d7abb095897459f5425adb48aba07c5fb3c83c0"])
}

#test
{
    var badKey:   [31] u8
    var digest:   [32] u8
    var keyError: Swag.Error
    discard catch Hash.Blake3.computeKeyed(badKey, "", digest) as keyError
    Swag.require(keyError.value() is Errors.BadParameterError)

    var hash = Hash.Blake3.create()
    hash.clear()
    var finalizeError: Swag.Error
    discard catch hash.finalize(digest) as finalizeError
    Swag.require(finalizeError.value() is Errors.BadParameterError)
}

#test
{
    // Check the retained final block of partial SIMD batches before and after an update.
    let input = blake3Pattern(7169)
    let data  = input.toSlice()
    assertBlake3(data[until 2048], "e776b6028c7cd22a4d0ba182a8bf62205d2ef576467e838ed6f2529b85fba24a")
    assertBlake3(data[until 2049], "5f4d72f40d7a5f82b15ca2b2e44b1de3c2ef86c426c95c1af0b6879522563030")
    assertBlake3(data[until 3072], "b98cb0ff3623be03326b373de6b9095218513e64f1ee2edd2525c7ad1e5cffd2")
    assertBlake3(data[until 3073], "7124b49501012f81cc7f11ca069ec9226cecb8a2c850cfe644e327d22d3e1cd3")
    assertBlake3(data[until 7168], "61da957ec2499a95d6b8023e2b0e604ec7f6b50e80a9678b89d2628e99ada77a")
    assertBlake3(data[until 7169], "a003fc7a51754a9b3c7fae0367ab3d782dccf28855a03d435f8cfe74605e7817")

    for fixture in [
        {split: 2048_u64, expected: "5f4d72f40d7a5f82b15ca2b2e44b1de3c2ef86c426c95c1af0b6879522563030"},
        {split: 3072_u64, expected: "7124b49501012f81cc7f11ca069ec9226cecb8a2c850cfe644e327d22d3e1cd3"},
        {split: 7168_u64, expected: "a003fc7a51754a9b3c7fae0367ab3d782dccf28855a03d435f8cfe74605e7817"}]
    {
        let split = fixture.split
        var hash  = Hash.Blake3.create()
        hash.update(data[until split])
        hash.update(data[split until split + 1])
        var actual: [32] u8
        expect hash.finalize(actual)
        let reference = blake3HexBytes(fixture.expected)
        Swag.require(Crypto.constantTimeEqual(actual, reference.toSlice()))
    }
}

#test
{
    // BLAKE3 C 1.8.7 extends the 8193-byte official input vector to an eight-block batch, a four-block batch, and a tail.
    let input = blake3Pattern(8193)
    var digest: [769] u8
    expect Hash.Blake3.compute(input.toSlice(), digest)
    assertBlake3Output(digest, [
        "bab6c09cb8ce8cf459261398d2e7aef35700bf488116ceb94a36d0f5f1b7bc3bb2282aa69be089359ea1154b9a9286c4a56af4de975a9aa4a5c497654914d279",
        "bea60bb6d2cf7225a2fa0ff5ef56bbe4b149f3ed15860f78b4e2ad04e158e375c1e0c0b551cd7dfc82f1b155c11b6b3ed51ec9edb30d133653bb5709d1dbd55f",
        "4e1ff62805a1cafd5baeeafdb94d20c8d2c1eaa943acad3fcb9db9ac24d32b3bc8af17b8b04536d59f6c06cc3c62bdf2021f2b24a98174f02052f74e183801f3",
        "5c3fc1df9696298c96e08349d59382014da1a7f0b6c7448e8e4b136ce5ec6fd16f1dcb844fd63cc2656b1ebdce0aa3ff435b7b3eb3abf89aace0a201385a8c36",
        "37eda7bc25034cc19dd621569d883c4d64673ad75638b32271e839065425e02d707c3124b599396d6081ebae3d103d368404c169e8191c9bafba834864afe94f",
        "9bfe4da395c3173b2a3f48fc9706dbaf9f478d8b2cecce4c3236c6e396a6835d9c12cb199d9316e4881e2a1e1bc8b0bc188996ba8fcf91350e3b81f602e9538a",
        "17689f1960420774a040a03f8cead51e9eb3f06915234c20eef02f6965bc31ef207b0aa6816b273afffa8c4594a0adc78c93336d78d90e73df372487ec0681ef",
        "ade0827736d71772386337da3f0e814b397c38ea7d624f628f4f1915396f2d8a62a9870b0eccccfd2aa8dbfc9f7dfef164c572cecefb5150f7a845ea4eb244a2",
        "9e17a8308710f344ac95d683ebf371298eac26a08b80b4711792eb1b6d8512f30f5774ae08cdb3dd98d1b4ebc251bb82201a5212ed3fa8c25cc4f644c49ccd57",
        "697b1f57de72cdfae41df9e49360d5f1dc7b7d1a6680ebc8d1eb4489cba9877d671ff4fe780f4027bb303c58f210b60edf2837ddf728b94f877e2ec5808319b6",
        "d70b1567f3acd30e312210218cfebd7f878adb101b3d6657f7d6df6c7e3a3e36bb8cd4c2719c9cf9ffd0cca5094dce77f73408c9b4845eeffefed1fedbf375b6",
        "c98c5db4636e79d3b41b429193264930ff5b6fe0e290bb1c3c139c723e3a85bc8bd77f2798fd4d226e91512c9f735f822f5bfd1d971b75ab1c864f0b42e8d5b3",
        "2a"])

    var storage: [771] u8
    for length in [255_u64, 256, 257, 511, 512, 513, 767, 768, 769]
    {
        storage[0] = 0xA5
        storage[length + 1] = 0x5A
        let output = storage[1 until length + 1]
        expect Hash.Blake3.compute(input.toSlice(), output)
        Swag.require(Crypto.constantTimeEqual(output, digest[until length]))
        Swag.require(storage[0] == 0xA5 and storage[length + 1] == 0x5A)
    }
}
