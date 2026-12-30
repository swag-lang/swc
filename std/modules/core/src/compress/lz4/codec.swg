#global public
#global namespace Compress.Lz4
#global #[Swag.StrictSafety]

using Core.Errors

private alias Lz4FastPresetMatchFinder    = LzBlockMatchFinder!{32, true, 4096}
private alias Lz4FastestPresetMatchFinder = LzBlockMatchFinder!{32, true, 4096, 2}

// Compresses `buffer` into an owned, independent LZ4 block.
//
// The block carries no decoded size, checksum, or frame header. Store the decoded byte count
// separately for [[Core.Compress.Lz4.decompress]]. Inputs above `0x7E000000` bytes fail with
// [[Core.Errors.UnsupportedFormatError]]. Empty input produces a one-byte block.
//
// ```swag
// let source = cast([..] const u8, "hello, hello, hello")
// let packed = try Compress.Lz4.compress(source)
// let output = try Compress.Lz4.decompress(packed.toSlice(), source.count)
// ```
func compress(buffer: [..] const u8)->Array!{u8} fail
{
    return try encode!{LzMatchFinder}(buffer)
}

// Compresses `buffer` into an owned LZ4 block using a match index capped at 4,096 entries.
//
// For inputs of at least 16 KiB, a sample with no repeated words skips match indexing. This can
// improve speed and produce larger output than [[Core.Compress.Lz4.compress]]. The block uses the
// same format and decodes with [[Core.Compress.Lz4.decompress]].
func compressFast(buffer: [..] const u8)->Array!{u8} fail
{
    return try compressFastWithFinder!{Lz4FastPresetMatchFinder}(buffer)
}

// Compresses `buffer` into an owned LZ4 block with sparse match searches for higher throughput.
//
// Inputs larger than 8 KiB with no repeated sampled words skip match indexing. Other inputs use a
// match index capped at 4,096 entries with a sparser search than [[Core.Compress.Lz4.compressFast]].
// This can produce larger output. The block follows the size limit and format of
// [[Core.Compress.Lz4.compress]].
func compressFastest(buffer: [..] const u8)->Array!{u8} fail
{
    return try compressFastWithFinder!{Lz4FastestPresetMatchFinder}(buffer)
}

private func compressFastWithFinder!{Finder}(buffer: [..] const u8)->Array!{u8} fail
{
    if buffer.count >= 16 * 1024 and buffer.count <= 0x7E000000 and not hasRepeatedWordSample(buffer)
    {
        var result: Array!{u8}
        writeSequence(ref result, buffer, 0, 0)
        return result
    }

    return try encode!{Finder}(buffer)
}

// Compresses `buffer` into an owned LZ4 block using a deeper match search.
//
// Uses more CPU time and up to 384 KiB for the match index to look for longer matches.
// The block and its size limit follow [[Core.Compress.Lz4.compress]] and the result
// decodes with [[Core.Compress.Lz4.decompress]].
func compressCompact(buffer: [..] const u8)->Array!{u8} fail
{
    return try encode!{ChainMatchFinder}(buffer)
}

internal func encode!{Finder}(buffer: [..] const u8)->Array!{u8} fail
    where drops Finder
{
    if buffer.count > 0x7E000000
    {
        fail UnsupportedFormatError{"LZ4 input exceeds the block size limit"}
    }

    var result: Array!{u8}
    appendEncoded!{Finder}(ref result, buffer)
    return result
}

internal func appendEncoded!{Finder}(result: *Array!{u8}, buffer: [..] const u8)
    where ends result
    where drops Finder
{
    var literalStart = 0_u64

    // A match must start at least twelve bytes before the end and leave five final literals.
    if buffer.count >= 13
    {
        var finder: Finder
        finder.init(buffer.count)
        let lastStart = buffer.count - 12
        let matchEnd  = buffer.count - 5
        while literalStart <= lastStart
        {
            let match = finder.find(buffer, literalStart, lastStart, matchEnd)
            if not match.length
            {
                break
            }

            writeSequence(result, buffer[literalStart until match.at], match.distance, match.length - 4)
            literalStart = match.at + match.length
        }
    }

    writeSequence(result, buffer[literalStart to], 0, 0)
}

