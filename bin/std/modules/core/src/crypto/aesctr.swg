#global public
#global namespace Crypto
#global #[Swag.Safety(.Overflow, false)]

using Math.Simd

// AES-CTR counter block size in bytes.
public const AesCtrCounterSize = 16

#[Swag.Inline]
private func aesCtrNetworkWord(value: u64)->u64
{
    #static if BIG_ENDIAN
    {
        return value
    }
    else
    {
        return Swag.byteSwap(value)
    }
}

private func aesCtrAddCounter(counter: *[AesCtrCounterSize] u8, amount: u64)->bool
{
    var words = cast #bit (U64x2, load(ref (deref counter)[0]))
    let low   = aesCtrNetworkWord(words[1])
    let high  = aesCtrNetworkWord(words[0])
    let next  = low + amount
    let above = high + cast(u64, next < low)
    words[0] = aesCtrNetworkWord(above)
    words[1] = aesCtrNetworkWord(next)
    store(ref (deref counter)[0], cast #bit (U8x16, words))
    return above >= high
}

#[Swag.Inline]
internal func aesGcmCounterBlock(initial: U64x2, index: u64)->U8x16
{
    var words = cast #bit (U32x4, initial)

    // GCM reserves counter one for its tag mask.
    #static if BIG_ENDIAN
    {
        words[3] = cast(u32, index + 2)
    }
    else
    {
        words[3] = Swag.byteSwap(cast(u32, index + 2))
    }

    return cast #bit (U8x16, words)
}

#[Swag.Inline]
private func aesCounterBlock!{CounterBits: u32}(initial: U64x2, low: u64, index: u64)->U8x16
{
    #static if CounterBits == 32
    {
        discard low
        return aesGcmCounterBlock(initial, index)
    }
    else
    {
        let next  = low + index
        var words = initial
        words[1] = aesCtrNetworkWord(next)
        #static if CounterBits == 128
        {
            let high = aesCtrNetworkWord(initial[0])
            words[0] = aesCtrNetworkWord(high + cast(u64, next < low))
        }

        return cast #bit (U8x16, words)
    }
}

private alias AesCtrWords    = #simd [8] u32
private alias AesCtrCounters = #simd [4] u64
private alias AesCtrBytes    = #simd [32] u8

#[Swag.Inline]
private func aesCtrSwapCounterPair(counters: AesCtrCounters)->AesCtrWords
{
    const Reverse: AesCtrBytes = [7, 6, 5, 4, 3, 2, 1, 0, 15, 14, 13, 12, 11, 10, 9, 8,
                                  7, 6, 5, 4, 3, 2, 1, 0, 15, 14, 13, 12, 11, 10, 9, 8]
    return cast #bit (AesCtrWords, Swag.vecPermute(cast #bit (AesCtrBytes, counters), Reverse))
}

#[Swag.NoInline]
private func aesXorCounterPairsHardware(aes: *Aes, prefixFirst, prefixSecond, firstCounter: u64, input: [*] const u8, output: [*] u8, blockCount: u64)
{
    const Two:   AesCtrCounters = [0, 2, 0, 2]
    const Four:  AesCtrCounters = [0, 4, 0, 4]
    const Six:   AesCtrCounters = [0, 6, 0, 6]
    const Eight: AesCtrCounters = [0, 8, 0, 8]
    let schedule    = (deref aes).hardwareRoundKeyWords()
    let rounds      = cast(u32, schedule.count / 4) - 1
    let nonce       = cast #bit (AesCtrWords, cast(AesCtrCounters, [prefixFirst, prefixSecond, prefixFirst, prefixSecond]))
    let initial     = aesRoundKeyPair!{false}(schedule.buffer, 0) ^ nonce
    let final       = aesRoundKeyPair!{true}(schedule.buffer, rounds)
    let source      = cast([*] const AesCtrWords, input)
    let destination = cast([*] AesCtrWords, output)
    var first       = cast(AesCtrCounters, [0_u64, firstCounter, 0_u64, firstCounter + 1])
    var second      = first + Two
    var third       = first + Four
    var fourth      = first + Six
    var pair        = 0_u64
    while pair < blockCount / 2
    {
        var firstState  = aesCtrSwapCounterPair(first) ^ initial
        var secondState = aesCtrSwapCounterPair(second) ^ initial
        var thirdState  = aesCtrSwapCounterPair(third) ^ initial
        var fourthState = aesCtrSwapCounterPair(fourth) ^ initial
        first  += Eight
        second += Eight
        third  += Eight
        fourth += Eight

        for index in 1 until rounds
        {
            let key = aesRoundKeyPair!{false}(schedule.buffer, index)
            firstState  = Swag.vecAesEncryptRound(firstState, key)
            secondState = Swag.vecAesEncryptRound(secondState, key)
            thirdState  = Swag.vecAesEncryptRound(thirdState, key)
            fourthState = Swag.vecAesEncryptRound(fourthState, key)
        }

        destination[pair]     = Swag.vecAesEncryptLastRound(firstState, final) ^ source[pair]
        destination[pair + 1] = Swag.vecAesEncryptLastRound(secondState, final) ^ source[pair + 1]
        destination[pair + 2] = Swag.vecAesEncryptLastRound(thirdState, final) ^ source[pair + 2]
        destination[pair + 3] = Swag.vecAesEncryptLastRound(fourthState, final) ^ source[pair + 3]
        pair += 4
    }
}

// The mode validates its full counter range before selecting the counter width.
internal func aesXorCounterBlocksHardware!{CounterBits: u32}(aes: *Aes, prefix: U64x2, source: [..] const u8, destination: [..] u8, firstBlock, blockCount: u64)
{
    let low              = aesCtrNetworkWord(prefix[1])
    let sourceBytes      = source.buffer
    let destinationBytes = destination.buffer
    let endBlock         = firstBlock + blockCount
    let fullBlockEnd     = Math.min(endBlock, source.count / AesBlockSize)
    var block            = firstBlock
    #static if (CounterBits == 32 or CounterBits == 64) and not #safety(Swag.SafetyWhat.ValueBorrow)
    {
        if block + 32 <= fullBlockEnd and Swag.hasCpuFeature(.WideAes)
        {
            let count        = (fullBlockEnd - block) & ~7_u64
            let offset       = block * AesBlockSize
            let prefixSecond = CounterBits == 32 ? prefix[1] & 0xFFFF_FFFF_u64 : 0_u64
            let firstCounter = CounterBits == 32 ? block + 2 : low + block
            aesXorCounterPairsHardware(aes, prefix[0], prefixSecond, firstCounter, sourceBytes + offset, destinationBytes + offset, count)
            block += count
        }
    }

    #static if CounterBits == 32 or CounterBits == 64
    {
        while block + 8 <= fullBlockEnd
        {
            let offset = block * AesBlockSize
            (deref aes).xorEightCountersHardware(aesCounterBlock!{CounterBits}(prefix, low, block),
                                                 aesCounterBlock!{CounterBits}(prefix, low, block + 1),
                                                 aesCounterBlock!{CounterBits}(prefix, low, block + 2),
                                                 aesCounterBlock!{CounterBits}(prefix, low, block + 3),
                                                 aesCounterBlock!{CounterBits}(prefix, low, block + 4),
                                                 aesCounterBlock!{CounterBits}(prefix, low, block + 5),
                                                 aesCounterBlock!{CounterBits}(prefix, low, block + 6),
                                                 aesCounterBlock!{CounterBits}(prefix, low, block + 7),
                                                 sourceBytes + offset,
                                                 destinationBytes + offset)
            block += 8
        }
    }

    while block + 4 <= fullBlockEnd
    {
        let offset = block * AesBlockSize
        (deref aes).xorFourHardware!{false, false}(aesCounterBlock!{CounterBits}(prefix, low, block),
                                                   aesCounterBlock!{CounterBits}(prefix, low, block + 1),
                                                   aesCounterBlock!{CounterBits}(prefix, low, block + 2),
                                                   aesCounterBlock!{CounterBits}(prefix, low, block + 3),
                                                   sourceBytes + offset,
                                                   destinationBytes + offset)
        block += 4
    }

    while block < fullBlockEnd
    {
        let offset = block * AesBlockSize
        let stream = (deref aes).encryptBlockHardware(aesCounterBlock!{CounterBits}(prefix, low, block))
        store(destinationBytes + offset, stream ^ load(sourceBytes + offset))
        block += 1
    }

    if block < endBlock
    {
        var tail: [16] u8
        store(ref tail[0], (deref aes).encryptBlockHardware(aesCounterBlock!{CounterBits}(prefix, low, block)))
        let offset = block * AesBlockSize
        for i in source.count - offset
        {
            destinationBytes[offset + i] = sourceBytes[offset + i] ^ tail[i]
        }

        Crypto.secureClear(tail)
    }
}

// Processes complete two-block batches and returns the index of the next block.
internal func aesXorCounterPairsSoftware!{CounterBits: u32}(aes: *Aes, prefix: U64x2, source: [..] const u8, destination: [..] u8, firstBlock, blockCount: u64)->u64
{
    let low          = aesCtrNetworkWord(prefix[1])
    let fullBlockEnd = Math.min(firstBlock + blockCount, source.count / AesBlockSize)
    var block        = firstBlock
    while block + 2 <= fullBlockEnd
    {
        let offset = block * AesBlockSize
        (deref aes).xorTwoCountersSoftware(aesCounterBlock!{CounterBits}(prefix, low, block),
                                           aesCounterBlock!{CounterBits}(prefix, low, block + 1),
                                           source.buffer + offset,
                                           destination.buffer + offset)
        block += 2
    }

    return block
}

private func aesCtrCryptBlocks(aes: *Aes, initialCounter: [AesCtrCounterSize] u8, source: [..] const u8, destination: [..] u8, firstBlock, blockCount: u64) fail
{
    if (deref aes).usesHardwareRounds()
    {
        if blockCount == 0
        {
            return
        }

        let prefix = cast #bit (U64x2, load(ref initialCounter[0]))
        let low    = Swag.byteSwap(prefix[1])
        if firstBlock + blockCount - 1 > Swag.U64.Max - low
        {
            aesXorCounterBlocksHardware!{128}(aes, prefix, source, destination, firstBlock, blockCount)
        }
        else
        {
            aesXorCounterBlocksHardware!{64}(aes, prefix, source, destination, firstBlock, blockCount)
        }

        return
    }

    // The public operation has already checked the final 128-bit counter.
    let prefix       = cast #bit (U64x2, load(ref initialCounter[0]))
    let initialLow   = aesCtrNetworkWord(prefix[1])
    let initialHigh  = aesCtrNetworkWord(prefix[0])
    let fullBlockEnd = Math.min(firstBlock + blockCount, source.count / AesBlockSize)
    var block        = firstBlock
    while block + 2 <= fullBlockEnd
    {
        let firstLow  = initialLow + block
        let secondLow = firstLow + 1
        var first     = prefix
        var second    = prefix
        first[0]  = aesCtrNetworkWord(initialHigh + cast(u64, firstLow < initialLow))
        second[0] = aesCtrNetworkWord(initialHigh + cast(u64, secondLow < initialLow))
        first[1]  = aesCtrNetworkWord(firstLow)
        second[1] = aesCtrNetworkWord(secondLow)
        let offset = block * AesBlockSize
        (deref aes).xorTwoCountersSoftware(cast #bit (U8x16, first), cast #bit (U8x16, second), source.buffer + offset, destination.buffer + offset)
        block += 2
    }

    while block < firstBlock + blockCount
    {
        var counter = initialCounter
        if not aesCtrAddCounter(ref counter, block)
        {
            fail Errors.BadParameterError{"AES-CTR counter range overflows 128 bits"}
        }

        var keyStream: [AesCtrCounterSize] u8
        try (deref aes).encryptBlock(counter, keyStream)
        let offset = block * AesCtrCounterSize
        let count  = Math.min(source.count - offset, AesCtrCounterSize)
        if count == AesBlockSize
        {
            store(destination.buffer + offset, load(source.buffer + offset) ^ load(ref keyStream[0]))
        }
        else
        {
            for index in count
            {
                destination[offset + index] = source[offset + index] ^ keyStream[index]
            }
        }

        Crypto.secureClear(counter)
        Crypto.secureClear(keyStream)
        block += 1
    }
}

private func aesCtrCryptBlocksParallel(aes: *Aes, initialCounter: [AesCtrCounterSize] u8, source: [..] const u8, destination: [..] u8, blockCount: u64) fail
{
    const BatchBlocks = 1024
    let batchCount = blockCount / BatchBlocks + cast(u64, (blockCount % BatchBlocks) != 0)
    catch parallel for |ref aes, ref initialCounter, ref source, ref destination, blockCount| batch in batchCount
    {
        let firstBlock = batch * BatchBlocks
        let count      = Math.min(blockCount - firstBlock, BatchBlocks)
        try aesCtrCryptBlocks(aes, initialCounter, source, destination, firstBlock, count)
    } as e
    {
        fail e
    }
}

// The caller supplies one validated counter and 1 to 16 accessible bytes.
#[Swag.NoInline]
internal func aesXorOneBlockHardware(aes: *Aes, counter: U8x16, source: [*] const u8, destination: [*] u8, count: u64)
{
    let stream = (deref aes).encryptBlockHardware(counter)
    if count == AesBlockSize
    {
        store(destination, stream ^ load(source))
        return
    }

    var tail: [2] u64
    store(ref tail[0], cast #bit(U64x2, stream))
    var first = 0_u64
    if count >= 8
    {
        cast([*] u64, destination)[0] = cast([*] const u64, source)[0] ^ tail[0]
        first = 8
    }

    let bytes = cast([*] const u8, ref tail[0])
    for index in first until count
    {
        destination[index] = source[index] ^ bytes[index]
    }

    Swag.atomicStore(ref tail[0], 0_u64)
    Swag.atomicStore(ref tail[1], 0_u64)
}

// Encrypts or decrypts bytes with AES-CTR using a 16, 24, or 32-byte key.
//
// `initialCounter` and input/output lengths must be exactly 16 bytes and equal, respectively.
// The counter is a 128-bit big-endian integer, incremented once per block. Input and output may
// be the same slice or disjoint; partial overlap is unsupported. Counter overflow fails before
// any output is written. AES-CTR does not authenticate the data, so callers must authenticate it
// with a separate construction before trusting decrypted plaintext.
func aesCtrCrypt(key, initialCounter, input: [..] const u8, output: [..] u8) fail
{
    if initialCounter.count != AesCtrCounterSize or output.count != input.count
    {
        fail Errors.BadParameterError{"AES-CTR needs a 16-byte counter and matching output length"}
    }

    const BlockSize = cast(u64, AesCtrCounterSize)
    let blockCount = input.count / BlockSize + cast(u64, (input.count % BlockSize) != 0)
    var counter: [AesCtrCounterSize] u8
    Swag.memcpy(ref counter[0], initialCounter.buffer, AesCtrCounterSize)
    if blockCount > 1
    {
        let words = cast #bit (U64x2, load(ref counter[0]))
        let low   = aesCtrNetworkWord(words[1])
        if blockCount - 1 > Swag.U64.Max - low and words[0] == Swag.U64.Max
        {
            fail Errors.BadParameterError{"AES-CTR counter range overflows 128 bits"}
        }
    }

    var aes = try Aes.create(key)

    // Keep instrumented calls out of the one-block keystream leaf.
    #static if not #safety(Swag.SafetyWhat.ValueBorrow) and
               not #safety(Swag.SafetyWhat.BoundCheck) and
               not #safety(Swag.SafetyWhat.Null)
    {
        if blockCount == 1 and aes.usesHardwareRounds()
        {
            aesXorOneBlockHardware(ref aes, load(ref counter[0]), input.buffer, output.buffer, input.count)
            Crypto.secureClear(counter)
            return
        }
    }

    if input.count < 64 * 1024 or Swag.workerCount() <= 1
    {
        try aesCtrCryptBlocks(ref aes, counter, input, output, 0, blockCount)
        Crypto.secureClear(counter)
        return
    }

    try aesCtrCryptBlocksParallel(ref aes, counter, input, output, blockCount)
    Crypto.secureClear(counter)
}
