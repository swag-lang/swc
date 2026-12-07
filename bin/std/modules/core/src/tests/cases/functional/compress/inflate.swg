#global if #command == Swag.CompilerCommand.Test
#global private

using Swag

// A zero back-reference window is invalid even when a stream has no matches.
#test
{
    const Input: [5] u8 = [0x11, 0x22, 0x33, 0x44, 0x55]
    var deflater: Compress.Deflate
    deflater.init(.NoCompression)
    var compressed: Array!{u8}
    expect deflater.compress(ref compressed, Input)

    var inflater:     Compress.Inflate
    var decoded:      Array!{u8}
    var errorOutcome: Swag.Error
    catch inflater.decompress(ref decoded, compressed.toSlice(), winSize: 0) into errorOutcome
    Swag.require(errorOutcome.value() is Errors.BadParameterError)
    Swag.require(decoded.isEmpty())
}

// Round-trip through Deflate -> Inflate (with the zlib header + adler32 trailer).
// Exercises the bulk-refill fast path and the post-stream checksum read.
#test
{
    var original: [4000] u8
    for i in 4000
    {
        original[i] = cast #bit (u8, (i * 7 + (i >> 2) + (i & 13)))
    }

    var zl:  Compress.ZLib
    let compressed   = expect zl.compress(original)
    var zl2: Compress.ZLib
    let decompressed = expect zl2.decompress(compressed.toSlice())
    Swag.require(decompressed.count == 4000)
    Swag.require(Slice.equals(decompressed.toSlice(), original))
}

// Every strict prefix of a dynamic Deflate stream must fail as invalid input, not panic while
// reading an incomplete Huffman header.
#test
{
    var original: [4000] u8
    for i in original.count
    {
        original[i] = cast(u8, (i * 37 + (i >> 2)) & 0xFF)
    }

    var deflater: Compress.Deflate
    deflater.init(.BestCompression)
    var compressed: Array!{u8}
    expect deflater.compress(ref compressed, original)

    for length in compressed.count
    {
        var inflater: Compress.Inflate
        var decoded:  Array!{u8}
        var outcome:  Swag.Error
        catch inflater.decompress(ref decoded, compressed.toSlice()[until length]) into outcome
        Swag.require(outcome.value() is Errors.InvalidFormatError)
    }
}

// An output limit is enforced while decoding, including within a repeated match, so callers can
// reject expansion bombs before the destination grows beyond their policy.
#test
{
    var original: [4096] u8
    for ref value in original
    {
        deref value = 0xA5
    }

    var deflater: Compress.Deflate
    deflater.init(.BestCompression, flags: .Zero)
    var compressed: Array!{u8}
    expect deflater.compress(ref compressed, original)

    var inflater: Compress.Inflate
    var decoded:  Array!{u8}
    var limitErrorOutcome: Swag.Error
    catch inflater.decompress(ref decoded, compressed.toSlice(), maxOutputSize: 128) into limitErrorOutcome
    let limitError = limitErrorOutcome.value()
    Swag.require((limitError is Errors.UnsupportedFormatError))
    Swag.require(decoded.count <= 128)
}

// `maxOutputSize` limits bytes appended by this call, independent of the existing prefix.
#test
{
    var original: [4096] u8
    for ref value in original
    {
        deref value = 0xA5
    }

    var deflater: Compress.Deflate
    deflater.init(.BestCompression, flags: .Zero)
    var compressed: Array!{u8}
    expect deflater.compress(ref compressed, original)

    const Prefix: [4] u8 = [0xDE, 0xAD, 0xBE, 0xEF]
    var atLimit: Array!{u8}
    atLimit.add(Prefix)

    var inflater: Compress.Inflate
    expect inflater.decompress(ref atLimit, compressed.toSlice(), maxOutputSize: original.count)
    Swag.require(atLimit.count == Prefix.count + original.count)
    Swag.require(Slice.equals(atLimit.toSlice()[until Prefix.count], Prefix))
    Swag.require(Slice.equals(atLimit.toSlice()[Prefix.count to], original))

    var tooShort: Array!{u8}
    tooShort.add(Prefix)
    var errorOutcome: Swag.Error
    catch inflater.decompress(ref tooShort, compressed.toSlice(), maxOutputSize: original.count - 1) into errorOutcome
    Swag.require(errorOutcome.value() is Errors.UnsupportedFormatError)
    Swag.require(tooShort.count >= Prefix.count)
    Swag.require(tooShort.count - Prefix.count <= original.count - 1)
    Swag.require(Slice.equals(tooShort.toSlice()[until Prefix.count], Prefix))
}

