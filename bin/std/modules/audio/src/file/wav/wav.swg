//! Format: RIFF/WAVE sound-file decoder.
//! Supported: PCM8/16/24/32, IEEE Float32/64, and G.711 A-law and mu-law in classic and extensible headers. Microsoft and IMA ADPCM blocks are indexed as packets. The fixed descriptive Broadcast Wave fields are read on request.
//! Not supported: Other compressed WAVE codecs, RF64/WAVE64, big-endian RIFX, and multiple data segments.
//! Role: This file owns RIFF chunk traversal, WAVE format validation, metadata, and SoundFile construction.
//
#global namespace Wav

using Core, Core.Errors

struct ChunkHeader
{
    chunkID:   ChunkID
    chunkSize: u32
}

#static if Core.BIG_ENDIAN
{
    #[Swag.ConstExpr]
    func SND_WAV_FOURCC_MARKER(a, b, c, d: u32) => ((a << 24) | (b << 16) | (c << 8) | d)
}
else
{
    #[Swag.ConstExpr]
    func SND_WAV_FOURCC_MARKER(a, b, c, d: u32) => (a | (b << 8) | (c << 16) | (d << 24))
}

enum ChunkID: u32
{
    SND_WAV_FOURCC_RIFF = SND_WAV_FOURCC_MARKER('R'_u32, 'I'_u32, 'F'_u32, 'F'_u32)
    SND_WAV_FOURCC_RIFX = SND_WAV_FOURCC_MARKER('R'_u32, 'I'_u32, 'F'_u32, 'X'_u32)
    SND_WAV_FOURCC_WAVE = SND_WAV_FOURCC_MARKER('W'_u32, 'A'_u32, 'V'_u32, 'E'_u32)
    SND_WAV_FOURCC_fmt  = SND_WAV_FOURCC_MARKER('f'_u32, 'm'_u32, 't'_u32, ' '_u32)
    SND_WAV_FOURCC_data = SND_WAV_FOURCC_MARKER('d'_u32, 'a'_u32, 't'_u32, 'a'_u32)
    SND_WAV_FOURCC_fact = SND_WAV_FOURCC_MARKER('f'_u32, 'a'_u32, 'c'_u32, 't'_u32)
    SND_WAV_FOURCC_PEAK = SND_WAV_FOURCC_MARKER('P'_u32, 'E'_u32, 'A'_u32, 'K'_u32)
    SND_WAV_FOURCC_cue  = SND_WAV_FOURCC_MARKER('c'_u32, 'u'_u32, 'e'_u32, ' '_u32)
    SND_WAV_FOURCC_LIST = SND_WAV_FOURCC_MARKER('L'_u32, 'I'_u32, 'S'_u32, 'T'_u32)
    SND_WAV_FOURCC_slnt = SND_WAV_FOURCC_MARKER('s'_u32, 'l'_u32, 'n'_u32, 't'_u32)
    SND_WAV_FOURCC_wavl = SND_WAV_FOURCC_MARKER('w'_u32, 'a'_u32, 'v'_u32, 'l'_u32)
    SND_WAV_FOURCC_INFO = SND_WAV_FOURCC_MARKER('I'_u32, 'N'_u32, 'F'_u32, 'O'_u32)
    SND_WAV_FOURCC_plst = SND_WAV_FOURCC_MARKER('p'_u32, 'l'_u32, 's'_u32, 't'_u32)
    SND_WAV_FOURCC_adtl = SND_WAV_FOURCC_MARKER('a'_u32, 'd'_u32, 't'_u32, 'l'_u32)
    SND_WAV_FOURCC_labl = SND_WAV_FOURCC_MARKER('l'_u32, 'a'_u32, 'b'_u32, 'l'_u32)
    SND_WAV_FOURCC_ltxt = SND_WAV_FOURCC_MARKER('l'_u32, 't'_u32, 'x'_u32, 't'_u32)
    SND_WAV_FOURCC_note = SND_WAV_FOURCC_MARKER('n'_u32, 'o'_u32, 't'_u32, 'e'_u32)
    SND_WAV_FOURCC_smpl = SND_WAV_FOURCC_MARKER('s'_u32, 'm'_u32, 'p'_u32, 'l'_u32)
    SND_WAV_FOURCC_bext = SND_WAV_FOURCC_MARKER('b'_u32, 'e'_u32, 'x'_u32, 't'_u32)
    SND_WAV_FOURCC_levl = SND_WAV_FOURCC_MARKER('l'_u32, 'e'_u32, 'v'_u32, 'l'_u32)
    SND_WAV_FOURCC_MEXT = SND_WAV_FOURCC_MARKER('M'_u32, 'E'_u32, 'X'_u32, 'T'_u32)
    SND_WAV_FOURCC_DISP = SND_WAV_FOURCC_MARKER('D'_u32, 'I'_u32, 'S'_u32, 'P'_u32)
    SND_WAV_FOURCC_acid = SND_WAV_FOURCC_MARKER('a'_u32, 'c'_u32, 'i'_u32, 'd'_u32)
    SND_WAV_FOURCC_strc = SND_WAV_FOURCC_MARKER('s'_u32, 't'_u32, 'r'_u32, 'c'_u32)
    SND_WAV_FOURCC_PAD  = SND_WAV_FOURCC_MARKER('P'_u32, 'A'_u32, 'D'_u32, ' '_u32)
    SND_WAV_FOURCC_afsp = SND_WAV_FOURCC_MARKER('a'_u32, 'f'_u32, 's'_u32, 'p'_u32)
    SND_WAV_FOURCC_clm  = SND_WAV_FOURCC_MARKER('c'_u32, 'l'_u32, 'm'_u32, ' '_u32)
    SND_WAV_FOURCC_elmo = SND_WAV_FOURCC_MARKER('e'_u32, 'l'_u32, 'm'_u32, 'o'_u32)
    SND_WAV_FOURCC_ISFT = SND_WAV_FOURCC_MARKER('I'_u32, 'S'_u32, 'F'_u32, 'T'_u32)
    SND_WAV_FOURCC_ICRD = SND_WAV_FOURCC_MARKER('I'_u32, 'C'_u32, 'R'_u32, 'D'_u32)
    SND_WAV_FOURCC_ICOP = SND_WAV_FOURCC_MARKER('I'_u32, 'C'_u32, 'O'_u32, 'P'_u32)
    SND_WAV_FOURCC_IARL = SND_WAV_FOURCC_MARKER('I'_u32, 'A'_u32, 'R'_u32, 'L'_u32)
    SND_WAV_FOURCC_IART = SND_WAV_FOURCC_MARKER('I'_u32, 'A'_u32, 'R'_u32, 'T'_u32)
    SND_WAV_FOURCC_INAM = SND_WAV_FOURCC_MARKER('I'_u32, 'N'_u32, 'A'_u32, 'M'_u32)
    SND_WAV_FOURCC_IENG = SND_WAV_FOURCC_MARKER('I'_u32, 'E'_u32, 'N'_u32, 'G'_u32)
    SND_WAV_FOURCC_IPRD = SND_WAV_FOURCC_MARKER('I'_u32, 'P'_u32, 'R'_u32, 'D'_u32)
    SND_WAV_FOURCC_ISRC = SND_WAV_FOURCC_MARKER('I'_u32, 'S'_u32, 'R'_u32, 'C'_u32)
    SND_WAV_FOURCC_ISBJ = SND_WAV_FOURCC_MARKER('I'_u32, 'S'_u32, 'B'_u32, 'J'_u32)
    SND_WAV_FOURCC_ICMT = SND_WAV_FOURCC_MARKER('I'_u32, 'C'_u32, 'M'_u32, 'T'_u32)
}

