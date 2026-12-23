//! Format: ISO Base Media File Format (MP4/M4V/MOV) edit lists.
//! Supported: Empty edits, 32- and 64-bit times, and a last edit without a duration.
//! Not supported: More than 1,024 edits.
//! Role: This file reads an edit list into segments of the movie timeline. Its names are public for the video module and left out of the documentation.
//
#global namespace Mp4
#global public

using Core, Core.Errors

private const MaxEditSegments = 1_024_u32

// One stretch of the movie timeline, in seconds.
#[Swag.NoDoc]
struct EditSegment
{
    public
    {
        movieStart: f64
        duration:   f64
        mediaStart: f64      // Media time shown at `movieStart`, in seconds.
        isEmpty:    bool     // The track shows nothing for the whole segment.
        isPaced:    bool     // Media time runs at the speed of the movie.
    }
}

// Reads the segments of an edit list, in movie order.
//
// A track without an edit list has none, and shows its media from the start of the movie.
#[Swag.NoDoc]
func readEditSegments(source: *ByteSource, box: Box, movieTimescale, mediaTimescale: u32)->Array!{EditSegment} fail
{
    var result: #returntype
    if not box.kind
    {
        return result
    }

    if not movieTimescale or not mediaTimescale or box.end - box.data < FullBoxSize + #sizeof(u32)
    {
        fail InvalidFormatError{"MP4 edit list has no valid clock or header"}
    }

    try source.seek(box.data)
    let version   = (try source.readBigEndian!{u32}()) >> 24
    let count     = try source.readBigEndian!{u32}()
    let entrySize = version == 1 ? 20_u64 : 12_u64
    if version > 1 or count > MaxEditSegments
    {
        fail UnsupportedFormatError{"MP4 edit list has an unsupported version or segment count"}
    }

    if cast(u64, count) * entrySize > box.end - source.position()
    {
        fail InvalidFormatError{"MP4 edit list is truncated"}
    }

    var movieStart = 0.0_f64
    for index in count
    {
        let duration  = version == 1 ? try source.readBigEndian!{u64}() : cast(u64, (try source.readBigEndian!{u32}()))
        let mediaTime = version == 1 ? cast #bit(s64, (try source.readBigEndian!{u64}())) : cast(s64, cast #bit(s32, (try source.readBigEndian!{u32}())))
        let rate      = try source.readBigEndian!{u32}()

        // A final segment without a duration lasts as long as its media.
        with let segment = result.emplaceInitAddress()
        {
            .movieStart = movieStart
            .duration   = duration or index + 1 < count ? cast(f64, duration) / movieTimescale : Swag.F64.Inf
            .mediaStart = cast(f64, Math.max(mediaTime, 0)) / mediaTimescale
            .isEmpty    = mediaTime < 0
            .isPaced    = rate == 0x0001_0000
        }

        movieStart += cast(f64, duration) / movieTimescale
    }

    return result
}