#test
{
    // Shift the compressed input and existing output prefix by one byte to exercise
    // both Inflate's bulk input refill and its unaligned distance>=8 output copy.
    var original: [2048] u8
    for i in original.count
    {
        original[i] = cast(u8, ((i % 11) * 17 + 3))
    }

    var deflater: Compress.Deflate
    deflater.init(.BestCompression, flags: .Zero)
    var compressed: Array!{u8}
    expect deflater.compress(ref compressed, original)

    var shifted: Array!{u8}
    shifted.add(0xEE)
    shifted.add(compressed.toSlice())

    var decoded: Array!{u8}
    decoded.add(0xDD)
    var inflater: Compress.Inflate
    expect inflater.decompress(ref decoded, shifted.toSlice()[1 to])
    Swag.require(decoded[0] == 0xDD)
    Swag.require(Slice.equals(decoded.toSlice()[1 to], original))
}

// Match distances and lengths around the 8/16-byte copy boundaries round-trip
// through the exact Deflate producer consumed by Inflate.
#test
{
    var input: Array!{u8}
    for distance in 1 to 33
    {
        input.clear()
        for i in distance
        {
            input.add(cast(u8, ((i * 19 + distance) & 0xFF)))
        }

        for 300
        {
            for i in distance
            {
                input.add(input[i])
            }
        }

        roundTrip(input.toSlice(), .Default)
    }
}

func nextSeed(seed: *u32)->u32
{
    var value = deref seed
    value      ^= value << #wrap 13
    value      ^= value >> 17
    value      ^= value << #wrap 5
    deref seed = value
    return value
}

