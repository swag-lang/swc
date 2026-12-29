//! Format: AIFF markers and instrument loops.
//! Supported: The `MARK` chunk, and the sustain and release loops of the `INST` chunk.
//! Not supported: Comments on markers.
//! Role: This file walks the chunks of a form and turns its markers into sound frames.
//
#global #[Swag.StrictSafety]
#global namespace Aiff
#global internal

using Core, Core.Errors

private const InstrumentSize = 20_u64

private func addMarkers(result: *SoundMarkers, chunk: [..] const u8) fail
{
    if chunk.count < 2
    {
        fail InvalidFormatError{"AIFF marker chunk is truncated"}
    }

    var offset = 2_u64
    for _ in Math.readBigEndian!{u16}(chunk, 0)
    {
        if chunk.count - offset < 7 or chunk[offset + 6] > chunk.count - offset - 7
        {
            fail InvalidFormatError{"AIFF marker chunk is truncated"}
        }

        let length = cast(u64, chunk[offset + 6])
        result.markers.add({
            id: Math.readBigEndian!{u16}(chunk, offset),
            position: Math.readBigEndian!{u32}(chunk, offset + 2),
            label: markerText(chunk[offset + 7 until offset + 7 + length])})

        // The length and its text take an even number of bytes.
        offset = Math.min(offset + 7 + length + ((length + 1) & 1), chunk.count)
    }
}

private func markerPosition(markers: *const SoundMarkers, id: u32)->u64 fail
{
    for ref marker in markers.markers where marker.id == id
    {
        return marker.position
    }

    fail InvalidFormatError{"AIFF loop refers to a missing marker"}
}

private func addInstrumentLoops(result: *SoundMarkers, chunk: [..] const u8) fail
{
    if chunk.count < InstrumentSize
    {
        fail InvalidFormatError{"AIFF instrument chunk is truncated"}
    }

    for isRelease in [false, true]
    {
        let offset = isRelease ? 14_u64 : 8
        let mode   = Math.readBigEndian!{u16}(chunk, offset)
        if not mode
        {
            continue
        }

        var loop: SoundLoop
        loop.id        = Math.readBigEndian!{u16}(chunk, offset + 2)
        loop.start     = try markerPosition(result, loop.id)
        loop.end       = try markerPosition(result, Math.readBigEndian!{u16}(chunk, offset + 4))
        loop.mode      = mode == 1 ? .Forward : mode == 2 ? .Alternating : .Custom
        loop.isRelease = isRelease
        if loop.end < loop.start
        {
            fail InvalidFormatError{"AIFF loop ends before it starts"}
        }

        // A loop between two markers of the same place plays nothing.
        if loop.end != loop.start
        {
            result.loops.add(loop)
        }
    }
}

func readMarkers(file: *File.FileStream)->SoundMarkers fail
{
    var result:     #returntype
    var instrument: Array!{u8}
    let end     = try file.size()
    var offset  = 12_u64
    var isFound = false
    while offset < end and end - offset >= 8
    {
        var header: [8] u8
        if not (try file.readExactAt(offset, header))
        {
            break
        }

        offset += header.count
        let kind = cast(string, header[until 4])
        let size = cast(u64, Math.readBigEndian!{u32}(header, 4))
        if kind == "MARK" and not isFound
        {
            isFound = true
            try addMarkers(ref result, (try readMarkerChunk(file, offset, size)).toSlice())
        }
        else if kind == "INST" and instrument.isEmpty()
        {
            instrument = try readMarkerChunk(file, offset, size)
        }

        offset = kind == "SSND" ? try soundChunkEnd(file, offset, size) : offset + size + (size & 1)
    }

    // The loops name markers, which can come after them.
    if not instrument.isEmpty()
    {
        try addInstrumentLoops(ref result, instrument.toSlice())
    }

    return result
}
