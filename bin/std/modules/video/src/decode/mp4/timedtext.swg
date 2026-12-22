//! Format: Timed text carried by ISO Base Media File Format (MP4/M4V/MOV) sample tables.
//! Supported: 3GPP timed text (`tx3g`) in UTF-8 or marked UTF-16, and WebVTT (`wvtt`) with cue identifiers, settings, and cues continued across samples.
//! Not supported: Text styles, boxes, karaoke and scrolling, TTML (`stpp`), bitmap subtitles, and text in movie fragments.
//! Role: This file turns text samples into subtitle tracks on the picture timeline. Text is optional: a track that cannot be read is left out, and a damaged sample is a discarded cue.
//
#global namespace Mp4
#global internal

using Core, Core.Errors

const SubtitleHandlerId    = fourCc('s'_u32, 'b'_u32, 't'_u32, 'l'_u32)
const TextHandlerId        = fourCc('t'_u32, 'e'_u32, 'x'_u32, 't'_u32)
private const TimedTextId  = fourCc('t'_u32, 'x'_u32, '3'_u32, 'g'_u32)
private const WebVttId     = fourCc('w'_u32, 'v'_u32, 't'_u32, 't'_u32)
private const VttCueId     = fourCc('v'_u32, 't'_u32, 't'_u32, 'c'_u32)
private const VttSourceId  = fourCc('v'_u32, 's'_u32, 'i'_u32, 'd'_u32)
private const VttNameId    = fourCc('i'_u32, 'd'_u32, 'e'_u32, 'n'_u32)
private const VttSettingId = fourCc('s'_u32, 't'_u32, 't'_u32, 'g'_u32)
private const VttPayloadId = fourCc('p'_u32, 'a'_u32, 'y'_u32, 'l'_u32)

// Bounds for the text of one file. Sample tables can name the same bytes any number of times and
// an edit list can repeat them, so what is read and kept is counted rather than the file size.
private const MaxTextBytes       = 16 * 1024 * 1024_u64
private const MaxTextSampleBytes = 1024 * 1024_u64
private const MaxSampleCues      = 64_u64
private const MaxTextTracks      = 256_u64
private const MaxTextPlacements  = 16 * 1024 * 1024_u64

// The text a track stores in its samples.
enum TimedTextKind
{
    None
    ThreeGpp     // `tx3g`: a length, the text, and style boxes.
    WebVtt       // `wvtt`: one box per cue.
}

// One cue on the media timeline of its track, in media ticks.
private struct TextCue
{
    start, end: s64
    sourceId:   u32     // Identity shared by the parts of a cue split across samples.
    hasSource:  bool
    identifier: String
    settings:   String
    payload:    String
}

private impl TextCue
{
    // Reports whether `next`, stored in the sample that begins where this cue ends, continues it.
    //
    // A cue that lasts across a sample boundary is stored again with its source identity. Writers
    // that leave the identity out repeat the cue as it is.
    mtd const continuesAs(next: TextCue)->bool
    {
        if .end != next.start or .hasSource != next.hasSource
        {
            return false
        }

        return .hasSource ? .sourceId == next.sourceId :
               .payload == next.payload and
               .identifier == next.identifier and
               .settings == next.settings
    }
}

// The cues of a track before its edit list places them.
private struct TextCues
{
    cues:      Array!{TextCue}
    open:      Array!{u64}     // Cues that may continue in the next sample.
    discarded: u64
}

