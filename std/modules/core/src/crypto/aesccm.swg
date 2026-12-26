#global public
#global namespace Crypto
#global #[Swag.Safety(.Overflow, false)]
#global #[Swag.StrictSafety]

using Math.Simd

// AES-CCM authentication tag size in bytes for supported even tag lengths.
public const AesCcmTagMinSize = 4

// Maximum AES-CCM authentication tag size in bytes.
public const AesCcmTagMaxSize = 16

private const AesCcmParallelThreshold = 64 * 1024

private func aesCcmValidTagSize(size: u64)->bool
{
    return size >= AesCcmTagMinSize and size <= AesCcmTagMaxSize and size % 2 == 0
}

private func aesCcmMacBlock(aes: *Aes, state: *[AesBlockSize] u8, block: *[AesBlockSize] u8) fail
{
    if aes.usesHardwareRounds()
    {
        let next = aes.encryptBlockHardware(Slice.loadAt!{U8x16}(deref state) ^ Slice.loadAt!{U8x16}(deref block))
        Slice.storeAt(deref state, 0, next)
        return
    }

    for index in AesBlockSize
    {
        (deref block)[index] ^= (deref state)[index]
    }

    try aes.encryptBlock(deref block, deref state)
}

private func aesCcmMacAppend(aes: *Aes, state: *[AesBlockSize] u8, block: *[AesBlockSize] u8, position: *u64, data: [..] const u8) fail
{
    var offset = 0_u64
    while offset < data.count
    {
        let count = Math.min(AesBlockSize - deref position, data.count - offset)
        Slice.copy((deref block)[deref position until deref position + count], data[offset until offset + count])
        deref position += count
        offset         += count
        if deref position == AesBlockSize
        {
            try aesCcmMacBlock(aes, state, block)
            Slice.clear(deref block)
            deref position = 0
        }
    }
}

private func aesCcmWriteAdLength(length: u64, header: *[10] u8)->u64
{
    if length < 0xFF00
    {
        Math.writeBigEndian!{u16}(deref header, 0, cast(u16, length))
        return 2
    }

    if length <= Swag.U32.Max
    {
        Math.writeBigEndian!{u16}(deref header, 0, 0xFFFE)
        Math.writeBigEndian!{u32}(deref header, 2, cast(u32, length))
        return 6
    }

    Math.writeBigEndian!{u16}(deref header, 0, 0xFFFF)
    Math.writeBigEndian!{u64}(deref header, 2, length)
    return 10
}

private func aesCcmMacAssociatedData(aes: *Aes, state: *[AesBlockSize] u8, associatedData: [..] const u8) fail
{
    var block: [AesBlockSize] u8
    if associatedData.count <= AesBlockSize - 2
    {
        // The two-byte length, data and padding form one authentication block.
        block[1] = cast(u8, associatedData.count)
        Slice.copy(block[2 until 2 + associatedData.count], associatedData)
        defer Crypto.secureClear(block)
        try aesCcmMacBlock(aes, state, ref block)
        return
    }

    var position     = 0_u64
    var header: [10] u8
    let headerLength = aesCcmWriteAdLength(associatedData.count, ref header)

    #static if not #safety(Swag.SafetyWhat.ValueBorrow)
    {
        if associatedData.count >= 64 and aes.usesHardwareRounds()
        {
            // The encoded length occupies part of the first block. The following bytes are contiguous.
            let first = AesBlockSize - headerLength
            Slice.copy(block[until headerLength], header[until headerLength])
            Slice.copy(block[headerLength until], associatedData[until first])
            try aesCcmMacBlock(aes, state, ref block)
            Crypto.secureClear(block)
            Crypto.secureClear(header)
            aesCcmMacDataHardware(aes, state, associatedData[first until])
            return
        }
    }

    try aesCcmMacAppend(aes, state, ref block, ref position, header[until headerLength])
    try aesCcmMacAppend(aes, state, ref block, ref position, associatedData)
    if position
    {
        try aesCcmMacBlock(aes, state, ref block)
        Crypto.secureClear(block)
    }

    Crypto.secureClear(header)
}

