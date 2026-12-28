//! Format: Markers and loops of sound files.
//! Supported: WAVE `cue ` points with their `adtl` labels, notes, and lengths, WAVE `smpl` loops, AIFF `MARK` points with the `INST` loops between them, and Core Audio markers and regions.
//! Not supported: Markers of other formats, playlists, fractional loop ends, and writing.
//! Role: This file reads the places that an author marked in a sound, without reading its samples.
//
#global #[Swag.StrictSafety]
#global public

using Core, Core.Errors

// How a loop plays its range again.
enum SoundLoopMode
{
    Forward         // From its start to its end each time.
    Alternating     // Forward, then backward.
    Backward        // From its end to its start each time.
    Custom          // In a way that only the maker of the file defines.
}

// A named place in a sound, or a range when it has a length.
struct SoundMarker
{
    public
    {
        id:         u32        // Identifier in the file, which a loop can refer to.
        position:   u64        // Sample frame that comes right after the marker.
        frameCount: u64        // Sample frames of the range that starts here, or zero for a place.
        label:      String     // Name of the marker, or empty.
        note:       String     // Comment on the marker, or empty.
    }
}

// A range of a sound that repeats while a note is held, or as a count states.
struct SoundLoop
{
    public
    {
        id:          u32     // Identifier of the loop in the file, or of its first marker in AIFF.
        start:       u64     // First sample frame of the loop.
        end:         u64     // Sample frame after the last one of the loop.
        mode:        SoundLoopMode
        repeatCount: u32      // Times that the range plays, or zero to repeat it without end.
        isRelease:   bool     // The loop plays once the note is released.
    }
}

// The markers and loops of a sound file, in the order of the file.
//
// Two markers can have the same place. Their identifiers tell them apart.
struct SoundMarkers
{
    public
    {
        markers: Array!{SoundMarker}
        loops:   Array!{SoundLoop}
    }
}

impl SoundMarkers
{
    // Reads the markers and loops of a WAVE, AIFF, AIFF-C or Core Audio file.
    //
    // The content decides the format. A file without any gives an empty result. Places are the ones that the
    // file states, and can lie after the end of a sound that was cut. Fails when the file has another format,
    // and when a chunk is truncated or states a loop that ends before it starts.
    func read(fileName: string)->SoundMarkers fail
    {
        var file = try File.openReadLive(fileName)
        defer file.close()
        var head: [12] u8
        if try file.readExactAt(0, head)
        {
            if Wav.startsWithFileMarker(head)
            {
                return try Wav.readMarkers(ref file)
            }

            if Aiff.matchesFileHeader(head)
            {
                return try Aiff.readMarkers(ref file)
            }

            if Caf.matchesFileHeader(head)
            {
                return try Caf.readMarkers(ref file)
            }
        }

        fail UnsupportedFormatError{"sound format has no markers to read"}
    }
}

// Most bytes of one chunk that is read for its markers.
internal const MaxMarkerChunkBytes = 16 * 1024 * 1024_u64

// Reads a whole metadata chunk.
internal func readMarkerChunk(file: *File.FileStream, offset, size: u64)->Array!{u8} fail
{
    if size > MaxMarkerChunkBytes
    {
        fail InvalidFormatError{"sound marker chunk is too large"}
    }

    var result: #returntype
    result.resize(size)
    if size and not (try file.readExactAt(offset, result.toSlice()))
    {
        fail InvalidFormatError{"sound marker chunk is truncated"}
    }

    return result
}

// Returns marker text up to its first zero byte. Text that is not UTF-8 is read as Latin-1.
internal func markerText(bytes: [..] const u8)->String
{
    let text = bytes[until Math.min(Slice.findLinear(bytes, 0_u8), bytes.count)]
    if Utf8.isValid(text)
    {
        return String.from(cast(string, text))
    }

    var result: String
    for byte in text
    {
        result += cast(rune, byte)
    }

    return result
}
