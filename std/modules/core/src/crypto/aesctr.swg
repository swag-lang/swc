#global public
#global namespace Crypto
#global #[Swag.StrictSafety]
#global #[Swag.Safety(.Overflow, false)]

using Math.Simd

// AES-CTR counter block size in bytes.
public const AesCtrCounterSize = 16

#[Swag.Inline]
internal func aesGcmCounterBlock(initial: U64x2, index: u64)->U8x16
{
    var words = cast #bit (U32x4, initial)

    // GCM reserves counter one for its tag mask.
    words[3] = Math.nativeToBigEndian(cast(u32, index + 2))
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
        words[1] = Math.nativeToBigEndian(next)
        #static if CounterBits == 128
        {
            let high = Math.bigEndianToNative(initial[0])
            words[0] = Math.nativeToBigEndian(high + cast(u64, next < low))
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
private func aesXorCounterPairsHardware(aes: *const Aes, prefixFirst, prefixSecond, firstCounter: u64, input: [..] const u8, output: [..] u8, blockCount: u64)
{
    const Two:   AesCtrCounters = [0, 2, 0, 2]
    const Four:  AesCtrCounters = [0, 4, 0, 4]
    const Six:   AesCtrCounters = [0, 6, 0, 6]
    const Eight: AesCtrCounters = [0, 8, 0, 8]
    let schedule = aes.hardwareRoundKeyWords()
    let rounds   = cast(u32, schedule.count / 4) - 1
    let nonce    = cast #bit (AesCtrWords, cast(AesCtrCounters, [prefixFirst, prefixSecond, prefixFirst, prefixSecond]))
    let initial  = aesRoundKeyPair!{false}(schedule, 0) ^ nonce
    let final    = aesRoundKeyPair!{true}(schedule, rounds)
    var first    = cast(AesCtrCounters, [0_u64, firstCounter, 0_u64, firstCounter + 1])
    var second   = first + Two
    var third    = first + Four
    var fourth   = first + Six
    var offset   = 0_u64
    while offset < blockCount * AesBlockSize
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
            let key = aesRoundKeyPair!{false}(schedule, index)
            firstState  = Swag.vecAesEncryptRound(firstState, key)
            secondState = Swag.vecAesEncryptRound(secondState, key)
            thirdState  = Swag.vecAesEncryptRound(thirdState, key)
            fourthState = Swag.vecAesEncryptRound(fourthState, key)
        }

        Slice.storeAt(output, offset, Swag.vecAesEncryptLastRound(firstState, final) ^ Slice.loadAt!{AesCtrWords}(input, offset))
        Slice.storeAt(output, offset + 32, Swag.vecAesEncryptLastRound(secondState, final) ^ Slice.loadAt!{AesCtrWords}(input, offset + 32))
        Slice.storeAt(output, offset + 64, Swag.vecAesEncryptLastRound(thirdState, final) ^ Slice.loadAt!{AesCtrWords}(input, offset + 64))
        Slice.storeAt(output, offset + 96, Swag.vecAesEncryptLastRound(fourthState, final) ^ Slice.loadAt!{AesCtrWords}(input, offset + 96))
        offset += 4 * #sizeof(AesCtrWords)
    }
}

// Combines the last bytes of a message, shorter than one block, with the key stream.
private func aesXorTail(stream: U8x16, source: [..] const u8, destination: [..] u8)
{
    var bytes: [AesBlockSize] u8
    defer Crypto.secureClear(bytes)
    Slice.storeAt(bytes, 0, stream)
    for value, index in source
    {
        destination[index] = value ^ bytes[index]
    }
}

