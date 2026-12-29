//! Format: Presentation segments that an ISO-BMFF edit list gives to a picture track.
//
#global namespace Mp4
#global internal

using Audio, Audio.Mp4

using Swag, Core, Core.Errors

private const MaxFilmPictures = 1_048_576_u64
private const MaxFilmTicks    = 4.0e15_f64     // A 64-bit float counts every tick up to here.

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

// Tells whether an edit list shows every picture once, with the time between them unchanged.
private func showsWholeFilm(times: [..] const s64, ranks: [..] const u32, shown: [..] const s64)->bool
{
    if ranks.count != times.count
    {
        return false
    }

    for rank, index in ranks
    {
        if rank != index or shown[index] - shown[0] != times[index] - times[0]
        {
            return false
        }
    }

    return true
}

impl Decoder
{
    mtd applyPictureEdits(source: *ByteSource, box: Box, movieScale: u32, mediaEnd: s64) fail
        where ends .editedPictureRanks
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
        for _ in count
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

    // Keeps the pictures of a film that its edit list shows, at the times it shows them.
    //
    // `presentationTimes` holds the media time of every picture in display order, and `mediaEnd` the
    // end of the last one. The first picture shown gets time zero. Returns false and changes nothing
    // when the list is unusable or only moves the whole film, which needs no list of pictures.
    mtd applyFilmEdits(source: *ByteSource, layout: *const Layout, mediaEnd: s64)->bool
    {
        // The header of a fragmented movie is written before its pictures, so its durations do not
        // tell where they end.
        if layout.hasFragments or .presentationTimes.isEmpty() or mediaEnd == Swag.S64.Min
        {
            return false
        }

        let scale = cast(f64, .presentationTimescale)
        let edits = catch readEditSegments(source, layout.track.editList, layout.movieTimescale, .presentationTimescale) orelse {}
        for edit in edits where not edit.isEmpty
        {
            if not edit.isPaced or Math.max(edit.movieStart, edit.mediaStart) * scale >= MaxFilmTicks
            {
                return false
            }
        }

        let times = .presentationTimes.toSlice()
        var ranks:    Array!{u32}
        var shown:    Array!{s64}
        var shownEnd: s64
        for edit in edits where not edit.isEmpty
        {
            let mediaTime = cast(s64, Math.round(edit.mediaStart * scale))
            if mediaTime >= mediaEnd
            {
                continue
            }

            let start  = cast(s64, Math.round(edit.movieStart * scale))
            let length = cast(s64, Math.min(Math.round(edit.duration * scale), cast(f64, mediaEnd - mediaTime)))
            let after  = firstPictureAtOrAfter(times, mediaTime + length)
            var first  = firstPictureAtOrAfter(times, mediaTime)

            // An edit within a single picture shows that picture.
            if first == after and first and length
            {
                first -= 1
            }

            if after - first > MaxFilmPictures - ranks.count
            {
                return false
            }

            for rank in first until after
            {
                // Rounding to the clock of the pictures can make two edits overlap by one tick.
                let time = start + Math.max(times[rank] - mediaTime, 0_s64)
                ranks.add(cast(u32, rank))
                shown.add(shown.isEmpty() ? time : Math.max(time, shown.back()))
            }

            shownEnd = Math.max(shownEnd, start + length)
        }

        if ranks.isEmpty() or showsWholeFilm(times, ranks.toSlice(), shown.toSlice())
        {
            return false
        }

        .editedStart = shown[0]
        for ref time in shown
        {
            deref time -= .editedStart
        }

        .editedMediaTimes    = #move .presentationTimes
        .presentationTimes   = #move shown
        .presentationEndTime = shownEnd - .editedStart
        .editedPictureRanks  = #move ranks
        return true
    }

    // Returns the display rank of picture `index` among all the pictures of the track.
    #[Swag.Inline]
    mtd const pictureRank(index: u64)->u64 => .editedPictureRanks.count ? cast(u64, .editedPictureRanks[index]) : index

    // Returns the first shown picture at or after `index` whose sample starts a clean decode.
    mtd const editedSyncFrameAt(index: u64)->u64
    {
        var previous = 0_u64
        var sync     = 0_u64
        for shown in index until .editedPictureRanks.count
        {
            // A later edit can go back to pictures already shown.
            let rank = .pictureRank(shown)
            if shown == index or rank > sync or rank < previous
            {
                sync = .video.syncRankAt(rank)
            }

            if rank == sync
            {
                return shown
            }

            previous = rank
        }

        return .editedPictureRanks.count
    }
}
