#global #[Swag.StrictSafety]
#global private

using Swag

// Appending rejects input that begins before but overlaps the destination capacity.
#[Swag.TestTag("compress.zlib.partial-overlap")]
#test
{
    var writer:  Compress.ZLib
    let packed = expect writer.compress("partially overlapping input")
    var storage: [64] u8
    for index in packed.count
    {
        storage[index] = packed[index]
    }

    let input = storage[until packed.count]
    var output: Array!{u8}
    #[Swag.Trusted("The empty array shows the local storage past its first 4 bytes, and lets it go before it is dropped")]
    {
        output.buffer   = cast([*] u8, ref storage[0]) + 4
        output.capacity = storage.count - 4
    }

    defer
    {
        #[Swag.Trusted("The array gives the local storage back, so that its drop frees nothing")]
        {
            output.buffer = null
        }
    }

    var reader: Compress.ZLib
    #[Swag.Trusted("decompress compares the two ranges and refuses the call before it writes anything")]
    {
        requireError(try reader.decompress(ref output, input), Errors.BadParameterError)
    }
}

// A truncated Adler-32 trailer is rejected at every byte boundary.
#test
{
    var zlib: Compress.ZLib
    let compressed = expect zlib.compress("checksum boundary")
    for missing in [1_u64, 2, 3, 4]
    {
        var reader: Compress.ZLib
        requireError(try reader.decompress(compressed[until compressed.count - missing]), Errors.InvalidFormatError)
    }
}

// A caller can cap inflation exactly and reject output before reserving an oversized hint.
#test
{
    let input      = cast([..] const u8, "bounded output")
    var writer: Compress.ZLib
    let compressed = expect writer.compress(input)

    var exactReader: Compress.ZLib
    let decoded = expect exactReader.decompress(compressed.toSlice(), input.count, input.count)
    Swag.require(Slice.equals(decoded.toSlice(), input))

    var limitedReader: Compress.ZLib
    var limitedResult: #decltype(expect limitedReader.decompress(compressed.toSlice()))
    var limitedError:  Swag.Error
    catch
    {
        limitedResult = try limitedReader.decompress(compressed.toSlice(), maxOutputSize: input.count - 1)
    } into limitedError
    Swag.require(limitedResult.isEmpty())
    Swag.require(limitedError.value() is Errors.UnsupportedFormatError)

    var hintReader: Compress.ZLib
    var hintResult: #decltype(expect hintReader.decompress(compressed.toSlice()))
    var hintError:  Swag.Error
    catch
    {
        hintResult = try hintReader.decompress(compressed.toSlice(), input.count, input.count - 1)
    } into hintError
    Swag.require(hintResult.isEmpty())
    Swag.require(hintError.value() is Errors.UnsupportedFormatError)
}

func fillCompressPattern(buffer: [..] u8)
{
    for i in buffer.count
    {
        let repeated = (i / 17) & 0xFF
        buffer[i] = cast(u8, ((i * 31 + repeated + (i >> 3)) & 0xFF))
    }
}

func assertZLibRoundTrip(input: [..] const u8, level: Compress.Deflate.CompressionLevel)
{
    var zlib: Compress.ZLib
    let compressed = expect zlib.compress(input, level)
    Swag.require(compressed.count >= 6)
    Swag.require(compressed[0] == 0x78)
    Swag.require(compressed[1] == 0x9C)

    var reader: Compress.ZLib
    let decoded = expect reader.decompress(compressed.toSlice(), input.count)
    Swag.require(Slice.equals(decoded.toSlice(), input))
}

func assertDeflateRoundTrip(input: [..] const u8, level: Compress.Deflate.CompressionLevel, strategy: Compress.Deflate.CompressionStrategy)
{
    var deflater: Compress.Deflate
    deflater.init(level, strategy)

    var compressed: Array!{u8}
    expect deflater.compress(ref compressed, input)
    Swag.require(not compressed.isEmpty())

    var inflater: Compress.Inflate
    var decoded:  Array!{u8}
    expect inflater.decompress(ref decoded, compressed.toSlice())
    Swag.require(Slice.equals(decoded.toSlice(), input))
}

