//! Format: HEIF picture-track presentation segments in an ISO-BMFF edit list.
//
#global namespace Mp4
#global internal

using Swag, Core, Core.Errors

private func pictureEditTicks(duration: u64, movieScale, mediaScale: u32, ceil: bool)->s64 fail
{
    let whole     = duration / movieScale
    let remainder = (duration % movieScale) * mediaScale
    let part      = remainder / movieScale + (ceil and remainder % movieScale != 0 ? 1_u64 : 0_u64)
    if whole > (cast(u64, S64.Max) - part) / mediaScale
    {
        fail UnsupportedFormatError{"HEIF picture edit exceeds the supported timeline"}
    }

    return cast(s64, whole * mediaScale + part)
}

private func firstPictureAtOrAfter(times: [..] const s64, tick: s64)->u64
{
    var start: u64
    var end = times.count
    while start < end
    {
        let middle = start + (end - start) / 2
        if times[middle] < tick
        {
            start = middle + 1
        }
        else
        {
            end = middle
        }
    }

    return start
}

impl Decoder
{
    mtd applyPictureEdits(source: *ByteSource, box: Box, movieScale: u32, mediaEnd: s64) fail
    {
        if not movieScale or not .presentationTimescale or box.end - box.data < 8
        {
            fail InvalidFormatError{"HEIF picture edit list has no valid clock or header"}
        }

        try source.seek(box.data)
        let format  = try source.readBigEndian!{u32}()
        let version = format >> 24
        let count   = try source.readBigEndian!{u32}()
        if version > 1 or (format & 0x00FF_FFFF) != 0 or count > 1_024
        {
            fail UnsupportedFormatError{"HEIF picture edit list uses unsupported flags or segment count"}
        }

        let entrySize = version == 0 ? 12_u64 : 20_u64
        if cast(u64, count) * entrySize != box.end - source.position()
        {
            fail InvalidFormatError{"HEIF picture edit list has an invalid length"}
        }

        let times = .presentationTimes.toSlice()
        var edited:    Array!{s64}
        var movieTime: u64
        for count
        {
            var duration:  u64
            var mediaTime: s64
            if version == 0
            {
                duration  = try source.readBigEndian!{u32}()
                mediaTime = cast #bit(s32, (try source.readBigEndian!{u32}()))
            }
            else
            {
                duration  = try source.readBigEndian!{u64}()
                mediaTime = cast #bit(s64, (try source.readBigEndian!{u64}()))
            }

            let rate = try source.readBigEndian!{u32}()
            if rate != 0x0001_0000 or mediaTime < -1
            {
                fail UnsupportedFormatError{"HEIF picture edits require normal-rate or empty segments"}
            }

            if duration > U64.Max - movieTime
            {
                fail InvalidFormatError{"HEIF picture edit timeline overflows"}
            }

            let start = try pictureEditTicks(movieTime, movieScale, .presentationTimescale, false)
            movieTime += duration
            if mediaTime == -1 or not duration
            {
                continue
            }

            let length = try pictureEditTicks(duration, movieScale, .presentationTimescale, true)
            var first  = firstPictureAtOrAfter(times, mediaTime)
            if first and mediaTime < mediaEnd and (first >= times.count or times[first] > mediaTime)
            {
                first -= 1
            }

            for rank in first until times.count
            {
                let fromStart = Math.max(0_s64, times[rank] - mediaTime)
                if fromStart >= length
                {
                    break
                }

                if fromStart > S64.Max - start or edited.count >= 1_048_576
                {
                    fail UnsupportedFormatError{"HEIF picture edits exceed the supported display timeline"}
                }

                edited.add(start + fromStart)
                .editedPictureRanks.add(cast(u32, rank))
            }
        }

        .presentationTimes   = #move edited
        .presentationEndTime = try pictureEditTicks(movieTime, movieScale, .presentationTimescale, true)
    }
}
