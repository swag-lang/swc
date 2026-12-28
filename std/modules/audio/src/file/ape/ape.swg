//! Format: Monkey's Audio files, `.ape`.
//! Supported: Files of version 3.99 and later, tags around the sound, and files cut short.
//! Not supported: Files of earlier versions, whose decoders were different, and the files that Monkey's Audio makes from floating-point samples.
//! Role: This file reads the header and the seek table, and builds the packet index used for streamed decoding.
//
#global #[Swag.StrictSafety]
#global namespace Ape
#global internal

using Core, Core.Errors

private const DescriptorBytes = 52_u32
private const HeaderBytes     = 24_u32

func matchesFileHeader(bytes: [..] const u8)->bool
{
    let start = Mp3.audioStart(bytes)
    return start < bytes.count and
           bytes.count - start >= 6 and
           bytes[start until start + 4] == cast([..] const u8, "MAC ") and
           (cast(u32, bytes[start + 4]) | (cast(u32, bytes[start + 5]) << 8)) >= 3000
}

func openFile(path: string)->SoundFile fail
{
    const FirstVersion = 3990_u32
    const MaxVersion   = 4999_u32
    const FlagFloat    = 0x1000_u32
    const MaxBlocks    = 8 * 1_179_648_u32     // Eight times the largest frame of the current writer.

    var source    = try ByteSource.openFile(path)
    let fileBytes = source.size()
    let origin    = try Mp3.skipMetadata(ref source)
    if fileBytes - origin < 8
    {
        fail InvalidFormatError{"Monkey's Audio file is truncated"}
    }

    try source.seek(origin)
    let magic   = try source.readNative!{u32}()
    let version = cast(u32, try source.readNative!{u16}())
    if magic == 0x4643_414D
    {
        fail UnsupportedFormatError{"Monkey's Audio floating-point files are not supported"}
    }

    if magic != 0x2043_414D
    {
        fail InvalidFormatError{"Monkey's Audio file has no signature"}
    }

    if version < FirstVersion or version > MaxVersion
    {
        fail UnsupportedFormatError{Errors.mkString(Format.toString("Monkey's Audio version %.%{02} is not supported", version / 1000, version / 10 % 100))}
    }

    if fileBytes - origin < DescriptorBytes + HeaderBytes
    {
        fail InvalidFormatError{"Monkey's Audio header is truncated"}
    }

    discard try source.readNative!{u16}()
    let descriptorBytes = try source.readNative!{u32}()
    let headerBytes     = try source.readNative!{u32}()
    let seekBytes       = try source.readNative!{u32}()
    let waveBytes       = try source.readNative!{u32}()
    let soundLow        = try source.readNative!{u32}()
    let soundHigh       = try source.readNative!{u32}()
    let tablePosition   = cast(u64, descriptorBytes) + headerBytes
    if descriptorBytes < DescriptorBytes or
       headerBytes < HeaderBytes or
       tablePosition + seekBytes + waveBytes > fileBytes - origin
    {
        fail InvalidFormatError{"Monkey's Audio header is truncated"}
    }

    try source.seek(origin + descriptorBytes)
    var config: StreamConfig
    config.level = try source.readNative!{u16}()
    let flags = cast(u32, try source.readNative!{u16}())
    config.frameBlocks = try source.readNative!{u32}()
    config.lastBlocks  = try source.readNative!{u32}()
    let frameCount = try source.readNative!{u32}()
    config.sampleBits = try source.readNative!{u16}()
    config.channels   = try source.readNative!{u16}()
    let sampleRate = try source.readNative!{u32}()
    if (flags & FlagFloat) != 0
    {
        fail UnsupportedFormatError{"Monkey's Audio floating-point files are not supported"}
    }

    try config.check()
    if not frameCount or cast(u64, frameCount) * 4 > seekBytes
    {
        fail InvalidFormatError{"Monkey's Audio file has an incomplete seek table"}
    }

    if not config.lastBlocks or
       config.lastBlocks > config.frameBlocks or
       config.frameBlocks > MaxBlocks or
       not sampleRate
    {
        fail InvalidFormatError{"Monkey's Audio header states an invalid duration or rate"}
    }

    var table: Array!{u8}
    table.resize(cast(u64, frameCount) * 4)
    try source.seek(origin + tablePosition)
    try source.readExact(table.toSlice())

    // Offsets are stated in 32 bits, and wrap in a file past 4 GiB.
    var offsets: Array!{u64}
    var high = 0_u64
    offsets.reserve(cast(u64, frameCount) + 1)
    for index in cast(u64, frameCount)
    {
        let entry  = index * 4
        var offset = origin + high + Math.make32(table[entry + 3], table[entry + 2], table[entry + 1], table[entry])
        if index and offset < offsets.back()
        {
            high   += 0x1_0000_0000
            offset += 0x1_0000_0000
        }

        offsets.add(offset)
    }

    let first    = offsets[0]
    let soundEnd = first + (cast(u64, soundLow) | (cast(u64, soundHigh) << 32))
    if first < origin + tablePosition or soundEnd < first
    {
        fail InvalidFormatError{"Monkey's Audio seek table is invalid"}
    }

    offsets.add(soundEnd)
    let pieceBlocks = Math.max(4608_u32, config.frameBlocks / 32)
    var packets: Array!{SoundPacket}
    var total:   u64
    var isCut:   bool
    for index in cast(u64, frameCount)
    {
        // A frame starts inside a word that the frame before can end in. The words are counted from the
        // first frame, and the packet starts before them by the bytes to leave out, so that its size
        // states their number too.
        let offset  = offsets[index]
        let skipped = (offset - first) & 3
        let start   = offset - 2 * skipped
        let end     = first + ((offsets[index + 1] - first + 3) & ~3_u64)
        if offsets[index + 1] < offset + 8 or end - start > Swag.U32.Max
        {
            fail InvalidFormatError{"Monkey's Audio frame has an invalid size"}
        }

        if end > fileBytes
        {
            isCut = true
            break
        }

        // The checksum follows the last piece, so that a frame has two at least.
        var left    = index + 1 == frameCount ? config.lastBlocks : config.frameBlocks
        var isFirst = true
        total += left
        while left
        {
            let limit = isFirst and left <= pieceBlocks and left > 1 ? left - 1 : pieceBlocks
            let part  = Math.min(left, limit)
            left -= part
            packets.add(SoundPacket{isFirst ? start : offset, isFirst ? cast(u32, end - start) : left ? PieceMarkerBytes : LastPieceMarkerBytes, part})
            isFirst = false
        }
    }

    source.close()
    if packets.isEmpty()
    {
        fail InvalidFormatError{"Monkey's Audio file holds no complete frame"}
    }

    let stored = config.write()
    var result = try SoundFile.openPacketStream(path, .Ape, sampleRate, config.channels, total, packets.toSlice(), stored.toSlice())
    result.incomplete = isCut
    return result
}
