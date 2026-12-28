//! Format: WavPack files, `.wv`.
//! Supported: Files of version 4 and 5 with one through eight channels, any sample rate, foreign data before the first block and tags after the last, and files cut short.
//! Not supported: DSD sound, files older than version 4, and the correction file `.wvc` of a hybrid file, whose sound is then the lossy one.
//! Role: This file walks the block headers and builds the packet index used for streamed decoding.
//
#global #[Swag.StrictSafety]
#global namespace WavPack
#global internal

using Core, Core.Errors

// How far the first block may be from the start of the file.
private const MaxPrologueBytes = 1_048_576_u64

func matchesFileHeader(bytes: [..] const u8)->bool
{
    let header = catch readBlockHeader(bytes) orelse {}
    return header.byteSize != 0
}

// What the first blocks of a file state about all of it.
private struct Shape
{
    sampleRate:  u32
    channels:    u32
    speakerMask: u32
}

private func readShape(packet: [..] const u8)->Shape fail
{
    const Rates: [15] u32 = [6000, 8000, 9600, 11_025, 12_000, 16_000, 22_050, 24_000, 32_000, 44_100, 48_000, 64_000, 88_200, 96_000, 192_000]
    var result: #returntype
    var rest    = packet
    var isFirst = true
    while rest.count
    {
        let block = try takeBlock(ref rest, 0, isFirst)
        let flags = block.header.flags
        if (flags & FlagDsd) != 0
        {
            fail UnsupportedFormatError{"WavPack DSD sound is not supported"}
        }

        result.channels += block.header.channels()
        if isFirst
        {
            let rate = (flags >> RatePosition) & 15
            result.sampleRate = rate < Rates.count ? Rates[rate] : 0
        }

        isFirst = false
        var chunks = block.chunks
        while chunks.count
        {
            let chunk = try takeChunk(ref chunks)
            let data  = chunk.data
            switch chunk.id
            {
            case ChunkSampleRate where data.count >= 3:
                result.sampleRate = cast(u32, data[0]) | (cast(u32, data[1]) << 8) | (cast(u32, data[2]) << 16)

            case ChunkChannelInfo where data.count >= 2:

                // The longer form is for more channels than one byte counts.
                let maskStart = data.count >= 6 ? 3_u64 : 1
                var mask      = 0_u32
                for index in maskStart until Math.min(data.count, maskStart + 4)
                {
                    mask |= cast(u32, data[index]) << cast(u32, (index - maskStart) * 8)
                }

                result.speakerMask = mask
            }
        }
    }

    // A mask that does not name every channel says nothing useful.
    if Swag.countOnes(result.speakerMask) != result.channels or result.speakerMask & ~0x0003_FFFF_u32
    {
        result.speakerMask = 0
    }

    if not result.sampleRate
    {
        fail InvalidFormatError{"WavPack file states no sample rate"}
    }

    return result
}

// Returns the offset of the first block, past what another program put before it.
private func findFirstBlock(source: *ByteSource)->u64 fail
{
    let limit  = Math.min(source.size(), MaxPrologueBytes)
    var offset = 0_u64
    while offset + BlockHeaderBytes <= limit
    {
        try source.seek(offset)
        let window = try source.peek(Math.min(ByteSource.WindowSize, source.size() - offset))
        var from   = 0_u64
        while from + BlockHeaderBytes <= window.count
        {
            let found = Slice.findLinear(window[from until window.count - BlockHeaderBytes + 1], cast(u8, 'w'))
            if found == Swag.U64.Max
            {
                break
            }

            from += found
            if matchesFileHeader(window[from until from + BlockHeaderBytes])
            {
                return offset + from
            }

            from += 1
        }

        offset += window.count - BlockHeaderBytes + 1
    }

    fail InvalidFormatError{"file holds no WavPack block of version 4 or 5"}
}

func openFile(path: string)->SoundFile fail
{
    var source    = try ByteSource.openFile(path)
    let fileBytes = source.size()
    var offset    = try findFirstBlock(ref source)
    var packets:    Array!{SoundPacket}
    var shape:      Shape
    var frames:     u64
    var nextIndex:  u64     // Position in the file the next packet has when none is missing.
    var totalIndex: u64
    var isCut:      bool
    while offset + BlockHeaderBytes <= fileBytes
    {
        // A packet is every block of the same sample frames, up to the one that says it is the last.
        let start    = offset
        var first: BlockHeader
        var channels = 0_u32
        var isWhole  = false
        while not isWhole and offset + BlockHeaderBytes <= fileBytes
        {
            try source.seek(offset)
            let head   = try source.peek(BlockHeaderBytes)
            let header = catch readBlockHeader(head[until BlockHeaderBytes]) orelse {}
            if not header.byteSize
            {
                break
            }

            if header.byteSize > fileBytes - offset
            {
                isCut = true
                break
            }

            if offset == start
            {
                first = header
            }
            else if header.frameIndex != first.frameIndex or header.frames != first.frames
            {
                fail InvalidFormatError{"WavPack blocks of one packet are not of the same sample frames"}
            }

            offset   += header.byteSize
            channels += header.channels()
            isWhole  = (header.flags & FlagFinalBlock) != 0 or not header.frames
        }

        if not isWhole
        {
            // Tags can follow the last block.
            isCut = isCut or offset != start
            break
        }

        // Some blocks only hold what surrounded the samples in the original file.
        if not first.frames
        {
            continue
        }

        if offset - start > Swag.U32.Max
        {
            fail InvalidFormatError{"WavPack packet is larger than a packet may be"}
        }

        if packets.isEmpty()
        {
            var stored: Array!{u8}
            stored.resize(offset - start)
            try source.seek(start)
            try source.readExact(stored.toSlice())
            shape      = try readShape(stored.toSlice())
            nextIndex  = first.frameIndex
            totalIndex = first.totalLow == Swag.U32.Max ? 0 : cast(u64, first.totalLow) + (cast(u64, first.totalHigh) << 32) - first.totalHigh
        }
        else if first.frameIndex != nextIndex or channels != shape.channels
        {
            isCut = true
            break
        }

        packets.add(SoundPacket{start, cast(u32, offset - start), first.frames})
        nextIndex += first.frames
        frames    += first.frames
    }

    source.close()
    if packets.isEmpty()
    {
        fail InvalidFormatError{"WavPack file holds no complete block of sound"}
    }

    var result = try SoundFile.openPacketStream(path, .WavPack, shape.sampleRate, shape.channels, frames, packets.toSlice(), [], {speakerMask: shape.speakerMask})
    result.incomplete = isCut or nextIndex < totalIndex
    return result
}