#test
{
    var empty:     Array!{u8}
    let small:     [13] u8 = [0, 1, 1, 2, 3, 5, 8, 13, 21, 34, 55, 89, 144]
    var patterned: [4097] u8
    fillCompressPattern(patterned)

    assertZLibRoundTrip(empty.toSlice(), .NoCompression)
    assertZLibRoundTrip(small, .BestSpeed)
    assertZLibRoundTrip(patterned, .Default)
    assertZLibRoundTrip(patterned, .BestCompression)
}

#test
{
    var repeated: [2048] u8
    for i in repeated.count
    {
        repeated[i] = cast(u8, ((i / 8) & 7))
    }

    assertDeflateRoundTrip(repeated, .NoCompression, .Default)
    assertDeflateRoundTrip(repeated, .BestSpeed, .Fixed)
    assertDeflateRoundTrip(repeated, .Default, .HuffmanOnly)
    assertDeflateRoundTrip(repeated, .BestCompression, .Rle)
}

#test
{
    const RunBytes = 259_u64
    var input: Array!{u8}
    input.resize(2 * 32768 + 17)
    for run in (input.count + RunBytes - 1) / RunBytes
    {
        let start = run * RunBytes
        Slice.fill(input[start until start + Math.min(RunBytes, input.count - start)], cast(u8, run))
    }

    for size in [4_u64, 18, 19, RunBytes, 32769, input.count]
    {
        assertDeflateRoundTrip(input.toSlice()[until size], .Default, .Rle)
    }
}

#test
{
    const Pattern = "abc"
    var input: [65536] u8
    for index in input.count
    {
        input[index] = Pattern[index % Pattern.count]
    }

    var encoder: Compress.Deflate
    var packed:  Array!{u8}
    encoder.init(.Default, .HuffmanOnly)
    expect encoder.compress(ref packed, input)

    // Every encoded literal occupies at least one bit.
    Swag.require(packed.count >= input.count / 8)
    var decoder: Compress.Inflate
    var plain:   Array!{u8}
    expect decoder.decompress(ref plain, packed.toSlice())
    Swag.require(Slice.equals(plain.toSlice(), input))
}

// Aligned Deflate fragments form one stream across both packed and stored blocks.
#test
{
    const Ends: [3] u64 = [321, 1065, 4097]
    var input: [4097] u8
    fillCompressPattern(input)
    for level in [Compress.Deflate.CompressionLevel.NoCompression, .BestSpeed, .Default]
    {
        var deflater: Compress.Deflate
        var packed:   Array!{u8}
        var start = 0_u64
        for end, index in Ends
        {
            deflater.init(level, flags: .Zero)
            expect deflater.compressFragment(ref packed, input[start until end], continued: index + 1 < Ends.count)
            start = end
        }

        var inflater: Compress.Inflate
        var decoded:  Array!{u8}
        expect inflater.decompress(ref decoded, packed.toSlice())
        Swag.require(Slice.equals(decoded.toSlice(), input))
    }
}

// A large parallel stream preserves input order and carries a single zlib checksum.
#[Swag.TestTag("stress")]
#test
{
    var input = Array!{u8}.createBuffer(4 * 1024 * 1024 + 17)
    fillCompressPattern(input.toSlice())
    var zlib: Compress.ZLib
    var chunks = #move expect zlib.compressParallelChunks(input.toSlice(), .BestSpeed)
    let expectedCount = Compress.deflateFragmentCount(input.count)
    Swag.require(expectedCount > 8 and chunks.count() == expectedCount)
    let packed = #move chunks.moveToArray()
    let output = expect zlib.decompress(packed.toSlice(), input.count)
    Swag.require(Slice.equals(output.toSlice(), input.toSlice()))

    var again    = #move expect zlib.compressParallelChunks(input.toSlice(), .BestSpeed)
    let repeated = #move again.moveToArray()
    Swag.require(Slice.equals(repeated.toSlice(), packed.toSlice()))
    let serial      = expect zlib.compress(input.toSlice(), .BestSpeed)
    Swag.require(Slice.equals(serial.toSlice(), packed.toSlice()) == (Compress.deflateFragmentCount(input.count) == 1))
}