// The mode validates its full counter range before selecting the counter width. The first block of `source` has the counter `base`,
// for a caller that gives a part of a message.
internal func aesXorCounterBlocksHardware!{CounterBits: u32}(aes: *const Aes, prefix: U64x2, source: [..] const u8, destination: [..] u8, firstBlock, blockCount: u64, base = 0_u64)
{
    let low          = Math.bigEndianToNative(prefix[1])
    let endBlock     = firstBlock + blockCount
    let fullBlockEnd = Math.min(endBlock, source.count / AesBlockSize)
    var block        = firstBlock
    #static if (CounterBits == 32 or CounterBits == 64) and not #safety(Swag.SafetyWhat.ValueBorrow)
    {
        if block + 32 <= fullBlockEnd and Swag.hasCpuFeature(.WideAes)
        {
            let count        = (fullBlockEnd - block) & ~7_u64
            let offset       = block * AesBlockSize
            let prefixSecond = CounterBits == 32 ? prefix[1] & 0xFFFF_FFFF_u64 : 0_u64
            let firstCounter = CounterBits == 32 ? block + base + 2 : low + block + base
            aesXorCounterPairsHardware(aes, prefix[0], prefixSecond, firstCounter, source[offset until], destination[offset until], count)
            block += count
        }
    }

    #static if CounterBits == 32 or CounterBits == 64
    {
        while block + 8 <= fullBlockEnd
        {
            let offset  = block * AesBlockSize
            let counter = block + base
            aes.xorEightCountersHardware(aesCounterBlock!{CounterBits}(prefix, low, counter),
                                         aesCounterBlock!{CounterBits}(prefix, low, counter + 1),
                                         aesCounterBlock!{CounterBits}(prefix, low, counter + 2),
                                         aesCounterBlock!{CounterBits}(prefix, low, counter + 3),
                                         aesCounterBlock!{CounterBits}(prefix, low, counter + 4),
                                         aesCounterBlock!{CounterBits}(prefix, low, counter + 5),
                                         aesCounterBlock!{CounterBits}(prefix, low, counter + 6),
                                         aesCounterBlock!{CounterBits}(prefix, low, counter + 7),
                                         source[offset until],
                                         destination[offset until])
            block += 8
        }
    }

    while block + 4 <= fullBlockEnd
    {
        let offset  = block * AesBlockSize
        let counter = block + base
        aes.xorFourHardware!{false, false}(aesCounterBlock!{CounterBits}(prefix, low, counter),
                                           aesCounterBlock!{CounterBits}(prefix, low, counter + 1),
                                           aesCounterBlock!{CounterBits}(prefix, low, counter + 2),
                                           aesCounterBlock!{CounterBits}(prefix, low, counter + 3),
                                           source[offset until],
                                           destination[offset until])
        block += 4
    }

    while block < fullBlockEnd
    {
        let offset  = block * AesBlockSize
        let counter = block + base
        let stream  = aes.encryptBlockHardware(aesCounterBlock!{CounterBits}(prefix, low, counter))
        Slice.storeAt(destination, offset, stream ^ Slice.loadAt!{U8x16}(source, offset))
        block += 1
    }

    if block < endBlock
    {
        let offset  = block * AesBlockSize
        let counter = block + base
        aesXorTail(aes.encryptBlockHardware(aesCounterBlock!{CounterBits}(prefix, low, counter)), source[offset until], destination[offset until])
    }
}

// Processes complete two-block batches and returns the index of the next block. The first block of `source` has the counter `base`.
internal func aesXorCounterPairsSoftware!{CounterBits: u32}(aes: *const Aes, prefix: U64x2, source: [..] const u8, destination: [..] u8, firstBlock, blockCount: u64, base = 0_u64)->u64
{
    let low          = Math.bigEndianToNative(prefix[1])
    let fullBlockEnd = Math.min(firstBlock + blockCount, source.count / AesBlockSize)
    var block        = firstBlock
    while block + 2 <= fullBlockEnd
    {
        let offset = block * AesBlockSize
        aes.xorTwoCountersSoftware(aesCounterBlock!{CounterBits}(prefix, low, block + base),
                                   aesCounterBlock!{CounterBits}(prefix, low, block + base + 1),
                                   source[offset until],
                                   destination[offset until])
        block += 2
    }

    return block
}

