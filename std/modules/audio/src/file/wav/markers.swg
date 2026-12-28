//! Format: WAVE cue points and sampler loops.
//! Supported: `cue ` points in the `data` chunk, the `labl`, `note`, and `ltxt` parts of `adtl` lists, and the loops of a `smpl` chunk.
//! Not supported: Cue points in `wavl` lists, playlists, and loop fractions.
//! Role: This file turns the chunks that the WAVE walk found into markers and loops.
//
#global #[Swag.StrictSafety]
#global namespace Wav
#global internal

using Core, Core.Errors

private const CueHeaderSize     = 4_u64
private const CuePointSize      = 24_u64
private const SamplerHeaderSize = 36_u64
private const SamplerLoopSize   = 24_u64

private func addCuePoints(result: *SoundMarkers, chunk: [..] const u8) fail
{
    if chunk.count < CueHeaderSize or Math.readLittleEndian!{u32}(chunk, 0) > (chunk.count - CueHeaderSize) / CuePointSize
    {
        fail InvalidFormatError{"WAVE cue chunk is truncated"}
    }

    for index in cast(u64, Math.readLittleEndian!{u32}(chunk, 0))
    {
        // The last field counts frames in the chunk that the point names, which holds the whole sound.
        let point = CueHeaderSize + index * CuePointSize
        result.markers.add({
            id: Math.readLittleEndian!{u32}(chunk, point),
            position: Math.readLittleEndian!{u32}(chunk, point + 20)})
    }
}

private func addSamplerLoops(result: *SoundMarkers, chunk: [..] const u8) fail
{
    if chunk.count < SamplerHeaderSize or Math.readLittleEndian!{u32}(chunk, 28) > (chunk.count - SamplerHeaderSize) / SamplerLoopSize
    {
        fail InvalidFormatError{"WAVE sampler chunk is truncated"}
    }

    for index in cast(u64, Math.readLittleEndian!{u32}(chunk, 28))
    {
        let entry = SamplerHeaderSize + index * SamplerLoopSize
        let kind  = Math.readLittleEndian!{u32}(chunk, entry + 4)
        let start = Math.readLittleEndian!{u32}(chunk, entry + 8)
        let last  = Math.readLittleEndian!{u32}(chunk, entry + 12)
        if last < start
        {
            fail InvalidFormatError{"WAVE sampler loop ends before it starts"}
        }

        // The file names the last frame of the loop.
        var loop: SoundLoop
        loop.id          = Math.readLittleEndian!{u32}(chunk, entry)
        loop.start       = start
        loop.end         = cast(u64, last) + 1
        loop.repeatCount = Math.readLittleEndian!{u32}(chunk, entry + 20)
        switch kind
        {
        case 0:  loop.mode = .Forward
        case 1:  loop.mode = .Alternating
        case 2:  loop.mode = .Backward
        default: loop.mode = .Custom
        }

        result.loops.add(loop)
    }
}

// Reads the texts and lengths that a list gives to the points of the cue chunk.
private func addAssociatedData(result: *SoundMarkers, list: [..] const u8) fail
{
    var points: HashTable!{u32, u64}     // Index in `markers` of each identifier.
    for marker, index in result.markers
    {
        points.add(marker.id, index, updateValue: false)
    }

    var offset = 4_u64
    while list.count - offset >= #sizeof(ChunkHeader)
    {
        let header    = try decodeChunkHeader(list[offset until offset + 8])
        let available = list.count - offset - 8
        if header.chunkSize > available
        {
            fail InvalidFormatError{"WAVE marker text is truncated"}
        }

        let content = list[offset + 8 until offset + 8 + header.chunkSize]
        offset += 8 + Math.min(cast(u64, header.chunkSize) + (header.chunkSize & 1), available)
        if content.count < 4
        {
            continue
        }

        if let entry = points.tryFind(Math.readLittleEndian!{u32}(content, 0))
        {
            let marker = ref result.markers[entry.value]
            switch header.chunkID
            {
            case ChunkID.SND_WAV_FOURCC_labl:
                marker.label = markerText(content[4 until])

            case ChunkID.SND_WAV_FOURCC_note:
                marker.note = markerText(content[4 until])

            case ChunkID.SND_WAV_FOURCC_ltxt:
                if content.count >= 8
                {
                    marker.frameCount = Math.readLittleEndian!{u32}(content, 4)
                }

            default:
                break
            }
        }
    }
}

func readMarkers(file: *File.FileStream)->SoundMarkers fail
{
    try file.seek(.Begin, 0)
    let layout = try readLayout(file)

    var result: #returntype
    for chunk in layout.markerChunks where chunk.id != ChunkID.SND_WAV_FOURCC_LIST
    {
        let bytes = try readMarkerChunk(file, chunk.offset, chunk.size)
        if chunk.id == ChunkID.SND_WAV_FOURCC_cue
        {
            try addCuePoints(ref result, bytes.toSlice())
        }
        else
        {
            try addSamplerLoops(ref result, bytes.toSlice())
        }
    }

    // A list can come before the points that it describes.
    for chunk in layout.markerChunks where chunk.id == ChunkID.SND_WAV_FOURCC_LIST and result.markers.count
    {
        var kind: [4] u8
        if chunk.size < kind.count or
           not (try file.readExactAt(chunk.offset, kind)) or
           cast(string, kind[to]) != "adtl"
        {
            continue
        }

        let bytes = try readMarkerChunk(file, chunk.offset, chunk.size)
        try addAssociatedData(ref result, bytes.toSlice())
    }

    return result
}