private func aesCcmMacDataHardware(aes: *Aes, state: *[AesBlockSize] u8, data: [..] const u8)
{
    let fullBlockBytes = data.count & ~15_u64
    let tailBytes      = data.count - fullBlockBytes

    // Keep the existing memory-backed path with borrow instrumentation.
    #static if #safety(Swag.SafetyWhat.ValueBorrow)
    {
        var chained: [1] U8x16 = [Slice.loadAt!{U8x16}(deref state)]
        for block in fullBlockBytes / AesBlockSize
        {
            chained[0] = aes.encryptBlockHardware(chained[0] ^ Slice.loadAt!{U8x16}(data, block * AesBlockSize))
        }

        if tailBytes
        {
            var tail: [AesBlockSize] u8
            Slice.copy(tail[until tailBytes], data[fullBlockBytes until])
            chained[0] = aes.encryptBlockHardware(chained[0] ^ Slice.loadAt!{U8x16}(tail))
            Crypto.secureClear(tail)
        }

        Slice.storeAt(deref state, 0, chained[0])
        Crypto.secureClear(chained)
    }
    else
    {
        if fullBlockBytes
        {
            aes.encryptCbcMacBlocksHardware(state, data[until fullBlockBytes])
        }

        if tailBytes
        {
            var tail: [AesBlockSize] u8
            Slice.copy(tail[until tailBytes], data[fullBlockBytes until])
            aes.encryptCbcMacBlocksHardware(state, tail)
            Crypto.secureClear(tail)
        }
    }
}