// The fast parser reuses match storage. A later standard stream must see fresh links.
#[Swag.TestTag("stress")]
#test
{
    var input = Array!{u8}.createBuffer(4 * 1024 * 1024 + 19)
    fillCompressPattern(input.toSlice())
    var zlib: Compress.ZLib
    let standard = expect zlib.compress(input.toSlice(), .BestSpeed)
    let fast     = expect zlib.compress(input.toSlice(), .BestSpeed, .FastMatches)
    let decoded  = expect zlib.decompress(fast.toSlice(), input.count)
    Swag.require(Slice.equals(decoded.toSlice(), input.toSlice()))
    let reused = expect zlib.compress(input.toSlice(), .BestSpeed)
    Swag.require(Slice.equals(reused.toSlice(), standard.toSlice()))

    var chunks = #move expect zlib.compressParallelChunks(input.toSlice(), .BestSpeed, .FastMatches)
    let packed = #move chunks.moveToArray()
    let output = expect zlib.decompress(packed.toSlice(), input.count)
    Swag.require(Slice.equals(output.toSlice(), input.toSlice()))
}

#test
{
    let tooSmall:       [5] u8 = [0x78, 0x9C, 0, 0, 0]
    var reader:         Compress.ZLib
    var errAOutcome:    Swag.Error
    var tooSmallResult: #decltype(expect reader.decompress(tooSmall))
    catch { tooSmallResult = try reader.decompress(tooSmall) } into errAOutcome
    let errA = errAOutcome.value()
    Swag.require(tooSmallResult.isEmpty())
    Swag.require((errA is Errors.InvalidFormatError))

    let badMethod:       [6] u8 = [0x79, 0x9C, 0, 0, 0, 0]
    var badMethodReader: Compress.ZLib
    var errBOutcome:     Swag.Error
    var badMethodResult: #decltype(expect badMethodReader.decompress(badMethod))
    catch { badMethodResult = try badMethodReader.decompress(badMethod) } into errBOutcome
    let errB = errBOutcome.value()
    Swag.require(badMethodResult.isEmpty())
    Swag.require((errB is Errors.InvalidFormatError))

    let badHeader:        [6] u8 = [0x78, 0x9D, 0, 0, 0, 0]
    var badHeaderReader:  Compress.ZLib
    var errHeaderOutcome: Swag.Error
    var badHeaderResult:  #decltype(expect badHeaderReader.decompress(badHeader))
    catch { badHeaderResult = try badHeaderReader.decompress(badHeader) } into errHeaderOutcome
    let errHeader = errHeaderOutcome.value()
    Swag.require(badHeaderResult.isEmpty())
    Swag.require(errHeader is Errors.InvalidFormatError)

    let dictionary:       [6] u8 = [0x78, 0x20, 0, 0, 0, 0]
    var dictionaryReader: Compress.ZLib
    var errCOutcome:      Swag.Error
    var dictionaryResult: #decltype(expect dictionaryReader.decompress(dictionary))
    catch { dictionaryResult = try dictionaryReader.decompress(dictionary) } into errCOutcome
    let errC = errCOutcome.value()
    Swag.require(dictionaryResult.isEmpty())
    Swag.require((errC is Errors.UnsupportedFormatError))

    // CINFO 8 is a valid header check but announces a window larger than 32 KiB.
    let largeWindow:        [6] u8 = [0x88, 0x1C, 0, 0, 0, 0]
    var largeWindowReader:  Compress.ZLib
    var largeWindowResult:  #decltype(expect largeWindowReader.decompress(largeWindow))
    var largeWindowOutcome: Swag.Error
    catch { largeWindowResult = try largeWindowReader.decompress(largeWindow) } into largeWindowOutcome
    Swag.require(largeWindowResult.isEmpty())
    Swag.require(largeWindowOutcome.value() is Errors.UnsupportedFormatError)
}

#test
{
    var input: [257] u8
    fillCompressPattern(input)

    var zlib: Compress.ZLib
    var compressed = expect zlib.compress(input)
    Swag.require(compressed.count > 6)

    compressed[compressed.count - 1] ^= 0x5A

    var reader:      Compress.ZLib
    var err6Outcome: Swag.Error
    var decoded:     #decltype(expect reader.decompress(compressed.toSlice()))
    catch { decoded = try reader.decompress(compressed.toSlice()) } into err6Outcome
    let err6 = err6Outcome.value()
    Swag.require(decoded.isEmpty())
    Swag.require((err6 is Errors.InvalidFormatError))
}