const WAVE_FORMAT_UNKNOWN    = 0x0000     /* Microsoft Corporation */
const WAVE_FORMAT_PCM        = 0x0001     /* Microsoft Corporation */
const WAVE_FORMAT_ADPCM      = 0x0002     /* Microsoft Corporation */
const WAVE_FORMAT_IEEE_FLOAT = 0x0003     /* Microsoft Corporation */
const WAVE_FORMAT_ALAW       = 0x0006     /* G.711 A-law */
const WAVE_FORMAT_MULAW      = 0x0007     /* G.711 mu-law */
const WAVE_FORMAT_IMA_ADPCM  = 0x0011     /* Intel Corporation */
const WAVE_FORMAT_EXTENSIBLE = 0xFFFE     /* Microsoft */

// Packed UUID representation used by the WAVE extensible header.
#[Swag.Pack(1)]
struct SubformatUuid
{
    data1: u32
    data2: u16
    data3: u16
    data4: [8] u8
}

#assert(#sizeof(SubformatUuid) == 16)

const SubformatPcm       = SubformatUuid{0x00000001, 0x0000, 0x0010, [0x80, 0x00, 0x00, 0xAA, 0x00, 0x38, 0x9B, 0x71]}
const SubformatAdpcm     = SubformatUuid{0x00000002, 0x0000, 0x0010, [0x80, 0x00, 0x00, 0xAA, 0x00, 0x38, 0x9B, 0x71]}
const SubformatIeeeFloat = SubformatUuid{0x00000003, 0x0000, 0x0010, [0x80, 0x00, 0x00, 0xAA, 0x00, 0x38, 0x9B, 0x71]}
const SubformatALaw      = SubformatUuid{0x00000006, 0x0000, 0x0010, [0x80, 0x00, 0x00, 0xAA, 0x00, 0x38, 0x9B, 0x71]}
const SubformatMuLaw     = SubformatUuid{0x00000007, 0x0000, 0x0010, [0x80, 0x00, 0x00, 0xAA, 0x00, 0x38, 0x9B, 0x71]}
const SubformatImaAdpcm  = SubformatUuid{0x00000011, 0x0000, 0x0010, [0x80, 0x00, 0x00, 0xAA, 0x00, 0x38, 0x9B, 0x71]}