// The public operation has already checked the final 128-bit counter.
private func aesCtrCryptBlocks(aes: *const Aes, initialCounter: U64x2, source: [..] const u8, destination: [..] u8, firstBlock, blockCount: u64)
{
    if not blockCount
    {
        return
    }

    let low = Math.bigEndianToNative(initialCounter[1])
    if aes.usesHardwareRounds()
    {
        if firstBlock + blockCount - 1 > Swag.U64.Max - low
        {
            aesXorCounterBlocksHardware!{128}(aes, initialCounter, source, destination, firstBlock, blockCount)
        }
        else
        {
            aesXorCounterBlocksHardware!{64}(aes, initialCounter, source, destination, firstBlock, blockCount)
        }

        return
    }

    // One full block and a partial one can remain after the pairs.
    let pairsEnd = aesXorCounterPairsSoftware!{128}(aes, initialCounter, source, destination, firstBlock, blockCount)
    for block in pairsEnd until firstBlock + blockCount
    {
        let offset = block * AesBlockSize
        let count  = Math.min(source.count - offset, AesBlockSize)
        let stream = aes.encryptBlockSoftware(aesCounterBlock!{128}(initialCounter, low, block))
        aesXorTail(stream, source[offset until offset + count], destination[offset until])
    }
}

private func aesCtrCryptBlocksParallel(aes: *const Aes, initialCounter: U64x2, source: [..] const u8, destination: [..] u8, blockCount: u64)
{
    const BatchBlocks = 1024_u64
    const BatchBytes  = BatchBlocks * AesBlockSize
    let low     = Math.bigEndianToNative(initialCounter[1])
    let outputs = Swag.partsOf(destination, BatchBytes)
    parallel for |aes, ref initialCounter, low, ref source, const outputs, blockCount| batch in outputs.count()
    {
        // Each batch starts with its own counter.
        let output  = outputs[batch]
        let first   = batch * BatchBlocks
        let counter = cast #bit (U64x2, aesCounterBlock!{128}(initialCounter, low, first))
        aesCtrCryptBlocks(aes, counter, source[batch * BatchBytes until batch * BatchBytes + output.count], output, 0, Math.min(blockCount - first, BatchBlocks))
    }
}

// The caller supplies one validated counter and 1 to 16 accessible bytes.
#[Swag.NoInline]
internal func aesXorOneBlockHardware(aes: *const Aes, counter: U8x16, source: [..] const u8, destination: [..] u8)
{
    let count  = source.count
    let stream = aes.encryptBlockHardware(counter)
    if count == AesBlockSize
    {
        Slice.storeAt(destination, 0, stream ^ Slice.loadAt!{U8x16}(source))
        return
    }

    var tail: [2] u64
    Slice.storeAt(tail, 0, stream)
    var first = 0_u64
    if count >= 8
    {
        Slice.storeAt(destination, 0, Slice.loadAt!{u64}(source) ^ tail[0])
        first = 8
    }

    let bytes = Slice.asBytes(tail)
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
    where lends output
{
    if initialCounter.count != AesCtrCounterSize or output.count != input.count
    {
        fail Errors.BadParameterError{"AES-CTR needs a 16-byte counter and matching output length"}
    }

    const BlockSize = cast(u64, AesBlockSize)
    let blockCount = input.count / BlockSize + cast(u64, (input.count % BlockSize) != 0)
    let counter    = Slice.loadAt!{U64x2}(initialCounter)
    if blockCount > 1 and
       blockCount - 1 > Swag.U64.Max - Math.bigEndianToNative(counter[1]) and
       counter[0] == Swag.U64.Max
    {
        fail Errors.BadParameterError{"AES-CTR counter range overflows 128 bits"}
    }

    var aes = try Aes.create(key)

    // Keep instrumented calls out of the one-block keystream leaf.
    #static if not #safety(Swag.SafetyWhat.ValueBorrow) and
               not #safety(Swag.SafetyWhat.BoundCheck) and
               not #safety(Swag.SafetyWhat.Null)
    {
        if blockCount == 1 and aes.usesHardwareRounds()
        {
            aesXorOneBlockHardware(ref aes, cast #bit (U8x16, counter), input, output)
            return
        }
    }

    if input.count < 64 * 1024 or Swag.workerCount() <= 1
    {
        aesCtrCryptBlocks(ref aes, counter, input, output, 0, blockCount)
    }
    else
    {
        aesCtrCryptBlocksParallel(ref aes, counter, input, output, blockCount)
    }
}
