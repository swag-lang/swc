//! Format: Markers and regions of Apple Core Audio Format files.
//! Supported: The `mark` chunk, the regions of the `regn` chunk as ranges and loops, sustain and release loops between two markers, and the names of the `strg` chunk.
//! Not supported: SMPTE times, notes, and markers of one channel, which count as the ones of the sound.
//! Role: This file walks the chunks of the file and turns its markers into sound frames.
//
#global #[Swag.StrictSafety]
#global namespace Caf
#global internal

using Core, Core.Errors

private const MarkerSize       = 28_u64
private const MarkerListHeader = 8_u64
private const RegionHeader     = 12_u64
private const StringEntrySize  = 12_u64

private const LoopFlag         = 1_u32
private const PlayForwardFlag  = 2_u32
private const PlayBackwardFlag = 4_u32

// One entry of a `mark` chunk or of a region.
private struct MarkerEntry
{
    kind:     [4] u8
    position: u64
    id:       u32
}

private func readEntry(chunk: [..] const u8, offset: u64)->MarkerEntry fail
{
    if chunk.count < MarkerSize or offset > chunk.count - MarkerSize
    {
        fail InvalidFormatError{"Core Audio marker chunk is truncated"}
    }

    let position = cast #bit(f64, Math.readBigEndian!{u64}(chunk, offset + 4))
    if not (position >= 0 and position < cast(f64, Swag.S64.Max))
    {
        fail InvalidFormatError{"Core Audio marker has an invalid position"}
    }

    var result: MarkerEntry
    Slice.copy(result.kind, chunk[offset until offset + 4])
    result.position = cast(u64, position)
    result.id       = Math.readBigEndian!{u32}(chunk, offset + 12)
    return result
}

private func addMarkers(result: *SoundMarkers, chunk: [..] const u8) fail
{
    if chunk.count < MarkerListHeader or Math.readBigEndian!{u32}(chunk, 4) > (chunk.count - MarkerListHeader) / MarkerSize
    {
        fail InvalidFormatError{"Core Audio marker chunk is truncated"}
    }

    // A loop starts at one marker and ends at the next one of its kind.
    var starts:    [2] MarkerEntry
    var hasStarts: [2] bool
    for index in cast(u64, Math.readBigEndian!{u32}(chunk, 4))
    {
        let entry = try readEntry(chunk, MarkerListHeader + index * MarkerSize)
        let kind  = cast(string, entry.kind[to])
        switch kind
        {
        case "slbg", "rlbg":
            let index = kind == "rlbg" ? 1 : 0
            starts[index]    = entry
            hasStarts[index] = true

        case "slen", "rlen":
            let index = kind == "rlen" ? 1 : 0
            if not hasStarts[index]
            {
                break
            }

            let start = starts[index]
            hasStarts[index] = false
            if entry.position < start.position
            {
                fail InvalidFormatError{"Core Audio loop ends before it starts"}
            }

            if entry.position != start.position
            {
                result.loops.add({id: start.id, start: start.position, end: entry.position, isRelease: index == 1})
            }

        default:
            result.markers.add({id: entry.id, position: entry.position})
        }
    }
}

private func addRegions(result: *SoundMarkers, chunk: [..] const u8) fail
{
    if chunk.count < MarkerListHeader
    {
        fail InvalidFormatError{"Core Audio region chunk is truncated"}
    }

    var offset = MarkerListHeader
    for _ in Math.readBigEndian!{u32}(chunk, 4)
    {
        if chunk.count - offset < RegionHeader or
           Math.readBigEndian!{u32}(chunk, offset + 8) > (chunk.count - offset - RegionHeader) / MarkerSize
        {
            fail InvalidFormatError{"Core Audio region chunk is truncated"}
        }

        let id    = Math.readBigEndian!{u32}(chunk, offset)
        let flags = Math.readBigEndian!{u32}(chunk, offset + 4)
        let count = Math.readBigEndian!{u32}(chunk, offset + 8)
        offset += RegionHeader

        // A region without its two ends has no length.
        var first    = 0_u64
        var last     = 0_u64
        var hasFirst = false
        var hasLast  = false
        for _ in count
        {
            let entry = try readEntry(chunk, offset)
            offset += MarkerSize
            switch cast(string, entry.kind[to])
            {
            case "rbeg":
                first    = entry.position
                hasFirst = true

            case "rend":
                last    = entry.position
                hasLast = true

            default:
                break
            }
        }

        if not hasFirst or not hasLast or first == last
        {
            continue
        }

        if last < first
        {
            fail InvalidFormatError{"Core Audio region ends before it starts"}
        }

        if flags & LoopFlag
        {
            let isBackward = (flags & PlayBackwardFlag) != 0
            let mode: SoundLoopMode = not isBackward ? .Forward : flags & PlayForwardFlag ? .Alternating : .Backward
            result.loops.add({id: id, start: first, end: last, mode: mode})
        }
        else
        {
            result.markers.add({id: id, position: first, frameCount: last - first})
        }
    }
}

// Gives the markers the names that a string table has for their identifiers.
private func addNames(result: *SoundMarkers, chunk: [..] const u8) fail
{
    if chunk.count < 4 or Math.readBigEndian!{u32}(chunk, 0) > (chunk.count - 4) / StringEntrySize
    {
        fail InvalidFormatError{"Core Audio string chunk is truncated"}
    }

    let count   = cast(u64, Math.readBigEndian!{u32}(chunk, 0))
    let strings = chunk[4 + count * StringEntrySize until]
    var places: HashTable!{u32, u64}
    for index in count
    {
        let entry = 4 + index * StringEntrySize
        places.add(Math.readBigEndian!{u32}(chunk, entry), Math.readBigEndian!{u64}(chunk, entry + 4), updateValue: false)
    }

    for ref marker in result.markers
    {
        let place = places.tryFind(marker.id)
        if place and place.value < strings.count
        {
            // Entries can share the text of one, whose length has a limit for that.
            const MaxNameBytes = 4 * 1024_u64
            let text = strings[place.value until]
            marker.label = markerText(text[until Math.min(text.count, MaxNameBytes)])
        }
    }
}

func readMarkers(file: *File.FileStream)->SoundMarkers fail
{
    var result:         #returntype
    var names, regions: Array!{u8}
    var isFound:        bool
    let fileEnd = try file.size()
    var offset  = 8_u64
    while offset < fileEnd and fileEnd - offset >= ChunkHeaderSize
    {
        var header: [ChunkHeaderSize] u8
        if not (try file.readExactAt(offset, header))
        {
            break
        }

        offset += ChunkHeaderSize
        let size = Math.readBigEndian!{u64}(header, 4)
        switch cast(string, header[until 4])
        {
        case "mark" where not isFound:
            isFound = true
            try addMarkers(ref result, (try readMarkerChunk(file, offset, size)).toSlice())

        case "regn" where regions.isEmpty():
            regions = try readMarkerChunk(file, offset, size)

        case "strg" where names.isEmpty():
            names = try readMarkerChunk(file, offset, size)
        }

        // A recording that was not closed has nothing after its sound.
        if size > fileEnd - offset
        {
            break
        }

        offset += size
    }

    if not names.isEmpty() and not result.markers.isEmpty()
    {
        try addNames(ref result, names.toSlice())
    }

    // The table names markers alone, and a region can have the identifier of one.
    if not regions.isEmpty()
    {
        try addRegions(ref result, regions.toSlice())
    }

    return result
}