func copySubformat(destination: *void, source: SubformatUuid)
{
    Memory.copy(destination, ref source, #sizeof(source))
}

// Offsets of the fields inside a `fmt ` chunk, and the sizes at which each family of fields is present.
private const FormatBaseSize       = 14_u64     // WAVEFORMAT: tag, channels, rate, average bytes, block alignment.
private const FormatBitsSize       = 16_u64     // PCMWAVEFORMAT adds the bits per sample.
private const FormatExtraSize      = 18_u64     // WAVEFORMATEX adds the size of what follows.
private const FormatExtensibleSize = 40_u64     // WAVEFORMATEXTENSIBLE adds valid bits, the speaker mask, and the subformat.

// A `fmt ` chunk larger than this is not one; the extensible form is forty bytes and a Microsoft
// ADPCM coefficient table adds a few dozen more.
private const MaxFormatChunk = 4096_u64

// The size a writer that cannot seek back leaves in the headers: the chunk runs to the end of the file.
private const UnknownSize = Swag.U32.Max

// What the `fmt ` chunk declares, kept apart from the sound so a compressed format can build its
// packet index from it before any [[Audio.SoundFile]] exists.
private struct Format
{
    channels:      u32
    sampleRate:    u32
    blockAlign:    u32
    bitsPerSample: u32
    validBits:     u16
    speakerMask:   u32
    encoding:      SoundFileEncoding
    hasBitsField:  bool           // The chunk states the bits per sample rather than implying them.
    hasExtensible: bool           // The chunk carries the valid bits, the speaker mask, and a subformat.
    extra:         Array!{u8}     // Format-specific bytes after the subformat, or after `cbSize` in a classic chunk.
}

private func readU16(bytes: [..] const u8, offset: u64)->u32
{
    let low  = bytes[offset]
    let high = bytes[offset + 1]
    return Math.make16(high, low)
}

private func readU32(bytes: [..] const u8, offset: u64)->u32
{
    let low  = cast(u16, readU16(bytes, offset))
    let high = cast(u16, readU16(bytes, offset + 2))
    return Math.make32(high, low)
}

// Reads the FourCC in its native byte representation and the RIFF size as little-endian.
internal func decodeChunkHeader(bytes: [..] const u8)->ChunkHeader fail
{
    if bytes.count < 8
    {
        fail InvalidFormatError{"truncated RIFF chunk header"}
    }

    var result: #returntype
    Memory.copy(ref result.chunkID, bytes.buffer, 4)
    result.chunkSize = readU32(bytes, 4)
    return result
}

internal func matchesFileHeader(bytes: [..] const u8)->bool
{
    if bytes.count < 12
    {
        return false
    }

    let header = catch decodeChunkHeader(bytes) { return false }
    return header.chunkID == .SND_WAV_FOURCC_RIFF and
           header.chunkSize >= 4 and
           bytes[8 until 12] == cast([..] const u8, "WAVE")
}

// RIFF's fact sample-frame count is little-endian on every host.
internal func decodeFactFrameCount(bytes: [..] const u8)->u32 fail
{
    if bytes.count < 4
    {
        fail InvalidFormatError{"truncated WAVE fact sample count"}
    }

    return readU32(bytes, 0)
}

private func encodingOf(tag, bitsPerSample: u32)->SoundFileEncoding fail
{
    switch tag
    {
    case WAVE_FORMAT_PCM:
        switch bitsPerSample
        {
        case 8:  return .Pcm8
        case 16: return .Pcm16
        case 24: return .Pcm24
        case 32: return .Pcm32
        default: fail UnsupportedFormatError{"unsupported pcm bitPerSample"}
        }

    case WAVE_FORMAT_IEEE_FLOAT:
        switch bitsPerSample
        {
        case 32: return .Float32
        case 64: return .Float64
        default: fail UnsupportedFormatError{"unsupported float bitPerSample"}
        }

    case WAVE_FORMAT_ALAW, WAVE_FORMAT_MULAW:
        if bitsPerSample != 8
        {
            fail UnsupportedFormatError{"WAV G.711 requires eight bits per sample"}
        }

        return tag == WAVE_FORMAT_ALAW ? .ALaw : .MuLaw

    case WAVE_FORMAT_ADPCM:
        if bitsPerSample != 4
        {
            fail UnsupportedFormatError{"WAV Microsoft ADPCM is only supported at four bits a sample"}
        }

        return .AdpcmMs

    case WAVE_FORMAT_IMA_ADPCM:
        if bitsPerSample != 4
        {
            fail UnsupportedFormatError{"WAV IMA ADPCM is only supported at four bits a sample"}
        }

        return .AdpcmIma

    default:
        fail UnsupportedFormatError{"unsupported wav format"}
    }
}

// Returns the classic format tag an extensible subformat stands for.
private func subformatTag(subformat: [..] const u8)->u32 fail
{
    if Memory.bytesEqual(cast(*const SubformatUuid, subformat.buffer), SubformatPcm)
    {
        return WAVE_FORMAT_PCM
    }

    if Memory.bytesEqual(cast(*const SubformatUuid, subformat.buffer), SubformatIeeeFloat)
    {
        return WAVE_FORMAT_IEEE_FLOAT
    }

    if Memory.bytesEqual(cast(*const SubformatUuid, subformat.buffer), SubformatAdpcm)
    {
        return WAVE_FORMAT_ADPCM
    }

    if Memory.bytesEqual(cast(*const SubformatUuid, subformat.buffer), SubformatALaw)
    {
        return WAVE_FORMAT_ALAW
    }

    if Memory.bytesEqual(cast(*const SubformatUuid, subformat.buffer), SubformatMuLaw)
    {
        return WAVE_FORMAT_MULAW
    }

    if Memory.bytesEqual(cast(*const SubformatUuid, subformat.buffer), SubformatImaAdpcm)
    {
        return WAVE_FORMAT_IMA_ADPCM
    }

    fail UnsupportedFormatError{"unsupported wav format"}
}

// Reads what a `fmt ` chunk declares.
private func parseFormat(bytes: [..] const u8)->Format fail
{
    let size = bytes.count
    if size < FormatBaseSize
    {
        fail InvalidFormatError{"invalid wav"}
    }

    var result: #returntype
    let tag = readU16(bytes, 0)
    result.channels   = readU16(bytes, 2)
    result.sampleRate = readU32(bytes, 4)
    result.blockAlign = readU16(bytes, 12)
    if not result.channels
    {
        fail InvalidFormatError{"WAV channel count must be greater than zero"}
    }

    if not result.sampleRate
    {
        fail InvalidFormatError{"WAV sample rate must be greater than zero"}
    }

    // The oldest chunks state no sample width; the byte rate implies it.
    // Players ignore that rate otherwise, and some writers state a wrong one.
    if size >= FormatBitsSize
    {
        result.bitsPerSample = readU16(bytes, 14)
        result.hasBitsField  = true
    }
    else
    {
        let frameByteRate = cast(u64, result.channels) * cast(u64, result.sampleRate)
        let inferredBits  = cast(u64, readU32(bytes, 8)) * 8 / frameByteRate
        if inferredBits > Swag.U32.Max
        {
            fail InvalidFormatError{"WAV inferred sample width exceeds the supported range"}
        }

        result.bitsPerSample = cast(u32, inferredBits)
    }

    var extraStart = FormatExtraSize
    var extraEnd   = FormatExtraSize
    if size >= FormatExtraSize
    {
        let extraSize = readU16(bytes, 16)
        if extraSize > size - FormatExtraSize
        {
            fail InvalidFormatError{"invalid wav"}
        }

        extraEnd = FormatExtraSize + extraSize
    }

    var classicTag = tag
    if tag == WAVE_FORMAT_EXTENSIBLE
    {
        if size < FormatExtensibleSize or extraEnd < FormatExtensibleSize
        {
            fail InvalidFormatError{"invalid wav"}
        }

        result.validBits     = cast(u16, readU16(bytes, 18))
        result.speakerMask   = readU32(bytes, 20)
        result.hasExtensible = true
        classicTag           = try subformatTag(bytes[24 until 40])
        extraStart           = FormatExtensibleSize
    }

    result.encoding = try encodingOf(classicTag, result.bitsPerSample)
    switch result.encoding
    {
    case .Pcm8, .Pcm16, .Pcm24, .Pcm32, .Float32, .Float64, .ALaw, .MuLaw:
        if result.hasExtensible and result.validBits > result.bitsPerSample
        {
            fail InvalidFormatError{"WAV valid sample width exceeds its container width"}
        }

        let bytesPerSample = result.bitsPerSample / 8
        let expectedAlign  = result.channels * bytesPerSample
        if expectedAlign > Swag.U16.Max or result.blockAlign != expectedAlign
        {
            fail InvalidFormatError{"WAV frame alignment is inconsistent"}
        }

    default:
        break
    }

    if extraEnd > extraStart
    {
        result.extra.add(bytes[extraStart until extraEnd])
    }

    return result
}

// Where the audio and its declared length were found while walking the chunks.
private struct Layout
{
    format:     Format
    dataOffset: u64
    dataSize:   u64      // Bytes of the `data` chunk that are in the file.
    isCut:      bool     // The file ends inside the `data` chunk.
    factFrames: u64      // Sample frames the `fact` chunk states, or zero without one.
    hasData:    bool
    bextOffset: u64
    bextSize:   u32
}

// Walks the RIFF chunks and validates the complete container.
//
// Multiple `data` chunks are rejected instead of silently truncating the sound at the first
// segment. The caller owns a newly opened stream positioned at the start of the file.
//
// The size a chunk states is checked against the file rather than against the RIFF size, which
// writers leave wrong when a recording is interrupted or when they do not count every chunk. What
// is cut after the sound has no effect on it.
private func readLayout(stream: *File.FileStream)->Layout fail
{
    enum Stage
    {
        FindRiff
        FindFmt
        FindData
    }

    var result: #returntype
    var stage:  Stage = FindRiff
    let fileBytes     = try stream.size()
    var riffEnd       = fileBytes
    var nextOffset    = 0_u64
    var streamOffset  = 0_u64

    for
    {
        // Offset arithmetic handles padding and skipped payloads without querying the file cursor.
        if result.hasData and (nextOffset >= riffEnd or fileBytes - nextOffset < #sizeof(ChunkHeader))
        {
            return result
        }

        if fileBytes - nextOffset < #sizeof(ChunkHeader)
        {
            fail InvalidFormatError{"invalid wav"}
        }

        if nextOffset != streamOffset
        {
            try stream.seek(.Begin, nextOffset)
        }

        var rawHeader: [8] u8
        if not (try stream.readExact(rawHeader))
        {
            fail InvalidFormatError{"invalid wav"}
        }

        let header        = try decodeChunkHeader(rawHeader)
        let payloadOffset = nextOffset + rawHeader.count
        streamOffset = payloadOffset
        if stage == .FindRiff and header.chunkID == .SND_WAV_FOURCC_RIFF
        {
            if header.chunkSize < 4
            {
                fail InvalidFormatError{"invalid riff chunk"}
            }

            var fileType: ChunkID
            if not (try stream.readValue(ref fileType))
            {
                fail InvalidFormatError{"invalid riff chunk"}
            }

            if fileType != .SND_WAV_FOURCC_WAVE
            {
                fail InvalidFormatError{"not a wav"}
            }

            riffEnd      = payloadOffset + Math.min(cast(u64, header.chunkSize), fileBytes - payloadOffset)
            streamOffset += #sizeof(fileType)
            nextOffset   = streamOffset
            stage        = .FindFmt
            continue
        }

        // An odd-sized chunk has one padding byte within the RIFF boundary.
        let available  = fileBytes - payloadOffset
        let paddedSize = cast(u64, header.chunkSize) + (header.chunkSize & 1)
        if header.chunkSize > available
        {
            if result.hasData
            {
                return result
            }

            if stage != .FindData or header.chunkID != .SND_WAV_FOURCC_data
            {
                fail InvalidFormatError{"invalid wav"}
            }
        }

        nextOffset = payloadOffset + Math.min(paddedSize, available)
        switch header.chunkID
        {
        case .SND_WAV_FOURCC_fmt:
            if stage == .FindFmt
            {
                if header.chunkSize > MaxFormatChunk
                {
                    fail InvalidFormatError{"invalid wav"}
                }

                var bytes: Array!{u8}
                bytes.resize(header.chunkSize)
                if not (try stream.readExact(bytes.toSlice()))
                {
                    fail InvalidFormatError{"invalid wav"}
                }

                result.format = try parseFormat(bytes.toSlice())
                streamOffset  += header.chunkSize
                stage         = .FindData
            }

        case .SND_WAV_FOURCC_fact:
            if header.chunkSize >= 4
            {
                var rawFrameCount: [4] u8
                if not (try stream.readExact(rawFrameCount))
                {
                    fail InvalidFormatError{"invalid wav"}
                }

                result.factFrames = try decodeFactFrameCount(rawFrameCount)
                streamOffset      += rawFrameCount.count
            }

        case .SND_WAV_FOURCC_bext:
            if result.bextOffset
            {
                // The metadata belongs to one broadcast extension. Audio remains playable.
                result.bextSize = 0
            }
            else
            {
                result.bextOffset = payloadOffset
                result.bextSize   = header.chunkSize
            }

        case .SND_WAV_FOURCC_data:
            if stage == .FindData
            {
                if result.hasData
                {
                    fail InvalidFormatError{"multiple WAVE data chunks are not supported"}
                }

                result.hasData    = true
                result.dataOffset = payloadOffset
                result.dataSize   = Math.min(cast(u64, header.chunkSize), available)
                if header.chunkSize == UnknownSize
                {
                    result.dataSize -= result.dataSize % Math.max(result.format.blockAlign, 1)
                }
                else
                {
                    result.isCut = header.chunkSize > available
                }
            }

        default:
            break
        }
    }
}

// The common descriptive fields of the Broadcast Wave `bext` chunk.
public struct BroadcastMetadata
{
    public
    {
        present:             bool       // A single complete broadcast extension was read.
        description:         String     // Description text stored in the 256-byte field.
        originator:          String     // Organization, person or software named in the file.
        originatorReference: String     // Reference string assigned by the originator.
        originationDate:     String     // File's original date spelling, usually YYYY-MM-DD.
        originationTime:     String     // File's original 24-hour time spelling.
        timeReference:       u64        // First sample's sample-frame count since midnight at the file's rate.
        version:             u16        // Broadcast extension revision.
    }
}

func readBroadcastMetadata(stream: *File.FileStream)->BroadcastMetadata fail
{
    func readText(bytes: [..] const u8)->String
    {
        var length = 0_u64
        for byte in bytes
        {
            if not byte
            {
                break
            }

            if (byte < 32 and byte != 9 and byte != 10 and byte != 13) or byte > 126
            {
                return {}
            }

            length += 1
        }

        return String.from(cast(string, bytes[until length]))
    }

    try stream.seek(.Begin, 0)
    let layout = try readLayout(stream)
    const FixedSize = 602_u64
    if layout.bextSize < FixedSize
    {
        return {}
    }

    var bytes: [FixedSize] u8
    if not (try stream.readExactAt(layout.bextOffset, bytes))
    {
        return {}
    }

    return {
        present: true,
        description: readText(bytes[until 256]),
        originator: readText(bytes[256 until 288]),
        originatorReference: readText(bytes[288 until 320]),
        originationDate: readText(bytes[320 until 330]),
        originationTime: readText(bytes[330 until 338]),
        timeReference: Math.make64(readU32(bytes, 342), readU32(bytes, 338)),
        version: cast(u16, readU16(bytes, 346))}
}

// Indexes the blocks of an ADPCM `data` chunk as a streamed packet sound.
//
// Every block decodes to what its bytes hold, the final one included, so the duration counts
// every sample the blocks reconstruct, as FFmpeg reports it; a `fact` chunk stating fewer
// frames is accepted, one stating more is not.
private func openAdpcm(path: string, layout: *const Layout)->SoundFile fail
{
    let format = ref layout.format
    if not format.blockAlign
    {
        fail InvalidFormatError{"WAV ADPCM block alignment is zero"}
    }

    if format.channels > 2
    {
        fail UnsupportedFormatError{"WAV ADPCM is only supported with one or two channels"}
    }

    var packets: Array!{SoundPacket}
    var totalFrames = 0_u64
    var dataOffset  = 0_u64
    while dataOffset < layout.dataSize
    {
        let blockBytes = Math.min(cast(u64, format.blockAlign), layout.dataSize - dataOffset)
        if layout.isCut and blockBytes < format.blockAlign
        {
            break
        }

        let blockFrames = Adpcm.blockFrameCount(format.encoding, format.channels, blockBytes)
        if not blockFrames
        {
            fail InvalidFormatError{"WAV ADPCM block is shorter than its header"}
        }

        packets.add(SoundPacket{layout.dataOffset + dataOffset, cast(u32, blockBytes), cast(u32, blockFrames)})
        totalFrames += blockFrames
        dataOffset  += blockBytes
    }

    if not packets.count
    {
        fail InvalidFormatError{"WAV ADPCM data holds no complete block"}
    }

    if layout.factFrames > totalFrames and not layout.isCut
    {
        fail InvalidFormatError{"WAV fact chunk declares more sample frames than the blocks decode to"}
    }

    var result = try SoundFile.openPacketStream(path,
                                                format.encoding,
                                                format.sampleRate,
                                                format.channels,
                                                totalFrames,
                                                packets.toSlice(),
                                                format.extra.toSlice(),
                                                {speakerMask: format.speakerMask})
    result.incomplete = layout.isCut
    return result
}

// Opens a RIFF/WAVE file.
//
// Fixed-width samples are kept in memory when `preloadData` is set and streamed from `path`
// otherwise. ADPCM blocks are indexed as packets and always decoded on demand.
internal func openFile(path: string, preloadData: bool)->SoundFile fail
{
    var stream = try File.openRead(path)
    let layout = try readLayout(ref stream)
    let format = ref layout.format
    if format.encoding == .AdpcmMs or format.encoding == .AdpcmIma
    {
        stream.close()
        return try openAdpcm(path, ref layout)
    }

    let bytesPerSample = format.bitsPerSample / 8
    if not bytesPerSample
    {
        fail InvalidFormatError{"invalid wav"}
    }

    let bytesPerFrame = cast(u64, format.blockAlign)
    let frameCount    = bytesPerFrame ? layout.dataSize / bytesPerFrame : 0
    let dataSize      = frameCount * bytesPerFrame
    if not bytesPerFrame or (dataSize != layout.dataSize and not layout.isCut)
    {
        fail InvalidFormatError{"WAV audio data is not aligned to sample frames"}
    }

    if layout.isCut and not frameCount
    {
        fail InvalidFormatError{"WAV file ends before its first sample frame"}
    }

    with var result: #returntype
    {
        .path               = path
        .encoding           = format.encoding
        .sampleRate         = format.sampleRate
        .channelCount       = format.channels
        .bitsPerSample      = format.bitsPerSample
        .validBitsPerSample = format.validBits
        .waveSpeakerMask    = format.speakerMask
        .availableFields    = .Format | .SampleRate | .ChannelCount
    }

    if format.hasBitsField
    {
        result.availableFields |= .BitsPerSample
    }

    if format.hasExtensible
    {
        result.availableFields |= .SpeakerMask | .ValidBitsPerSample
    }

    result.availableFields |= .Data | .FrameCount | .Duration
    result.dataOffset      = layout.dataOffset
    result.dataSize        = dataSize
    result.frameCount      = frameCount
    result.incomplete      = layout.isCut
    result.durationSeconds = cast(f32, (result.frameCount / cast(f64, format.sampleRate)))
    if preloadData
    {
        result.data.reserve(dataSize)
        let payload = Swag.makeSlice(result.data.storage(), dataSize)
        if not (try stream.readExactAt(layout.dataOffset, payload))
        {
            fail InvalidFormatError{"WAV audio data is truncated"}
        }

        result.data.count = dataSize
    }

    return result
}