// Decodes one independent LZ4 block into an owned array of exactly `outputSize` bytes.
//
// Use a trusted size or check it against an allocation limit before calling. A malformed
// block or a decoded size mismatch fails with [[Core.Errors.InvalidFormatError]].
func decompress(buffer: [..] const u8, outputSize: u64)->Array!{u8} fail
{
    if not buffer.count or outputSize / 255 > buffer.count
    {
        fail InvalidFormatError{"LZ4 block cannot produce the requested output size"}
    }

    var result: Array!{u8}
    if outputSize
    {
        result.reserve(outputSize)
        #[Swag.Trusted("The decoder writes every byte or fails, and the array goes no further when it fails")]
        {
            result.resizeUninitialized(outputSize)
        }
    }

    try decompressInto(result.toSlice(), buffer)
    return result
}

// Decodes one independent LZ4 block into an exactly sized output slice.
//
// Input and output must be disjoint. Overlap fails with [[Core.Errors.BadParameterError]].
// A malformed block or size mismatch fails with [[Core.Errors.InvalidFormatError]] and can
// leave a partially written output.
func decompressInto(output: [..] u8, buffer: [..] const u8) fail
{
    if lzBuffersOverlap(output, buffer)
    {
        fail BadParameterError{}
    }

    discard try decodeBlock!{true}(output, buffer, 0)
}

// The prefix of 'output' holds history from preceding blocks in a linked frame.
internal func decodeBlock!{ExactSize: bool, PreserveTail: bool = false}(output: [..] u8, buffer: [..] const u8, history: u64, limited = false)->u64 fail
{
    // A short output has no valid start for the full fast-path write.
    const FastOutputMargin = 32_u64 - 1
    let fastWriteEnd = Math.max(output.count, FastOutputMargin) - FastOutputMargin

    var offset      = 0_u64
    var written     = history
    var latestMatch = 0_u64
    while offset < buffer.count
    {
        let token = buffer[offset]
        offset += 1
        var literalLength = cast(u64, token >> 4)
        var matchLength   = cast(u64, token & 15)

        // The usual short sequence fits within these loads and stores. Future sequences
        // overwrite any extra bytes written within the destination slice. For a caller
        // buffer with an unknown size, require 20 packed bytes after the match offset.
        // A suffix decoding to at most 17 bytes can encode to at most 19 bytes.
        if literalLength < 15 and
           matchLength < 15 and
           buffer.count - offset >= (PreserveTail ? 36 : 16) and
           written < fastWriteEnd
        {
            let matchOffset = offset + literalLength
            let matchStart  = written + literalLength
            let distance    = cast(u64, Math.readLittleEndian!{u16}(buffer, matchOffset))
            if distance >= 8 and distance <= matchStart
            {
                let from = matchStart - distance
                Slice.storeAt(output, written, Slice.loadAt!{Math.Simd.U8x16}(buffer, offset))
                Slice.storeAt(output, matchStart, Slice.loadAt!{u64}(output, from))
                Slice.storeAt(output, matchStart + 8, Slice.loadAt!{u64}(output, from + 8))
                Slice.storeAt(output, matchStart + 16, Slice.loadAt!{u16}(output, from + 16))
                offset      = matchOffset + 2
                written     = matchStart + matchLength + 4
                latestMatch = ExactSize ? 1 : matchStart + 1
                continue
            }
        }

        if literalLength == 15
        {
            literalLength = try readExtendedLength(buffer, ref offset)
        }

        if literalLength > buffer.count - offset or literalLength > output.count - written
        {
            if not ExactSize and limited and literalLength <= buffer.count - offset
            {
                fail UnsupportedFormatError{"LZ4 output exceeds the configured limit"}
            }

            fail InvalidFormatError{"LZ4 literals exceed the input or output size"}
        }

        if literalLength
        {
            Slice.copy(output[written until written + literalLength], buffer[offset until offset + literalLength])
        }

        offset  += literalLength
        written += literalLength

        if offset == buffer.count
        {
            if (ExactSize and written != output.count) or
               (latestMatch and (literalLength < 5 or (not ExactSize and written - (latestMatch - 1) < 12)))
            {
                fail InvalidFormatError{"LZ4 final literals disagree with the output size or block ending"}
            }

            return written - history
        }

        let remaining = output.count - written
        if buffer.count - offset < 2 or remaining < 12
        {
            if not ExactSize and limited and buffer.count - offset >= 2
            {
                fail UnsupportedFormatError{"LZ4 output exceeds the configured limit"}
            }

            fail InvalidFormatError{"LZ4 block ends inside a match"}
        }

        let distance = cast(u64, Math.readLittleEndian!{u16}(buffer, offset))
        offset += 2
        if not distance or distance > written
        {
            fail InvalidFormatError{"LZ4 match distance exceeds the available history or is zero"}
        }

        if matchLength == 15
        {
            matchLength = try readExtendedLength(buffer, ref offset)
        }

        if matchLength > remaining - 4
        {
            if not ExactSize and limited
            {
                fail UnsupportedFormatError{"LZ4 output exceeds the configured limit"}
            }

            fail InvalidFormatError{"LZ4 match exceeds the output size"}
        }

        Compress.copyLzMatch!{true}(output, written, distance, matchLength + 4)
        latestMatch = ExactSize ? 1 : written + 1
        written     += matchLength + 4
    }

    fail InvalidFormatError{"LZ4 block is missing its final literal sequence"}
}