// Packs exactly twelve nonce bytes and a validated three-byte CCM length field.
#[Swag.NoInline]
private func aesCcmPackNonce12(nonce: [..] const u8, flags: u8, lengthWord: u64, result: *[AesBlockSize] u8)
{
    let first  = Math.readLittleEndian!{u64}(nonce, 0)
    let second = cast(u64, Math.readLittleEndian!{u32}(nonce, 8))
    let low    = (first << 8) | cast(u64, flags)
    let high   = (first >> 56) | (second << 8) | lengthWord
    Slice.storeAt(deref result, 0, cast #bit (U8x16, interleaveLow(splat(low), splat(high))))
}

private func aesCcmInitialCounter(nonce: [..] const u8)->[AesBlockSize] u8
{
    var result: #returntype
    if nonce.count == 12 and not BIG_ENDIAN
    {
        aesCcmPackNonce12(nonce, 2, 0, ref result)
        return result
    }

    result[0] = cast(u8, 14 - nonce.count)
    Slice.copy(result[1 until 1 + nonce.count], nonce)
    return result
}

private func aesCcmStartMac(aes: *Aes, nonce, associatedData: [..] const u8, plaintextSize, tagSize: u64, state: *[AesBlockSize] u8) fail
{
    let lengthBytes = 15 - nonce.count
    var block: [AesBlockSize] u8
    let flags       = cast(u8, (cast(u64, associatedData.count != 0) << 6) | (((tagSize - 2) / 2) << 3) | (lengthBytes - 1))
    if nonce.count == 12 and not BIG_ENDIAN
    {
        aesCcmPackNonce12(nonce, flags, Swag.byteSwap(plaintextSize), ref block)
    }
    else
    {
        block[0] = flags
        Slice.copy(block[1 until 1 + nonce.count], nonce)
        for index in lengthBytes
        {
            block[15 - index] = cast(u8, (plaintextSize >> cast(u32, index * 8)) & 0xFF)
        }
    }

    defer Crypto.secureClear(block)
    try aesCcmMacBlock(aes, state, ref block)
    if associatedData.count
    {
        try aesCcmMacAssociatedData(aes, state, associatedData)
    }
}

#[Swag.NoInline]
private func aesCcmFinishTagHardware(aes: *Aes, counter, state: *const ([AesBlockSize] u8), result: *[AesBlockSize] u8)
{
    Slice.storeAt(deref result, 0, Slice.loadAt!{U8x16}(deref state) ^ aes.encryptBlockHardware(Slice.loadAt!{U8x16}(deref counter)))
}

private func aesCcmFinishTag(aes: *Aes, counter, state: *const ([AesBlockSize] u8), tagSize: u64)->[AesBlockSize] u8 fail
{
    #static if not #safety(Swag.SafetyWhat.ValueBorrow) and
               not #safety(Swag.SafetyWhat.BoundCheck) and
               not #safety(Swag.SafetyWhat.Null)
    {
        if tagSize == AesBlockSize and aes.usesHardwareRounds()
        {
            var tag: #returntype
            aesCcmFinishTagHardware(aes, counter, state, ref tag)
            return tag
        }
    }

    var result = deref state
    var encryptedCounter: [AesBlockSize] u8
    try aes.encryptBlock(deref counter, encryptedCounter)
    for index in tagSize
    {
        result[index] ^= encryptedCounter[index]
    }

    Crypto.secureClear(encryptedCounter)
    return result
}

private func aesCcmComputeTag(aes: *Aes, nonce: [..] const u8, associatedData, plaintext: [..] const u8, tagSize: u64)->[AesBlockSize] u8 fail
{
    var state: [AesBlockSize] u8
    defer Crypto.secureClear(state)
    try aesCcmStartMac(aes, nonce, associatedData, plaintext.count, tagSize, ref state)
    if aes.usesHardwareRounds()
    {
        aesCcmMacDataHardware(aes, ref state, plaintext)
    }
    else
    {
        var offset = 0_u64
        while offset < plaintext.count
        {
            var messageBlock: [AesBlockSize] u8
            let count = Math.min(plaintext.count - offset, AesBlockSize)
            Slice.copy(messageBlock[until count], plaintext[offset until offset + count])
            try aesCcmMacBlock(aes, ref state, ref messageBlock)
            Crypto.secureClear(messageBlock)
            offset += count
        }
    }

    var counter = aesCcmInitialCounter(nonce)
    defer Crypto.secureClear(counter)
    return try aesCcmFinishTag(aes, ref counter, ref state, tagSize)
}

#[Swag.NoInline]
private func aesCcmEncryptMacFullBlocksHardware(aes: *Aes, prefix: U64x2, source: [..] const u8, destination: [..] u8, state: *[AesBlockSize] u8, blocks: u64)
{
    let low        = Swag.byteSwap(prefix[1])
    let rounds     = aes.hardwareRoundCount()
    let initialKey = aes.roundKey(0)
    let finalKey   = aes.roundKey(rounds)
    var chained    = Slice.loadAt!{U8x16}(deref state)
    for block in blocks
    {
        let offset    = block * AesBlockSize
        let plaintext = Slice.loadAt!{U8x16}(source, offset)
        var counter   = prefix
        counter[1] = Swag.byteSwap(low + block)
        var auth   = chained ^ plaintext ^ initialKey
        var stream = cast #bit (U8x16, counter) ^ initialKey

        // Both operations use the same schedule and their round pipelines are independent.
        for round in 1 until rounds
        {
            let key = aes.roundKey(round)
            auth   = Swag.vecAesEncryptRound(auth, key)
            stream = Swag.vecAesEncryptRound(stream, key)
        }

        chained = Swag.vecAesEncryptLastRound(auth, finalKey)
        Slice.storeAt(destination, offset, plaintext ^ Swag.vecAesEncryptLastRound(stream, finalKey))
    }

    Slice.storeAt(deref state, 0, chained)
}

private func aesCcmEncryptMacTailHardware(aes: *Aes, prefix: U64x2, source: [..] const u8, destination: [..] u8, state: *[AesBlockSize] u8, block: u64)
{
    var plaintext: [AesBlockSize] u8
    Slice.clear(plaintext)
    Slice.copy(plaintext[until source.count], source)
    defer Crypto.secureClear(plaintext)

    let low        = Swag.byteSwap(prefix[1])
    let rounds     = aes.hardwareRoundCount()
    let initialKey = aes.roundKey(0)
    let finalKey   = aes.roundKey(rounds)
    var counter    = prefix
    counter[1] = Swag.byteSwap(low + block)

    var auth   = Slice.loadAt!{U8x16}(deref state) ^ Slice.loadAt!{U8x16}(plaintext) ^ initialKey
    var stream = cast #bit (U8x16, counter) ^ initialKey
    for round in 1 until rounds
    {
        let key = aes.roundKey(round)
        auth   = Swag.vecAesEncryptRound(auth, key)
        stream = Swag.vecAesEncryptRound(stream, key)
    }

    Slice.storeAt(deref state, 0, Swag.vecAesEncryptLastRound(auth, finalKey))
    let encryptedCounter = Swag.vecAesEncryptLastRound(stream, finalKey)
    for index in source.count
    {
        destination[index] = plaintext[index] ^ cast #bit ([AesBlockSize] u8, encryptedCounter)[index]
    }
}

private func aesCcmEncryptMacHardware(aes: *Aes, counterZero: [AesBlockSize] u8, source: [..] const u8, destination: [..] u8, state: *[AesBlockSize] u8)
{
    var initialCounter = counterZero
    initialCounter[15] = 1
    let prefix = cast #bit (U64x2, Slice.loadAt!{U8x16}(initialCounter))
    let blocks = source.count / AesBlockSize
    #static if #safety(Swag.SafetyWhat.ValueBorrow)
    {
        let low                = Swag.byteSwap(prefix[1])
        let rounds             = aes.hardwareRoundCount()
        let initialKey         = aes.roundKey(0)
        let finalKey           = aes.roundKey(rounds)
        var chained: [1] U8x16 = [Slice.loadAt!{U8x16}(deref state)]
        for block in blocks
        {
            let offset    = block * AesBlockSize
            let plaintext = Slice.loadAt!{U8x16}(source, offset)
            var counter   = prefix
            counter[1] = Swag.byteSwap(low + block)
            var auth   = chained[0] ^ plaintext ^ initialKey
            var stream = cast #bit (U8x16, counter) ^ initialKey

            // Both operations use the same schedule and their round pipelines are independent.
            for round in 1 until rounds
            {
                let key = aes.roundKey(round)
                auth   = Swag.vecAesEncryptRound(auth, key)
                stream = Swag.vecAesEncryptRound(stream, key)
            }

            chained[0] = Swag.vecAesEncryptLastRound(auth, finalKey)
            Slice.storeAt(destination, offset, plaintext ^ Swag.vecAesEncryptLastRound(stream, finalKey))
        }

        Slice.storeAt(deref state, 0, chained[0])
        Crypto.secureClear(chained)
    }
    else
    {
        aesCcmEncryptMacFullBlocksHardware(aes, prefix, source, destination, state, blocks)
    }

    let fullBlockBytes = blocks * AesBlockSize
    if fullBlockBytes != source.count
    {
        // Copy the partial plaintext before writing so exact in-place encryption stays safe.
        aesCcmEncryptMacTailHardware(aes, prefix, source[fullBlockBytes until], destination[fullBlockBytes until], state, blocks)
    }
}

// Processes the `blockCount` blocks of `source`, a part of a message whose first block has the index `firstBlock`.
private func aesCcmCryptBlocks(aes: *const Aes, nonce: [..] const u8, source: [..] const u8, destination: [..] u8, firstBlock, blockCount: u64) fail
{
    let lengthBytes = 15 - nonce.count
    var initial     = aesCcmInitialCounter(nonce)
    initial[15] = 1

    // The mode has already checked the payload length against the nonce-selected counter width.
    let prefix = cast #bit (U64x2, Slice.loadAt!{U8x16}(initial))
    if aes.usesHardwareRounds()
    {
        aesXorCounterBlocksHardware!{64}(aes, prefix, source, destination, 0, blockCount, base: firstBlock)
        return
    }

    var block = aesXorCounterPairsSoftware!{64}(aes, prefix, source, destination, 0, blockCount, base: firstBlock)
    while block < blockCount
    {
        var counter: [AesBlockSize] u8
        counter[0] = cast(u8, lengthBytes - 1)
        Slice.copy(counter[1 until 1 + nonce.count], nonce)
        let counterValue = firstBlock + block + 1
        for index in lengthBytes
        {
            counter[15 - index] = cast(u8, (counterValue >> cast(u32, index * 8)) & 0xFF)
        }

        var keyStream: [AesBlockSize] u8
        try aes.encryptBlock(counter, keyStream)
        let offset = block * AesBlockSize
        let count  = Math.min(source.count - offset, AesBlockSize)
        for index in count
        {
            destination[offset + index] = source[offset + index] ^ keyStream[index]
        }

        Crypto.secureClear(counter)
        Crypto.secureClear(keyStream)
        block += 1
    }
}

private func aesCcmCrypt(aes: *const Aes, nonce: [..] const u8, source: [..] const u8, destination: [..] u8) fail
    where lends destination
{
    const BatchBlocks = 1024_u64
    const BatchBytes  = BatchBlocks * AesBlockSize
    let blockCount = source.count / AesBlockSize + cast(u64, (source.count % AesBlockSize) != 0)
    if source.count < AesCcmParallelThreshold or Swag.workerCount() <= 1
    {
        try aesCcmCryptBlocks(aes, nonce, source, destination, 0, blockCount)
        return
    }

    let outputs = Swag.partsOf(destination, BatchBytes)
    catch parallel for |aes, ref nonce, ref source, const outputs, blockCount| batch in outputs.count()
    {
        let firstBlock = batch * BatchBlocks
        let count      = Math.min(blockCount - firstBlock, BatchBlocks)
        let output     = outputs[batch]
        let start      = batch * BatchBytes
        try aesCcmCryptBlocks(aes, nonce, source[start until start + output.count], output, firstBlock, count)
    } as e
    {
        fail e
    }
}

private func aesCcmValidate(nonce, input: [..] const u8, output: [..] u8, tag: [..] const u8) fail
{
    if nonce.count < 7 or
       nonce.count > 13 or
       not aesCcmValidTagSize(tag.count) or
       input.count != output.count
    {
        fail Errors.BadParameterError{"AES-CCM needs a 7-to-13-byte nonce, a 4-to-16-byte even tag, and matching data lengths"}
    }

    let lengthBytes = 15 - nonce.count
    if lengthBytes < 8 and input.count >= (1_u64 << cast(u32, lengthBytes * 8))
    {
        fail Errors.BadParameterError{"AES-CCM payload does not fit the nonce-selected length field"}
    }
}

// Encrypts and authenticates data with AES-CCM.
//
// Supports 16, 24, or 32-byte AES keys, 7-to-13-byte nonces, and even 4-to-16-byte tags.
// Never reuse a nonce with the same key. Ciphertext matches plaintext length; exact in-place
// operation and disjoint input/output are supported. Associated data is authenticated but not
// encrypted, and the tag must be disjoint from ciphertext.
func aesCcmEncrypt(key, nonce, associatedData, plaintext: [..] const u8, ciphertext: [..] u8, tag: [..] u8) fail
    where lends ciphertext
{
    try aesCcmValidate(nonce, plaintext, ciphertext, tag)
    var aes = try Aes.create(key)
    defer aes.clear()
    var computedTag: [AesBlockSize] u8
    defer Crypto.secureClear(computedTag)
    if plaintext.count >= AesBlockSize and
       aes.usesHardwareRounds() and
       (plaintext.count < AesCcmParallelThreshold or Swag.workerCount() <= 1)
    {
        var state: [AesBlockSize] u8
        defer Crypto.secureClear(state)
        var counter = aesCcmInitialCounter(nonce)
        defer Crypto.secureClear(counter)
        try aesCcmStartMac(ref aes, nonce, associatedData, plaintext.count, tag.count, ref state)
        aesCcmEncryptMacHardware(ref aes, counter, plaintext, ciphertext, ref state)
        computedTag = try aesCcmFinishTag(ref aes, ref counter, ref state, tag.count)
    }
    else
    {
        computedTag = try aesCcmComputeTag(ref aes, nonce, associatedData, plaintext, tag.count)
        try aesCcmCrypt(ref aes, nonce, plaintext, ciphertext)
    }

    Slice.copy(tag, computedTag[until tag.count])
}

#[Swag.NoInline]
private func aesCcmDecryptMacFullBlocksHardware(aes: *Aes, prefix: U64x2, source: [..] const u8, scratch: [..] u8, state: *[AesBlockSize] u8, blocks: u64)
{
    let low        = Swag.byteSwap(prefix[1])
    let rounds     = aes.hardwareRoundCount()
    let initialKey = aes.roundKey(0)
    let finalKey   = aes.roundKey(rounds)
    var chained    = Slice.loadAt!{U8x16}(deref state)
    var previous   = Slice.loadAt!{U8x16}(source) ^ aes.encryptBlockHardware(cast #bit (U8x16, prefix))
    Slice.storeAt(scratch, 0, previous)

    for block in 1 until blocks
    {
        let offset  = block * AesBlockSize
        var counter = prefix
        counter[1] = Swag.byteSwap(low + block)
        var auth   = chained ^ previous ^ initialKey
        var stream = cast #bit (U8x16, counter) ^ initialKey

        // Compute the previous plaintext's MAC in parallel with the next counter.
        for round in 1 until rounds
        {
            let key = aes.roundKey(round)
            auth   = Swag.vecAesEncryptRound(auth, key)
            stream = Swag.vecAesEncryptRound(stream, key)
        }

        chained  = Swag.vecAesEncryptLastRound(auth, finalKey)
        previous = Slice.loadAt!{U8x16}(source, offset) ^ Swag.vecAesEncryptLastRound(stream, finalKey)
        Slice.storeAt(scratch, offset, previous)
    }

    Slice.storeAt(deref state, 0, aes.encryptBlockHardware(chained ^ previous))
}

private func aesCcmDecryptMacHardware(aes: *Aes, nonce, associatedData, source: [..] const u8, scratch: [..] u8, tagSize: u64)->[AesBlockSize] u8 fail
{
    var state: [AesBlockSize] u8
    defer Crypto.secureClear(state)
    var counter = aesCcmInitialCounter(nonce)
    defer Crypto.secureClear(counter)
    try aesCcmStartMac(aes, nonce, associatedData, source.count, tagSize, ref state)

    var firstCounter = counter
    firstCounter[15] = 1
    let prefix = cast #bit (U64x2, Slice.loadAt!{U8x16}(firstCounter))
    let blocks = source.count / AesBlockSize
    aesCcmDecryptMacFullBlocksHardware(aes, prefix, source, scratch, ref state, blocks)

    let fullBlockBytes = blocks * AesBlockSize
    if fullBlockBytes != source.count
    {
        aesXorCounterBlocksHardware!{64}(aes, prefix, source, scratch, blocks, 1)
        aesCcmMacDataHardware(aes, ref state, scratch[fullBlockBytes until])
    }

    return try aesCcmFinishTag(aes, ref counter, ref state, tagSize)
}

private func aesCcmDecryptAndComputeTag(aes: *Aes, nonce, associatedData, source: [..] const u8, scratch: [..] u8, tagSize: u64)->[AesBlockSize] u8 fail
    where lends scratch
{
    #static if not #safety(Swag.SafetyWhat.ValueBorrow)
    {
        if source.count >= AesBlockSize and
           aes.usesHardwareRounds() and
           (source.count < AesCcmParallelThreshold or Swag.workerCount() <= 1)
        {
            return try aesCcmDecryptMacHardware(aes, nonce, associatedData, source, scratch, tagSize)
        }
    }

    try aesCcmCrypt(aes, nonce, source, scratch)
    return try aesCcmComputeTag(aes, nonce, associatedData, scratch, tagSize)
}

// Authenticates and decrypts AES-CCM ciphertext, leaving output unchanged on tag failure.
//
// `key`, `nonce`, `associatedData`, and `tag` must match encryption. Plaintext output length must
// equal ciphertext length; exact in-place operation and disjoint slices are supported.
func aesCcmDecrypt(key, nonce, associatedData, ciphertext, tag: [..] const u8, plaintext: [..] u8) fail
{
    try aesCcmValidate(nonce, ciphertext, plaintext, tag)
    var aes = try Aes.create(key)
    defer aes.clear()
    var small:     [64] u8
    var allocated: Array!{u8}
    var temporary: [..] u8
    if ciphertext.count <= small.count
    {
        temporary = small[until ciphertext.count]
    }
    else
    {
        allocated.resize(ciphertext.count)
        temporary = allocated.toSlice()
    }

    defer Crypto.secureClear(temporary)
    var computedTag = try aesCcmDecryptAndComputeTag(ref aes, nonce, associatedData, ciphertext, temporary, tag.count)
    defer Crypto.secureClear(computedTag)
    if not Crypto.constantTimeEqual(computedTag[until tag.count], tag)
    {
        fail Errors.BadParameterError{"AES-CCM authentication failed"}
    }

    Slice.copy(plaintext, temporary)
}
