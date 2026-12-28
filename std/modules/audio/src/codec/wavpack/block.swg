//! Format: WavPack 4 and 5 blocks.
//! Supported: Block headers, whole or without the fields a Matroska block states itself, and their metadata chunks.
//! Not supported: Files older than version 4, which have no blocks.
//! Role: This file splits a WavPack packet into blocks and a block into chunks, for the file reader and the decoder.
//
#global #[Swag.StrictSafety]
#global namespace WavPack
#global internal

using Core, Core.Errors

const BlockHeaderBytes = 32_u64

const FlagBytesStored   = 0x3_u32     // Bytes of a stored sample, less one.
const FlagMono          = 0x4_u32
const FlagHybrid        = 0x8_u32
const FlagJointStereo   = 0x10_u32
const FlagFloat         = 0x80_u32
const FlagInt32         = 0x100_u32
const FlagHybridBitrate = 0x200_u32
const FlagHybridBalance = 0x400_u32
const FlagInitialBlock  = 0x800_u32
const FlagFinalBlock    = 0x1000_u32
const FlagFalseStereo   = 0x4000_0000_u32
const FlagDsd           = 0x8000_0000_u32
const ShiftPosition     = 13_u32
const RatePosition      = 23_u32

const ChunkDecorrelationTerms   = 0x02_u8
const ChunkDecorrelationWeights = 0x03_u8
const ChunkDecorrelationSamples = 0x04_u8
const ChunkEntropy              = 0x05_u8
const ChunkHybridProfile        = 0x06_u8
const ChunkFloatInfo            = 0x08_u8
const ChunkInt32Info            = 0x09_u8
const ChunkBitstream            = 0x0A_u8
const ChunkExtension            = 0x0C_u8
const ChunkChannelInfo          = 0x0D_u8
const ChunkSampleRate           = 0x27_u8

// A block states up to 131072 sample frames.
private const MaxBlockFrames = 131_072_u32

struct BlockHeader
{
    byteSize:   u64     // Whole block, header included.
    version:    u32
    totalLow:   u32     // Sample frames of the file, or all ones when the writer could not tell.
    totalHigh:  u32
    frameIndex: u64     // Position of the first sample frame of the block in the file.
    frames:     u32
    flags:      u32
    crc:        u32
}

impl BlockHeader
{
    // Whether the coded samples are those of one channel, which false stereo plays on both.
    mtd const codesOneChannel()->bool => (.flags & (FlagMono | FlagFalseStereo)) != 0

    // Channels the block plays.
    mtd const channels()->u32 => (.flags & FlagMono) != 0 ? 1 : 2

    mtd const check() fail
    {
        if .version < 0x402 or .version > 0x410
        {
            fail UnsupportedFormatError{"WavPack block needs another decoder version"}
        }

        if .frames > MaxBlockFrames
        {
            fail InvalidFormatError{"WavPack block states too many sample frames"}
        }
    }
}

private func readWord(bytes: [..] const u8, index: u64)->u32 => Math.make32(bytes[index * 4 + 3], bytes[index * 4 + 2], bytes[index * 4 + 1], bytes[index * 4])

func hasBlockSignature(bytes: [..] const u8)->bool => bytes.count >= 4 and bytes[until 4] == cast([..] const u8, "wvpk")

func readBlockHeader(bytes: [..] const u8)->BlockHeader fail
{
    if bytes.count < BlockHeaderBytes
    {
        fail InvalidFormatError{"WavPack block header is truncated"}
    }

    if not hasBlockSignature(bytes)
    {
        fail InvalidFormatError{"WavPack block has no signature"}
    }

    var result: #returntype
    result.byteSize   = cast(u64, readWord(bytes, 1)) + 8
    result.version    = readWord(bytes, 2) & 0xFFFF
    result.totalHigh  = bytes[11]
    result.totalLow   = readWord(bytes, 3)
    result.frameIndex = cast(u64, readWord(bytes, 4)) | (cast(u64, bytes[10]) << 32)
    result.frames     = readWord(bytes, 5)
    result.flags      = readWord(bytes, 6)
    result.crc        = readWord(bytes, 7)
    if result.byteSize < BlockHeaderBytes
    {
        fail InvalidFormatError{"WavPack block is shorter than its header"}
    }

    try result.check()
    return result
}

struct Block
{
    header: BlockHeader
    chunks: [..] const u8 = []
}