private impl TextCues
{
    // Adds the cues of one sample, extending those that the sample before it left open.
    mtd addSample(found: *Array!{TextCue})
    {
        var open: Array!{u64}
        for ref cue in deref found
        {
            var isContinued = false
            for index in .open where .cues[index].continuesAs(deref cue)
            {
                .cues[index].end = cue.end
                open.add(index)
                isContinued = true
                break
            }

            if not isContinued
            {
                open.add(.cues.count)
                .cues.add(#move deref cue)
            }
        }

        .open = #move open
    }
}

// Decodes the plain text of a 3GPP sample, whose style boxes are left out.
private func readThreeGppText(bytes: [..] const u8)->String fail
{
    if not bytes.count
    {
        return {}
    }

    if bytes.count < #sizeof(u16) or Math.make16(bytes[0], bytes[1]) > bytes.count - #sizeof(u16)
    {
        fail InvalidFormatError{"MP4 timed-text sample is truncated"}
    }

    // The text is UTF-8 unless it begins with the byte-order mark of UTF-16.
    let stored   = bytes[#sizeof(u16) until #sizeof(u16) + Math.make16(bytes[0], bytes[1])]
    var encoding = Text.Encoding.Utf8
    for candidate in [Text.Encoding.Utf16Be, .Utf16Le] where Text.hasBom(stored, candidate)
    {
        encoding = candidate
    }

    let mark   = Text.hasBom(stored, encoding) ? Text.bomLength(encoding) : 0
    var result = Text.decode(stored[mark to], encoding)
    result.replace("\r\n", "\n")
    result.replace("\r", "\n")
    result.trim()
    return result
}

// Reads the cue boxes of a WebVTT sample. An empty box marks a stretch without cues.
private func readWebVttCues(bytes: [..] const u8, start, end: s64)->Array!{TextCue} fail
{
    // Reads one text box of a cue, which has no terminator.
    func readBoxText(source: *ByteSource, box: Box)->String fail
    {
        var text: Array!{u8}
        text.resize(box.end - box.data)
        try source.readExact(text.toSlice())
        return Text.decode(text.toSlice(), .Utf8)
    }

    var result: #returntype
    var source = ByteSource.openMemory(bytes)
    while not source.isAtEnd()
    {
        let box = try readBox(ref source, bytes.count)
        if box.kind == VttCueId
        {
            if result.count >= MaxSampleCues
            {
                fail UnsupportedFormatError{"MP4 WebVTT sample holds too many cues"}
            }

            var cue: TextCue
            cue.start = start
            cue.end   = end
            while source.position() < box.end
            {
                let field = try readBox(ref source, box.end)
                switch field.kind
                {
                case VttNameId:
                    cue.identifier = try readBoxText(ref source, field)

                case VttSettingId:
                    cue.settings = try readBoxText(ref source, field)

                case VttPayloadId:
                    cue.payload = try readBoxText(ref source, field)

                case VttSourceId:
                    if field.end - field.data != #sizeof(u32)
                    {
                        fail InvalidFormatError{"MP4 WebVTT cue identity must contain four bytes"}
                    }

                    cue.sourceId  = try source.readBigEndian!{u32}()
                    cue.hasSource = true
                }

                try source.seek(field.end)
            }

            result.add(#move cue)
        }

        try source.seek(box.end)
    }

    return result
}

// Takes `count` bytes from what the text of a file may still use.
private func spendTextBytes(budget: *u64, count: u64) fail
{
    if count > deref budget
    {
        fail UnsupportedFormatError{"MP4 text tracks exceed the supported size"}
    }

    deref budget -= count
}

impl Track
{
    mtd const isTextHandler()->bool => .handler == SubtitleHandlerId or .handler == TextHandlerId

    // Reads the sample entries of a text track, which must all store the same kind of text.
    //
    // Entries differ in their default style only, so samples may use any of them.
    mtd parseTextDescription(source: *ByteSource, count: u32, end: u64) fail
    {
        for index in count
        {
            let entry = try readBox(source, end)
            let kind  = entry.kind == TimedTextId ? TimedTextKind.ThreeGpp :
                        (entry.kind == WebVttId ? TimedTextKind.WebVtt : .None)
            if kind == .None or (index and kind != .textKind)
            {
                .textKind = .None
                return
            }

            .textKind = kind
            try source.seek(entry.end)
        }

        .codec = .textKind == .ThreeGpp ? TimedTextId : WebVttId
        .textDescriptionCount = count
        .hasDescription       = true
    }

    // Reads the text samples into cues on the media timeline of the track.
    private mtd readTextCues(source: *ByteSource, budget: *u64)->TextCues fail
    {
        const LengthPrefix = 2_u64
        let entries = try .buildFrames(source.size())
        let times   = try .sampleTimes()

        var result: #returntype
        var bytes:  Array!{u8}
        var timing: { entry, used: u64 }
        for entry, index in entries
        {
            while timing.entry < .times.count and timing.used >= .times[timing.entry].sampleCount
            {
                timing.entry += 1
                timing.used  = 0
            }

            if timing.entry >= .times.count
            {
                fail InvalidFormatError{"MP4 text timing does not describe every sample"}
            }

            let start = times[index]
            let end   = start + .times[timing.entry].sampleDelta
            timing.used += 1

            // Style boxes may follow the text of a 3GPP sample; its prefix bounds the text alone.
            let limit = .textKind == .ThreeGpp ? LengthPrefix + Swag.U16.Max : MaxTextSampleBytes
            if .textKind == .WebVtt and entry.size > limit
            {
                result.discarded += 1
                continue
            }

            // Text samples lie far apart between pictures. Reading them past the window keeps an
            // opening from pulling in the pictures around each of them.
            bytes.resize(Math.min(entry.size, limit))
            try spendTextBytes(budget, bytes.count)
            try source.readStored(entry.offset, bytes.toSlice())

            if .textKind == .ThreeGpp
            {
                var cue: TextCue
                cue.start   = start
                cue.end     = end
                cue.payload = catch readThreeGppText(bytes.toSlice())
                {
                    result.discarded += 1
                    continue
                }

                // Every sample stands alone, and an empty one clears the screen.
                if not cue.payload.isEmpty()
                {
                    result.cues.add(#move cue)
                }

                continue
            }

            var found = catch readWebVttCues(bytes.toSlice(), start, end)
            {
                result.discarded += 1
                continue
            }

            result.addSample(ref found)
        }

        return result
    }

    // Builds the subtitle track these samples describe.
    //
    // `movieOrigin` is the reader's time at the start of the movie timeline, in seconds: the edit
    // list of the track places its cues on the movie, and the pictures start wherever theirs does.
    private mtd buildSubtitles(source: *ByteSource, movieTimescale: u32, movieOrigin: f64, budget: *u64)->Subtitle.Track fail
    {
        if not .timescale
        {
            fail InvalidFormatError{"MP4 text track has no media timescale"}
        }

        var segments = try readEditSegments(source, .editList, movieTimescale, .timescale)
        if segments.isEmpty()
        {
            segments.add(EditSegment{duration: Swag.F64.Inf, isPaced: true})
        }

        var text = try .readTextCues(source, budget)
        if text.cues.count > MaxTextPlacements / segments.count
        {
            fail UnsupportedFormatError{"MP4 text track has too many edits"}
        }

        var result: #returntype = Subtitle.Track.create(.properties.title.toString(), .properties.language.toString(), .textKind == .WebVtt ? .WebVtt : .TimedText)
        for text.discarded
        {
            result.noteDiscardedCue()
        }

        // An edit boundary is rounded to the movie clock, so it can cut less than one tick of a cue
        // that it meant to leave out.
        let sliver = movieTimescale ? 1.0 / movieTimescale : 0.0
        for segment in segments where not segment.isEmpty
        {
            if not segment.isPaced
            {
                fail UnsupportedFormatError{"MP4 text track is not shown at normal rate"}
            }

            for ref cue in text.cues
            {
                let mediaStart = cast(f64, cue.start) / .timescale - segment.mediaStart
                let mediaEnd   = cast(f64, cue.end) / .timescale - segment.mediaStart
                let shownStart = Math.max(mediaStart, 0.0)
                let shownEnd   = Math.min(mediaEnd, segment.duration)
                let isCut      = shownStart != mediaStart or shownEnd != mediaEnd
                if shownEnd <= shownStart or (isCut and shownEnd - shownStart < sliver)
                {
                    continue
                }

                // The reader's timeline starts with its first picture.
                let origin = movieOrigin + segment.movieStart
                if origin + shownEnd <= 0
                {
                    continue
                }

                let start = Math.max(origin + shownStart, 0.0)
                try spendTextBytes(budget, cue.payload.length + cue.identifier.length + cue.settings.length)
                if .textKind == .WebVtt
                {
                    result.addWebVttCue(start, origin + shownEnd, cue.payload.toString(), cue.identifier.toString(), cue.settings.toString())
                }
                else
                {
                    result.addCue(start, origin + shownEnd, cue.payload.toString())
                }
            }
        }

        result.sortCues()
        return result
    }
}

impl Layout
{
    // Keeps a text track whose samples can still be indexed within the bounds of one file.
    mtd addTextTrack(track: *Track)
    {
        if .textTracks.count >= MaxTextTracks or track.sizes.count > MaxClassicSampleCount - .textSampleCount
        {
            return
        }

        .textSampleCount += track.sizes.count
        .textTracks.add(#move deref track)
    }

    // Reports whether another track names this one as its chapter list.
    private mtd const holdsChapters(trackId: u32)->bool => Slice.contains(.chapterTrackIds.toSlice(), trackId)
}

impl Decoder
{
    // Reads every subtitle track of the movie, default ones first.
    //
    // `videoOrigin` is the media time of the first picture, which is where the reader's timeline
    // starts. Pictures placed by their own edit list already follow the movie timeline.
    mtd openSubtitles(source: *ByteSource, layout: *Layout, videoOrigin: s64) fail
    {
        var movieOrigin = 0.0_f64
        if layout.hasVideo and .editedPictureRanks.isEmpty()
        {
            // Without an edit list the media time of a picture is also its movie time.
            movieOrigin = -cast(f64, videoOrigin) / layout.track.timescale
            let edits = catch readEditSegments(source, layout.track.editList, layout.movieTimescale, layout.track.timescale) orelse {}
            for edit in edits where not edit.isEmpty
            {
                movieOrigin += edit.mediaStart - edit.movieStart
                break
            }
        }

        var budget = MaxTextBytes
        for wantDefault in [true, false]
        {
            for ref track in layout.textTracks where track.properties.isEnabled == wantDefault and not layout.holdsChapters(track.id)
            {
                var subtitles = catch track.buildSubtitles(source, layout.movieTimescale, movieOrigin, ref budget)
                {
                    continue
                }

                .subtitleTracks.add(#move subtitles)
            }
        }
    }
}

impl ISubtitleDecoder for Decoder
{
    mtd const impl subtitleTrackCount()->u32 => cast(u32, .subtitleTracks.count)

    mtd const impl subtitleTrack(index: u32)->maybe *const Subtitle.Track => index < .subtitleTracks.count ? ref .subtitleTracks[index] : null
}

impl IPictureOnlyDecoder for Decoder
{
    // The packet tables of sound are already in the movie header; only text needs further reads.
    mtd impl skipOtherTracks()
    {
        .skipsText = true
    }
}
