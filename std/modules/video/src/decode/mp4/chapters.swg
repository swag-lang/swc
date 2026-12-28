//! Format: ISO Base Media File Format (MP4/M4V/MOV) chapters and track descriptions.
//! Supported: QuickTime chapter tracks in every language offered, the chapter list (`chpl`) of the movie header, and the description of each track.
//! Not supported: Chapter pictures and web links.
//! Role: This file fills the container description a reader publishes. A chapter list that cannot be read is left out.
//
#global namespace Mp4
#global internal

using Core, Core.Errors, Audio, Audio.Mp4

private const ChapterListId = fourCc('c'_u32, 'h'_u32, 'p'_u32, 'l'_u32)

// The sample entries of encrypted tracks, which hide the one of the codec.
private const ProtectedIds = [
    fourCc('e'_u32, 'n'_u32, 'c'_u32, 'v'_u32),
    fourCc('e'_u32, 'n'_u32, 'c'_u32, 'a'_u32),
    fourCc('e'_u32, 'n'_u32, 'c'_u32, 't'_u32),
    fourCc('e'_u32, 'n'_u32, 'c'_u32, 's'_u32),
    fourCc('d'_u32, 'r'_u32, 'm'_u32, 'i'_u32),
    fourCc('d'_u32, 'r'_u32, 'm'_u32, 's'_u32)]

// One entry of the chapter list in the movie header.
struct ChapterStart
{
    seconds: f64     // On the movie timeline.
    title:   String
}

// Reads the chapter list among the user data of the movie, which lasts until `end`.
func readChapterStarts(source: *ByteSource, end: u64)->Array!{ChapterStart} fail
{
    const TicksPerSecond = 10_000_000.0
    var result: #returntype
    while source.position() + BoxHeaderSize <= end
    {
        let box = try readBox(source, end)
        if box.kind == ChapterListId
        {
            // The count is one byte in the first version, and follows a reserved byte in the next.
            var count: u32
            if (try readFullBox(source)) == 0
            {
                count = try source.readByte()
            }
            else
            {
                try source.skip(1)
                count = try source.readBigEndian!{u32}()
            }

            const SmallestEntry = 9_u64
            if source.position() > box.end or
               count > MaxChapters or
               count * SmallestEntry > box.end - source.position()
            {
                fail InvalidFormatError{"MP4 chapter list is truncated or too long"}
            }

            var title: [255] u8
            for _ in count
            {
                let ticks  = try source.readBigEndian!{u64}()
                let length = try source.readByte()
                if source.position() > box.end or length > box.end - source.position()
                {
                    fail InvalidFormatError{"MP4 chapter title runs past its list"}
                }

                let bytes = title[until length]
                try source.readExact(bytes)
                result.add(ChapterStart{cast(f64, ticks) / TicksPerSecond, containerText(bytes)})
            }

            return result
        }

        try source.seek(box.end)
    }

    return result
}

impl Layout
{
    // Records what a track says about itself, before the reader keeps or drops it.
    mtd describeTrack(track: *Track)
        where ends .chapterTrackIds
        where ends .trackInfos
    {
        track.infoIndex = cast(u32, .trackInfos.count)
        if .trackInfos.count >= MaxDescribedTracks
        {
            return
        }

        .chapterTrackIds.add(track.properties.chapterTrackIds.toSlice())
        with let info = .trackInfos.emplaceInitAddress()
        {
            .id        = track.id
            .codecId   = track.codec ? describeId(track.codec) : String{}
            .title     = String.from(track.properties.title)
            .language  = String.from(track.properties.language)
            .isDefault = track.properties.isEnabled
            .isForced  = track.properties.isForced
            .obstacle  = Slice.contains(ProtectedIds, track.codec) ? .Protection : not track.hasDescription ? .Setup : .Codec
            switch track.handler
            {
            case VideoHandlerId, PictureHandlerId: .kind = .Picture
            case AudioHandlerId: .kind = .Sound

            case SubtitleHandlerId, MarkupHandlerId, TextHandlerId,
                 SubpictureHandlerId, CaptionHandlerId:
                .kind = .Subtitle
            }
        }
    }

    // States whether the module decodes `track`, described before.
    mtd markPlayable(track: *const Track, isPlayable: bool)
    {
        if track.infoIndex < .trackInfos.count
        {
            let info = ref .trackInfos[track.infoIndex]
            info.isPlayable = isPlayable
            info.obstacle   = isPlayable ? .None : info.obstacle == .None ? .Data : info.obstacle
        }
    }

    // Tells the chapter lists from the subtitles. A track is a chapter list because another one says
    // so, which may come later in the file.
    mtd markChapterTracks()
    {
        for ref info in .trackInfos where .holdsChapters(cast(u32, info.id))
        {
            info.kind = .Other
            info.setObstacle(.Codec)
        }
    }
}

impl Decoder
{
    // Reads the text and the descriptions of the movie, once its pictures and sound are known.
    //
    // `videoOrigin` is the media time of the first picture.
    mtd openDescriptions(source: *ByteSource, layout: *Layout, videoOrigin: s64)
        where .container.tracks keeps layout
        where ends .container.chapters
        where ends .container.pictureSubtitleTracks
        where ends .pictureSubtitles
    {
        let movieOrigin = .movieOrigin(source, layout, videoOrigin)
        var budget      = MaxTextBytes
        .openSubtitles(source, layout, movieOrigin, ref budget)
        .openPictureSubtitles(source, layout, movieOrigin)
        .openChapters(source, layout, movieOrigin, ref budget)

        layout.markChapterTracks()
        .container.tracks = #move layout.trackInfos
    }

    // Lists the chapters of the movie.
    //
    // A chapter track states where each chapter ends and what language it is in, so the list of the
    // movie header, which writers add for other players, only serves files without such a track.
    private mtd openChapters(source: *ByteSource, layout: *Layout, movieOrigin: f64, budget: *u64)
    {
        var editions: u32
        for ref track in layout.textTracks where layout.holdsChapters(track.id)
        {
            let placed = catch track.readPlacedText(source, layout.movieTimescale, movieOrigin, budget)
            {
                continue
            }

            if placed.placements.isEmpty() or placed.placements.count > MaxChapters - .container.chapters.count
            {
                continue
            }

            for placement in placed.placements
            {
                .container.chapters.add(ChapterInfo{
                    edition: editions,
                    startSeconds: placement.start,
                    endSeconds: placement.end,
                    title: String.from(placed.text.cues[placement.cue].payload),
                    language: String.from(track.properties.language),
                    isEnabled: true})
            }

            editions += 1
        }

        if editions
        {
            return
        }

        for ref chapter in layout.chapterStarts
        {
            .container.chapters.add(ChapterInfo{
                startSeconds: Math.max(chapter.seconds + movieOrigin, 0.0),
                endSeconds: -1,
                title: #move chapter.title,
                isEnabled: true})
        }

        var mediaEnd = .presentationTimescale ? cast(f64, .presentationEndTime) / .presentationTimescale : 0.0
        for sound in .soundTracks where not layout.hasVideo
        {
            mediaEnd = Math.max(mediaEnd, sound.timelineStartSeconds() + sound.durationInSeconds())
        }

        .container.closeChapters(mediaEnd)
    }
}

impl IContainerInfoDecoder for Decoder
{
    mtd const impl containerInfo()->*const ContainerInfo => ref .container
}

impl ITrackListDecoder for Decoder
{
    mtd impl readTracks(source: *ByteSource)->Array!{TrackInfo} fail
    {
        var layout: Layout
        try layout.parseTrackList(source)
        layout.markChapterTracks()
        return #move layout.trackInfos
    }
}