// Takes the blocks of one packet, one or two channels each, from `rest`.
//
// `strippedVersion` is that of a Matroska track, whose blocks leave out what the container states: only
// the count of sample frames, the flags and the checksum remain, with the size of the chunks behind them
// when the packet holds several blocks. It is zero for a WavPack file.
func takeBlock(rest: *[..] const u8, strippedVersion: u32, isFirst: bool)->Block fail
{
    let bytes = deref rest
    var result: #returntype
    if not strippedVersion
    {
        result.header = try readBlockHeader(bytes)
        if result.header.byteSize > bytes.count
        {
            fail InvalidFormatError{"WavPack block is truncated"}
        }

        result.chunks = bytes[BlockHeaderBytes until result.header.byteSize]
        deref rest    = bytes[result.header.byteSize until bytes.count]
        return result
    }

    // The count of sample frames is stated once for the packet.
    let counted = isFirst ? 1_u64 : 0
    let small   = (counted + 2) * 4
    if bytes.count < small
    {
        fail InvalidFormatError{"WavPack packet header is truncated"}
    }

    result.header.version = strippedVersion
    result.header.frames  = isFirst ? readWord(bytes, 0) : 0
    result.header.flags   = readWord(bytes, counted)
    result.header.crc     = readWord(bytes, counted + 1)
    try result.header.check()

    const Alone = FlagInitialBlock | FlagFinalBlock
    var start = small
    var size  = bytes.count - small
    if (result.header.flags & Alone) != Alone
    {
        if size < 4
        {
            fail InvalidFormatError{"WavPack packet header is truncated"}
        }

        start += 4
        size  = readWord(bytes, counted + 2)
        if size > bytes.count - start
        {
            fail InvalidFormatError{"WavPack block is truncated"}
        }
    }

    result.chunks = bytes[start until start + size]
    deref rest    = bytes[start + size until bytes.count]
    return result
}

struct Chunk
{
    id:   u8
    data: [..] const u8 = []
}

// Takes the next metadata chunk of a block from `rest`.
func takeChunk(rest: *[..] const u8)->Chunk fail
{
    const OddSize   = 0x40_u8
    const LargeSize = 0x80_u8
    let bytes      = deref rest
    let headerSize = bytes.count and (bytes[0] & LargeSize) != 0 ? 4_u64 : 2
    if bytes.count < headerSize
    {
        fail InvalidFormatError{"WavPack chunk header is truncated"}
    }

    // Sizes count pairs of bytes, and a flag tells that the last byte is padding.
    var size = cast(u64, bytes[1])
    if headerSize == 4
    {
        size |= (cast(u64, bytes[2]) << 8) | (cast(u64, bytes[3]) << 16)
    }

    size *= 2
    let padding = (bytes[0] & OddSize) != 0 ? 1_u64 : 0
    if size > bytes.count - headerSize or padding > size
    {
        fail InvalidFormatError{"WavPack chunk is truncated"}
    }

    deref rest = bytes[headerSize + size until bytes.count]
    return Chunk{bytes[0] & 0x3F, bytes[headerSize until headerSize + size - padding]}
}

// Returns the version a Matroska track states for its blocks, or zero.
func configVersion(config: [..] const u8)->u32 => config.count >= 2 ? cast(u32, config[0]) | (cast(u32, config[1]) << 8) : 0

// Returns the number of sample frames a packet decodes to. See [[Audio.WavPack.takeBlock]].
func packetFrameCount(strippedVersion: u32, packet: [..] const u8)->u32 fail
{
    var rest = packet
    return (try takeBlock(ref rest, strippedVersion, true)).header.frames
}

// Returns the width of the samples of a stream, which the header of each block states.
func sampleBits(config: [..] const u8, source: *ByteSource, packets: [..] const SoundPacket)->u32 fail
    where ends source.window
{
    for packet in packets where packet.byteSize
    {
        var bytes: [BlockHeaderBytes] u8
        let start = bytes[until Math.min(cast(u64, packet.byteSize), BlockHeaderBytes)]
        try source.seek(packet.sourceOffset)
        try source.readExact(start)

        // A Matroska block starts with the count of its sample frames, and the flags follow.
        let isStripped = configVersion(config) != 0
        if start.count < (isStripped ? 8_u64 : BlockHeaderBytes)
        {
            break
        }

        let flags  = readWord(start, isStripped ? 1 : 6)
        let stored = 8 * ((flags & FlagBytesStored) + 1)
        let unused = (flags >> ShiftPosition) & 31
        return unused < stored ? stored - unused : stored
    }

    return 16
}