// One ZLib instance resets its encoder and decoder when reused across different stream sizes.
#test
{
    var zlib:  Compress.ZLib
    let first: [3] u8   = [1, 2, 3]
    let firstCompressed = expect zlib.compress(first)
    let firstDecoded    = expect zlib.decompress(firstCompressed.toSlice())
    Swag.require(Slice.equals(firstDecoded.toSlice(), first))

    var empty: Array!{u8}
    let emptyCompressed = expect zlib.compress(empty.toSlice())
    let emptyDecoded    = expect zlib.decompress(emptyCompressed.toSlice(), 8)
    Swag.require(emptyDecoded.isEmpty())

    var larger: [257] u8
    fillCompressPattern(larger)
    let largerCompressed = expect zlib.compress(larger)
    let largerDecoded    = expect zlib.decompress(largerCompressed.toSlice())
    Swag.require(largerDecoded.count == larger.count)
    Swag.require(Slice.equals(largerDecoded.toSlice(), larger))
}

// Failed appends preserve the output prefix even when validation reaches the checksum.
#test
{
    const Prefix = "prefix"
    const First  = "first first first"
    const Second = "second second second"
    var zlib: Compress.ZLib
    let first  = expect zlib.compress(First)
    var second = expect zlib.compress(Second)

    var output: Array!{u8}
    output.add(cast([..] const u8, Prefix))
    expect zlib.decompress(ref output, first.toSlice(), maxOutputSize: First.count)
    Swag.require(Slice.equals(output.toSlice(), cast([..] const u8, "prefixfirst first first")))
    expect zlib.decompress(ref output, second.toSlice(), maxOutputSize: Second.count)
    let expected = cast([..] const u8, "prefixfirst first firstsecond second second")
    Swag.require(Slice.equals(output.toSlice(), expected))

    second[second.count - 1] ^= 1
    requireError(try zlib.decompress(ref output, second.toSlice()), Errors.InvalidFormatError)
    Swag.require(Slice.equals(output.toSlice(), expected))
}

// A damaged stream gives what comes before the damage, and all of its content when only the checksum is wrong.
#test
{
    var input: Array!{u8}
    var state = 1_u32
    for _ in 20_000
    {
        state = state * 25_173 % 65_536 + 13_849
        input.add(cast(u8, (state >> 8) & 31))
    }

    var codec: Compress.ZLib
    var packed = expect codec.compress(input.toSlice())
    let half   = codec.decompressPrefix(packed.toSlice()[until packed.count / 2], input.count)
    Swag.require(half.count > 1000 and half.count < input.count)
    Swag.require(Slice.equals(half.toSlice(), input.toSlice()[until half.count]))
    Swag.require(codec.decompressPrefix(packed.toSlice(), 100).count <= 100)

    packed[packed.count - 1] ^= 1
    Swag.require(Slice.equals(codec.decompressPrefix(packed.toSlice(), input.count).toSlice(), input.toSlice()))
    packed[0] = 0
    Swag.require(codec.decompressPrefix(packed.toSlice(), input.count).isEmpty())
}

// Direct output stays inside the supplied range even on the final overlapping match.
#test
{
    var input: [4097] u8
    Slice.fill(input[0 to], 0x5A)
    var codec: Compress.ZLib
    let packed = expect codec.compress(input)

    var target: [4099] u8
    target[0] = 0xA5
    target[target.count - 1] = 0xC3
    let size = expect codec.decompressInto(target[1 until target.count - 1], packed.toSlice())
    Swag.require(size == input.count)
    Swag.require(Slice.equals(target[1 until target.count - 1], input))
    Swag.require(target[0] == 0xA5 and target[target.count - 1] == 0xC3)

    requireError(try codec.decompressInto(target[1 until target.count - 2], packed.toSlice()), Errors.UnsupportedFormatError)
    Swag.require(target[0] == 0xA5 and target[target.count - 2] == 0x5A and target[target.count - 1] == 0xC3)

    requireError(try codec.decompressInto(packed[1 to], packed.toSlice()), Errors.BadParameterError)
}