// Six hundred thousand bytes decoded without a size hint, so the destination grows repeatedly,
// and dominated by matches at the far end of the window with a length short enough to keep the
// extra bits of both codes. The existing round trips stop at forty thousand bytes and near
// distances, so nothing else here exercises a wide symbol group against a growing destination.
#test
{
    const Block  = 30_000_u64
    const Copies = 20_u64

    var seed = 0x12345678_u32
    var payload: Array!{u8}
    payload.reserve(Block * Copies)
    for Block
    {
        payload.add(cast #bit (u8, nextSeed(ref seed)))
    }

    for copy in 1 until Copies
    {
        for index in Block
        {
            // A literal every two hundred bytes keeps each match well short of the longest one,
            // so its length code still carries extra bits.
            if index % 200 == 199
            {
                payload.add(cast #bit (u8, nextSeed(ref seed)))
            }
            else
            {
                payload.add(payload[index])
            }
        }

        // One short back-reference per copy, of a length nothing else in the stream uses. Against
        // a hundred thousand matches of the same length, its code reaches the longest the format
        // allows, past the twelve bits the decoder's fast table covers, so the fast loop has to
        // hand this match to the careful path.
        let rare = 3 + copy % 6
        let from = payload.count - 4000
        for byte in rare
        {
            payload.add(payload[from + byte])
        }
    }

    var writer: Compress.ZLib
    let compressed = expect writer.compress(payload.toSlice())

    var reader: Compress.ZLib
    let decoded = expect reader.decompress(compressed.toSlice())
    Swag.require(decoded.count == payload.count)
    Swag.require(Slice.equals(decoded.toSlice(), payload.toSlice()))
}

func roundTrip(input: [..] const u8, level: Compress.Deflate.CompressionLevel)
{
    var zl: Compress.ZLib
    let compressed = expect zl.compress(input, level)

    var reader: Compress.ZLib
    let decoded = expect reader.decompress(compressed.toSlice())
    Swag.require(decoded.count == input.count)
    Swag.require(Slice.equals(decoded.toSlice(), input))

    // Again with the decoded size known up front: that path pre-sizes the output,
    // so the block loop never grows it and takes different branches.
    var hinted: Compress.ZLib
    let sized = expect hinted.decompress(compressed.toSlice(), input.count)
    Swag.require(sized.count == input.count)
    Swag.require(Slice.equals(sized.toSlice(), input))
}

// Every length in a window around the eight-byte step of the block loop, at every
// compression level. The bit cursor refills eight source bytes at a time and the
// block loop copies matches eight output bytes at a time, so a stream is only
// really exercised when its blocks stop at each of those offsets in turn.
#test
{
    var buffer: [80] u8
    for i in 80
    {
        buffer[i] = cast #bit (u8, (i * 29 + (i >> 1)))
    }

    for n in 80
    {
        roundTrip(buffer[0 until n], .BestSpeed)
        roundTrip(buffer[0 until n], .Default)
        roundTrip(buffer[0 until n], .NoCompression)
    }
}

// Back-references of every distance class the block loop distinguishes: a run of
// one byte, short overlapping patterns, and the distances it
// copies in whole words, including matches that end right at the buffer.
#test
{
    for distance in 1_u64 to 12_u64
    {
        var buffer: Array!{u8}
        for i in 64
        {
            buffer.add(cast #bit (u8, (i * 13)))
        }

        for 512
        {
            buffer.add(buffer[buffer.count - distance])
        }

        roundTrip(buffer.toSlice(), .BestSpeed)
        roundTrip(buffer.toSlice(), .BestCompression)
    }
}

// A payload that does not compress: the block loop then runs once per output byte
// and spends its time in the literal path, which is the shape a stored photograph
// produces. The counterpart is a payload that is one long match.
#test
{
    var noisy: Array!{u8}
    var seed = 0x2545F491_u32
    for 40000
    {
        seed ^= seed << #wrap 13
        seed ^= seed >> 17
        seed ^= seed << #wrap 5
        noisy.add(cast #bit (u8, seed))
    }

    roundTrip(noisy.toSlice(), .BestSpeed)
    roundTrip(noisy.toSlice(), .Default)

    var flat: Array!{u8}
    for 40000
    {
        flat.add(0xA5)
    }

    roundTrip(flat.toSlice(), .BestSpeed)
    roundTrip(flat.toSlice(), .BestCompression)
}

// A truncated stream fails instead of decoding past the end of its input.
#test
{
    var original: [4000] u8
    for i in 4000
    {
        original[i] = cast #bit (u8, ((i * 7919 + i * i * 31) >> 3))
    }

    var deflater: Compress.Deflate
    deflater.init(.Default, flags: .Zero)
    var compressed: Array!{u8}
    expect deflater.compress(ref compressed, original)

    var inflater:         Compress.Inflate
    var decoded:          Array!{u8}
    var truncatedOutcome: Swag.Error
    catch inflater.decompress(ref decoded, compressed.toSlice()[until compressed.count / 2]) into truncatedOutcome
    let truncated = truncatedOutcome.value()
    Swag.require(truncated is Errors.InvalidFormatError)
}

// A stored block longer than the remaining input fails instead of reading past it.
#test
{
    // Final stored block announcing 0xFFFF bytes, followed by two.
    let stored:          [7] u8 = [0x01, 0xFF, 0xFF, 0x00, 0x00, 0x41, 0x42]
    var inflater:        Compress.Inflate
    var decoded:         Array!{u8}
    var overlongOutcome: Swag.Error
    catch inflater.decompress(ref decoded, stored) into overlongOutcome
    let overlong = overlongOutcome.value()
    Swag.require(overlong is Errors.InvalidFormatError)
}

// Fixed length-three matches with reserved distance symbols or missing distance extra bits.
#test
{
    const Invalid: [3][4] u8 = [
        [0x73, 0x04, 0x3E, 0x00],
        [0x73, 0x04, 0x7E, 0x00],
        [0x73, 0x04, 0x5E, 0x00]]
    for index in 3
    {
        var inflater: Compress.Inflate
        var decoded:  Array!{u8}
        var error:    Swag.Error
        catch inflater.decompress(ref decoded, Invalid[index]) into error
        Swag.require(error.value() is Errors.InvalidFormatError and decoded.isEmpty())
    }
}

// Literal/length symbols 286 and 287 are reserved even when the decoded length would be zero.
#test
{
    // Final fixed block: reserved length symbol 286, distance zero, then end-of-block.
    let reservedLength: [3] u8 = [0x1B, 0x03, 0x00]
    var inflater:       Compress.Inflate
    var decoded:        Array!{u8}
    var errorOutcome:   Swag.Error
    catch inflater.decompress(ref decoded, reservedLength) into errorOutcome
    Swag.require(errorOutcome.value() is Errors.InvalidFormatError)
    Swag.require(decoded.isEmpty())
}

#test
{
    // Final fixed block: reserved length symbol 287, distance zero, then end-of-block.
    let reservedLength: [3] u8 = [0x1B, 0x07, 0x00]
    var inflater:       Compress.Inflate
    var decoded:        Array!{u8}
    var errorOutcome:   Swag.Error
    catch inflater.decompress(ref decoded, reservedLength) into errorOutcome
    Swag.require(errorOutcome.value() is Errors.InvalidFormatError)
    Swag.require(decoded.isEmpty())
}

// A dynamic block cannot announce more than 286 literal/length codes.
#test
{
    let tooManyCodes: [3] u8 = [0x05, 0xF8, 0x00]
    var inflater:     Compress.Inflate
    var decoded:      Array!{u8}
    var errorOutcome: Swag.Error
    catch inflater.decompress(ref decoded, tooManyCodes) into errorOutcome
    Swag.require(errorOutcome.value() is Errors.InvalidFormatError)
}

// A stream may use no back-reference farther away than the window announced by its container.
#test
{
    var input: [128] u8
    for index in input.count
    {
        input[index] = cast(u8, index & 1)
    }

    var deflater: Compress.Deflate
    deflater.init(.BestCompression)
    var compressed: Array!{u8}
    expect deflater.compress(ref compressed, input)

    var inflater:     Compress.Inflate
    var decoded:      Array!{u8}
    var errorOutcome: Swag.Error
    catch inflater.decompress(ref decoded, compressed.toSlice(), winSize: 1) into errorOutcome
    Swag.require(errorOutcome.value() is Errors.InvalidFormatError)
}

// Every strict prefix of a complete stored Deflate stream is rejected. This
// includes an empty input and truncation in the block header, length, and data.
#test
{
    let input:    [5] u8 = [0x11, 0x22, 0x33, 0x44, 0x55]
    var deflater: Compress.Deflate
    deflater.init(.NoCompression)
    var compressed: Array!{u8}
    expect deflater.compress(ref compressed, input)

    for length in compressed.count
    {
        var inflater:     Compress.Inflate
        var decoded:      Array!{u8}
        var errorOutcome: Swag.Error
        catch inflater.decompress(ref decoded, compressed.toSlice()[until length]) into errorOutcome
        Swag.require(errorOutcome.value() is Errors.InvalidFormatError)
        Swag.require(decoded.isEmpty())
    }
}

// A newly appended stream cannot reference bytes from an earlier output prefix.
#test
{
    const MatchWithoutHistory: [3] u8 = [0x03, 0x02, 0x00]
    const Prefix: [4] u8 = [1, 2, 3, 4]
    var output: Array!{u8}
    output.add(Prefix)

    var decoder: Compress.Inflate
    var outcome: Swag.Error
    catch decoder.decompress(ref output, MatchWithoutHistory) into outcome
    Swag.require(outcome.value() is Errors.InvalidFormatError)
    Swag.require(Slice.equals(output.toSlice(), Prefix))
}