#[Swag.Inline]
private func writeSequence(result: *Array!{u8}, literals: [..] const u8, distance, matchLength: u64)
{
    // The first extension byte covers lengths 15 through 269.
    let literalExtra = (literals.count + 240) / 255
    let matchExtra   = (matchLength + 240) / 255
    let size         = 1 + literalExtra + literals.count + (distance ? 2 + matchExtra : 0)
    let start        = result.count
    #[Swag.Trusted("The lines below write the token, the literals, the distance and the two extensions, which are all the bytes")]
    {
        discard result.emplaceSlice(size)
    }

    let output = result.toSlice()[start until]
    output[0] = cast(u8, (Math.min(literals.count, 15_u64) << 4) | Math.min(matchLength, 15_u64))
    if literalExtra
    {
        writeLengthExtension(output[1 until 1 + literalExtra], literals.count)
    }

    let matchStart = 1 + literalExtra + literals.count
    if literals.count
    {
        Slice.copy(output[1 + literalExtra until matchStart], literals)
    }

    // A zero distance marks the final, literal-only sequence.
    if distance
    {
        output[matchStart]     = Math.byteAt(distance, 0)
        output[matchStart + 1] = Math.byteAt(distance, 1)
        if matchExtra
        {
            writeLengthExtension(output[matchStart + 2 until], matchLength)
        }
    }
}

// Fills `output` with the extension bytes of `length`.
private func writeLengthExtension(output: [..] u8, length: u64)
{
    let full = output.count - 1
    Slice.fill(output[until full], 255_u8)
    output[full] = cast(u8, length - 15 - full * 255)
}

#[Swag.Inline]
private func readExtendedLength(buffer: [..] const u8, offset: *u64)->u64 fail
{
    var length = 15_u64
    while deref offset < buffer.count
    {
        let extra = buffer[deref offset]
        deref offset += 1
        if length > Swag.U64.Max - extra
        {
            fail InvalidFormatError{"LZ4 length overflows 64 bits"}
        }

        length += extra
        if extra < 255
        {
            return length
        }
    }

    fail InvalidFormatError{"LZ4 block ends inside a length extension"}
}
