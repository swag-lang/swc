//! Format: Timed text carried by ISO Base Media File Format (MP4/M4V/MOV) sample tables and movie fragments.
//! Supported: 3GPP timed text (`tx3g`) in UTF-8 or marked UTF-16, and WebVTT (`wvtt`) with cue identifiers, settings, and cues continued across samples. Subtitle pictures of DVD video (`mp4s`). TTML documents (`stpp`, and `dfxp` whose times start at each sample). QuickTime `text` samples are read for chapter titles. Line 21 captions (`c608`), and the closed captions of the pictures.
//! Not supported: Text styles, boxes, karaoke and scrolling.
//! Role: This file turns text samples into subtitle tracks on the picture timeline. Text is optional: a track that cannot be read is left out, and a damaged sample is a discarded cue.
//
#global namespace Mp4
#global internal

using Core, Core.Errors, Audio, Audio.Mp4

const SubtitleHandlerId     = fourCc('s'_u32, 'b'_u32, 't'_u32, 'l'_u32)
const MarkupHandlerId       = fourCc('s'_u32, 'u'_u32, 'b'_u32, 't'_u32)
const TextHandlerId         = fourCc('t'_u32, 'e'_u32, 'x'_u32, 't'_u32)
const CaptionHandlerId      = fourCc('c'_u32, 'l'_u32, 'c'_u32, 'p'_u32)
const SubpictureHandlerId   = fourCc('s'_u32, 'u'_u32, 'b'_u32, 'p'_u32)
private const TimedTextId   = fourCc('t'_u32, 'x'_u32, '3'_u32, 'g'_u32)
private const WebVttId      = fourCc('w'_u32, 'v'_u32, 't'_u32, 't'_u32)
private const MarkupId      = fourCc('s'_u32, 't'_u32, 'p'_u32, 'p'_u32)
private const SmoothId      = fourCc('d'_u32, 'f'_u32, 'x'_u32, 'p'_u32)
private const CaptionTextId = fourCc('c'_u32, '6'_u32, '0'_u32, '8'_u32)
private const FirstFieldId  = fourCc('c'_u32, 'd'_u32, 'a'_u32, 't'_u32)
private const SecondFieldId = fourCc('c'_u32, 'd'_u32, 't'_u32, '2'_u32)
private const SystemsId     = fourCc('m'_u32, 'p'_u32, '4'_u32, 's'_u32)
private const StreamInfoId  = fourCc('e'_u32, 's'_u32, 'd'_u32, 's'_u32)
private const VttCueId      = fourCc('v'_u32, 't'_u32, 't'_u32, 'c'_u32)
private const VttSourceId   = fourCc('v'_u32, 's'_u32, 'i'_u32, 'd'_u32)
private const VttNameId     = fourCc('i'_u32, 'd'_u32, 'e'_u32, 'n'_u32)
private const VttSettingId  = fourCc('s'_u32, 't'_u32, 't'_u32, 'g'_u32)
private const VttPayloadId  = fourCc('p'_u32, 'a'_u32, 'y'_u32, 'l'_u32)

// Bounds for the text of one file. Sample tables can name the same bytes any number of times and
// an edit list can repeat them, so what is read and kept is counted rather than the file size.
const MaxTextBytes = 16 * 1024 * 1024_u64
private const MaxTextSampleBytes = 1024 * 1024_u64
private const MaxDocumentBytes   = 8 * 1024 * 1024_u64
private const MaxSampleCues      = 64_u64
private const MaxTextTracks      = 256_u64
private const MaxTextSamples     = 1_048_576_u32     // Of all the text tracks together.
private const MaxTextPlacements  = 1024 * 1024_u64

// Bytes of subtitle pictures read at open to list the cues of one track.
private const MaxPictureCueBytes = 64 * 1024 * 1024_u64

// The text a track stores in its samples.
enum TimedTextKind
{
    None
    ThreeGpp       // `tx3g`: a length, the text, and style boxes.
    WebVtt         // `wvtt`: one box per cue.
    Ttml           // `stpp` and `dfxp`: one document per sample.
    QuickTime      // `text`: laid out as `tx3g`, and read for chapter titles only.
    DvdPicture     // `mp4s` of the DVD object type: subtitle pictures.
    Captions       // `c608`: the caption bytes of line 21, frame by frame.
}

// One sample of a text or subtitle picture track, in media ticks.
private struct TimedSample
{
    offset:     u64
    size:       u64
    start, end: s64
}

// Reads the samples of one track, and those that lie close together at once. On a network share, a request costs
// more than the bytes between two cues. Samples further apart are read alone, without the pictures around them.
private struct SampleReader
{
    samples: Array!{TimedSample}
    block:   Array!{u8}
    offset:  u64     // Of the first byte of `block` in the file.
    spare:   u64 = 64 * 1024 * 1024     // How many bytes between samples can still be read.
}

private impl SampleReader
{
    // Returns up to `limit` bytes of the sample `index`. The next call replaces them.
    mtd read(source: *ByteSource, index, limit: u64)->[..] const u8 fail
    {
        const MaxGap   = 64 * 1024_u64
        const MaxBlock = 1024 * 1024_u64
        let sample = .samples[index]
        let count  = Math.min(sample.size, limit)
        if sample.offset < .offset or
           sample.offset - .offset > .block.count or
           .block.count - (sample.offset - .offset) < count
        {
            var end = sample.offset + count
            for next in .samples.toSlice()[index + 1 until .samples.count]
            {
                let gap = next.offset > end ? next.offset - end : 0
                if next.offset < sample.offset or
                   gap > Math.min(MaxGap, .spare) or
                   next.offset + next.size > sample.offset + MaxBlock
                {
                    break
                }

                .spare -= gap
                end    = Math.max(end, next.offset + next.size)
            }

            .block.resize(end - sample.offset)
            .offset = sample.offset
            try source.readStored(sample.offset, .block.toSlice())
        }

        let at = sample.offset - .offset
        return .block.toSlice()[at until at + count]
    }
}

// One cue on the media timeline of its track, in media ticks.
struct TextCue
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
struct TextCues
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

// One showing of a cue on the timeline of the reader, in seconds.
struct TextPlacement
{
    start, end: f64
    cue:        u64     // Index of the cue in its track.
}

// The text of a track and when it shows.
struct PlacedText
{
    text:       TextCues
    placements: Array!{TextPlacement}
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

// Reads the cues of a TTML sample shown from `start` until `end`.
//
// The times of a document are those of the track, or count from its sample in the Smooth Streaming form.
// A document can list cues that go on in the next sample, which then lists them again.
private func readMarkupCues(bytes: [..] const u8, start, end: s64, timescale: u32, fromSample: bool)->Array!{TextCue} fail
{
    // Rounds a time of the document to the clock of the track, between the ends of the sample.
    func ticks(seconds: f64, base, start, end: s64, timescale: u32)->s64
    {
        let place = seconds * timescale + cast(f64, base)
        return place >= cast(f64, end) ? end : place <= cast(f64, start) ? start : cast(s64, Math.round(place))
    }

    var result: #returntype
    let base = fromSample ? start : 0
    for ref shown in try Subtitle.readTtml(bytes)
    {
        var cue: TextCue
        cue.start = ticks(shown.start, base, start, end, timescale)
        cue.end   = ticks(shown.end, base, start, end, timescale)
        if cue.end > cue.start
        {
            cue.payload = #move shown.text
            result.add(#move cue)
        }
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
    mtd const isTextHandler()->bool => .handler == SubtitleHandlerId or
                                       .handler == MarkupHandlerId or
                                       .handler == TextHandlerId or
                                       .handler == SubpictureHandlerId or
                                       .handler == CaptionHandlerId

    // Reads the setup of a DVD subtitle track from its sample entry, and tells whether it is one.
    private mtd parseSubpictureEntry(source: *ByteSource, entry: Box)->bool fail
    {
        // Registered object type of DVD subpictures.
        const DvdSubpictures = 0xE0_u8
        const EntryHeader    = 8_u64
        if entry.end - entry.data < EntryHeader
        {
            return false
        }

        try source.seek(entry.data + EntryHeader)
        while source.position() + BoxHeaderSize <= entry.end
        {
            let child = try readBox(source, entry.end)
            if child.kind == StreamInfoId
            {
                let kind = try .parseElementaryStreamDescriptor(source, child.end)
                .subpictureSetup = #move .videoConfig
                return kind == DvdSubpictures
            }

            try source.seek(child.end)
        }

        return false
    }

    // Reads the sample entries of a text track, which must all store the same kind of text.
    //
    // Entries differ in their default style only, so samples may use any of them.
    mtd parseTextDescription(source: *ByteSource, count: u32, end: u64) fail
    {
        const DataReferenceSize = 8_u64
        const AllForced         = 0x8000_0000_u32
        for index in count
        {
            let entry = try readBox(source, end)
            if not index
            {
                .codec = entry.kind
                switch entry.kind
                {
                case TimedTextId:
                    .textKind = .ThreeGpp

                case WebVttId:
                    .textKind = .WebVtt

                case MarkupId, SmoothId:
                    .textKind = .Ttml

                case TextHandlerId:
                    .textKind = .QuickTime

                case CaptionTextId:
                    .textKind = .Captions

                case SystemsId:
                    if not try .parseSubpictureEntry(source, entry)
                    {
                        return
                    }

                    .textKind = .DvdPicture

                default:
                    return
                }
            }
            else if entry.kind != .codec
            {
                .textKind = .None
                return
            }

            if .textKind == .ThreeGpp and entry.end - entry.data >= DataReferenceSize + #sizeof(u32)
            {
                try source.skip(DataReferenceSize)
                let displayFlags = try source.readBigEndian!{u32}()
                .properties.isForced = .properties.isForced or displayFlags & AllForced != 0
            }

            try source.seek(entry.end)
        }

        .descriptionCount = count
        .hasEmptySamples  = true
        .hasDescription   = true
    }

    // Lists the samples with the time each one is shown, in media ticks.
    private mtd timedSamples(sourceSize: u64)->Array!{TimedSample} fail
    {
        let entries = try .buildFrames(sourceSize)
        let times   = try .sampleTimes()

        var result: #returntype
        var timing: struct { entry, used: u64 }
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
            result.add({entry.offset, entry.size, start, end})
        }

        return result
    }

    // Reads a sample that lists its cues.
    private mtd const readCueSample(bytes: [..] const u8, start, end: s64)->Array!{TextCue} fail
    {
        if .textKind == .Ttml
        {
            return try readMarkupCues(bytes, start, end, .timescale, .codec == SmoothId)
        }

        return try readWebVttCues(bytes, start, end)
    }

    // Reads the text samples into cues on the media timeline of the track.
    private mtd readTextCues(source: *ByteSource, budget: *u64)->TextCues fail
    {
        const LengthPrefix = 2_u64
        var result: #returntype
        var reader: SampleReader
        reader.samples = try .timedSamples(source.size())
        for entry, index in reader.samples
        {
            // Style boxes may follow the text of a 3GPP sample; its prefix bounds the text alone.
            let isMarkup = .textKind == .Ttml
            let isBoxed  = .textKind == .WebVtt or isMarkup
            let limit    = isMarkup ? MaxDocumentBytes : isBoxed ? MaxTextSampleBytes : LengthPrefix + Swag.U16.Max
            if isBoxed and entry.size > limit
            {
                result.discarded += 1
                continue
            }

            try spendTextBytes(budget, Math.min(entry.size, limit))
            let bytes = try reader.read(source, index, limit)
            if not isBoxed
            {
                var cue: TextCue
                cue.start   = entry.start
                cue.end     = entry.end
                cue.payload = catch readThreeGppText(bytes)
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

            var found = catch .readCueSample(bytes, entry.start, entry.end)
            {
                result.discarded += 1
                continue
            }

            result.addSample(ref found)
        }

        return result
    }

    // Reads the text of this track and places it on the timeline of the reader.
    //
    // `movieOrigin` is the reader's time at the start of the movie timeline, in seconds: the edit
    // list of the track places its cues on the movie, and the pictures start wherever theirs does.
    mtd readPlacedText(source: *ByteSource, movieTimescale: u32, movieOrigin: f64, budget: *u64)->PlacedText fail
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

        var result: #returntype
        result.text = try .readTextCues(source, budget)
        if result.text.cues.count > MaxTextPlacements / segments.count
        {
            fail UnsupportedFormatError{"MP4 text track has too many edits"}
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

            // The reader's timeline starts with its first picture.
            let origin = movieOrigin + segment.movieStart
            for ref cue, index in result.text.cues
            {
                let mediaStart = cast(f64, cue.start) / .timescale - segment.mediaStart
                let mediaEnd   = cast(f64, cue.end) / .timescale - segment.mediaStart
                let shownStart = Math.max(mediaStart, 0.0)
                let shownEnd   = Math.min(mediaEnd, segment.duration)
                let isCut      = shownStart != mediaStart or shownEnd != mediaEnd
                if shownEnd <= shownStart or
                   (isCut and shownEnd - shownStart < sliver) or
                   origin + shownEnd <= 0
                {
                    continue
                }

                // An edit list can show the same text again, and each showing is a copy.
                try spendTextBytes(budget, cue.payload.length + cue.identifier.length + cue.settings.length)
                result.placements.add({Math.max(origin + shownStart, 0.0), origin + shownEnd, index})
            }
        }

        return result
    }

    // Reads the text of a caption channel, whose cues are timed by the bytes rather than by the samples.
    private mtd readCaptionTracks(source: *ByteSource, budget: *u64)->Array!{Subtitle.Track} fail
    {
        const MaxCaptionBytes = 4 * 1024_u64
        var data:   Subtitle.CaptionData
        var times:  Array!{f64}
        var end:    f64
        var reader: SampleReader
        reader.samples = try .timedSamples(source.size())
        for sample, index in reader.samples
        {
            data.picture = cast(u32, times.count)
            times.add(cast(f64, sample.start) / .timescale)
            end = Math.max(end, cast(f64, sample.end) / .timescale)
            if sample.size < BoxHeaderSize or sample.size > MaxCaptionBytes
            {
                continue
            }

            try spendTextBytes(budget, sample.size)
            let bytes = try reader.read(source, index, sample.size)
            var at    = 0_u64
            while at + BoxHeaderSize <= bytes.count
            {
                let size = cast(u64, Math.make32(bytes[at], bytes[at + 1], bytes[at + 2], bytes[at + 3]))
                let kind = Math.make32(bytes[at + 4], bytes[at + 5], bytes[at + 6], bytes[at + 7])
                if size < BoxHeaderSize or size > bytes.count - at
                {
                    break
                }

                if kind == FirstFieldId or kind == SecondFieldId
                {
                    data.addFieldPairs(kind == FirstFieldId ? .FirstField : .SecondField, bytes[at + BoxHeaderSize until at + size])
                }

                at += size
            }
        }

        return data.decode(times.toSlice(), end)
    }

    // Places the cues of a caption track on the timeline of the reader, through the edits of the track.
    private mtd buildCaptions(source: *ByteSource, movieTimescale: u32, movieOrigin: f64, budget: *u64)->Array!{Subtitle.Track} fail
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

        var result: #returntype
        let tracks = try .readCaptionTracks(source, budget)
        for ref track in tracks
        {
            if track.cues.count > MaxTextPlacements / segments.count
            {
                fail UnsupportedFormatError{"MP4 text track has too many edits"}
            }

            var placed: Subtitle.Track = Subtitle.Track.create(track.displayName(), .properties.language.toString(), .ClosedCaption)
            for segment in segments where not segment.isEmpty and segment.isPaced
            {
                let origin = movieOrigin + segment.movieStart
                for ref cue, index in track.cues
                {
                    let start = Math.max(cue.startSeconds - segment.mediaStart, 0.0)
                    let end   = Math.min(cue.endSeconds - segment.mediaStart, segment.duration)
                    if end > start and origin + end > 0
                    {
                        let text = track.cueContent(index)
                        try spendTextBytes(budget, text.count)
                        placed.addCue(Math.max(origin + start, 0.0), origin + end, text)
                    }
                }
            }

            placed.sortCues()
            result.add(#move placed)
        }

        return result
    }

    // Builds the subtitle track these samples describe.
    private mtd buildSubtitles(source: *ByteSource, movieTimescale: u32, movieOrigin: f64, budget: *u64)->Subtitle.Track fail
    {
        let placed = try .readPlacedText(source, movieTimescale, movieOrigin, budget)
        let format = .textKind == .WebVtt ? Subtitle.Format.WebVtt : .textKind == .Ttml ? .Ttml : .TimedText

        var result: #returntype = Subtitle.Track.create(.properties.title.toString(), .properties.language.toString(), format)
        for _ in placed.text.discarded
        {
            result.noteDiscardedCue()
        }

        for placement in placed.placements
        {
            let cue     = ref placed.text.cues[placement.cue]
            let payload = cue.payload.toString()
            if .textKind == .WebVtt
            {
                result.addWebVttCue(placement.start, placement.end, payload, cue.identifier.toString(), cue.settings.toString())
            }
            else
            {
                result.addCue(placement.start, placement.end, payload)
            }
        }

        result.sortCues()
        return result
    }

    // Writes the setup of the subtitle pictures the way a VobSub index states it.
    private mtd const subpictureIndex()->Array!{u8}
    {
        var text  = Format.toString("size: %x%\npalette:", .headerWidth, .headerHeight)
        let count = .subpictureSetup.count / 4
        for index in Math.min(count, 16_u64)
        {
            // A zero byte, then luma, red and blue chroma.
            let color = Subtitle.colorOfYCbCr(.subpictureSetup[index * 4 + 1], .subpictureSetup[index * 4 + 3], .subpictureSetup[index * 4 + 2], 255, false)
            let bytes = cast([*] const u8, ref color)
            text += Format.toString(index ? ", %{X02}%{X02}%{X02}" : " %{X02}%{X02}%{X02}", bytes[0], bytes[1], bytes[2])
        }

        var result: #returntype
        result.add(text.toSlice())
        return result
    }

    // Lists the subtitle pictures of this track. Its first edit places them on the movie.
    private mtd buildPictureSubtitles(source: *ByteSource, movieTimescale: u32, movieOrigin: f64)->Subtitle.PictureTrack fail
    {
        if not .timescale
        {
            fail InvalidFormatError{"MP4 subtitle picture track has no media timescale"}
        }

        var origin = movieOrigin
        for segment in try readEditSegments(source, .editList, movieTimescale, .timescale) where not segment.isEmpty
        {
            origin += segment.movieStart - segment.mediaStart
            break
        }

        var result: #returntype
        result.name     = String.from(.properties.title)
        result.language = String.from(.properties.language)
        result.format   = .VobSub
        result.path     = String.from(source.path())
        result.setup    = .subpictureIndex()

        var budget = MaxPictureCueBytes
        var reader: SampleReader
        reader.samples = try .timedSamples(source.size())
        for sample, index in reader.samples
        {
            if sample.size > budget
            {
                fail UnsupportedFormatError{"MP4 subtitle picture track exceeds the supported size"}
            }

            budget -= sample.size
            let bytes = try reader.read(source, index, sample.size)
            let start = cast(f64, sample.start) / .timescale
            let end   = cast(f64, sample.end) / .timescale
            discard result.addPacket(bytes, sample.offset, sample.size, origin + start, end - start)
        }

        result.closeCues()
        return result
    }
}

impl Layout
{
    // Keeps a text track whose samples can still be indexed within the bounds of one file.
    mtd addTextTrack(track: *Track)
        where ends .textTracks
    {
        if .textTracks.count >= MaxTextTracks or track.sizes.count > MaxTextSamples - .textSampleCount
        {
            return
        }

        .textSampleCount += track.sizes.count
        .textTracks.add(#move deref track)
    }

    // Reports whether another track names this one as its chapter list.
    mtd const holdsChapters(trackId: u32)->bool => Slice.contains(.chapterTrackIds.toSlice(), trackId)

    // Reports whether `track` is offered as subtitles.
    private mtd const holdsSubtitles(track: *const Track)->bool => track.textKind != .QuickTime and
                                                                   track.textKind != .DvdPicture and
                                                                   track.textKind != .Captions and
                                                                   not .holdsChapters(track.id)
}

impl Decoder
{
    // Returns the reader's time at the start of the movie timeline, in seconds.
    //
    // `videoOrigin` is the media time of the first picture, which is where the reader's timeline
    // starts. Pictures cut by their edit list start where it shows the first one.
    mtd const movieOrigin(source: *ByteSource, layout: *Layout, videoOrigin: s64)->f64
    {
        if not layout.hasVideo
        {
            return 0
        }

        if not .editedPictureRanks.isEmpty()
        {
            return -cast(f64, .editedStart) / layout.track.timescale
        }

        // Without an edit list the media time of a picture is also its movie time.
        let firstPicture = cast(f64, videoOrigin) / layout.track.timescale
        let edits        = catch readEditSegments(source, layout.track.editList, layout.movieTimescale, layout.track.timescale) orelse {}
        for edit in edits where not edit.isEmpty
        {
            return edit.mediaStart - edit.movieStart - firstPicture
        }

        return -firstPicture
    }

    // Reads every subtitle track of the movie, default ones first.
    mtd openSubtitles(source: *ByteSource, layout: *Layout, movieOrigin: f64, budget: *u64)
    {
        for wantDefault in [true, false]
        {
            for ref track in layout.textTracks where track.properties.isEnabled == wantDefault and layout.holdsSubtitles(track)
            {
                var subtitles = catch track.buildSubtitles(source, layout.movieTimescale, movieOrigin, budget)
                {
                    continue
                }

                .subtitleTracks.add(#move subtitles)
                .container.subtitleTracks.add(track.infoIndex)
            }
        }

        // Each channel of a caption track is a list of cues.
        for ref track in layout.textTracks where track.textKind == .Captions
        {
            var channels = catch track.buildCaptions(source, layout.movieTimescale, movieOrigin, budget) orelse {}
            for ref channel in channels
            {
                .subtitleTracks.add(#move deref channel)
                .container.subtitleTracks.add(track.infoIndex)
            }
        }

        // The captions of the pictures have no track of the container.
        for ref channel in .pictureCaptions
        {
            .subtitleTracks.add(#move deref channel)
        }

        .pictureCaptions.clear()
    }
}

impl Decoder
{
    // Lists the subtitle tracks stored as pictures, default ones first.
    mtd openPictureSubtitles(source: *ByteSource, layout: *Layout, movieOrigin: f64)
        where ends .container.pictureSubtitleTracks
        where ends .pictureSubtitles
    {
        for wantDefault in [true, false]
        {
            for ref track in layout.textTracks where track.properties.isEnabled == wantDefault and track.textKind == .DvdPicture
            {
                var pictures = catch track.buildPictureSubtitles(source, layout.movieTimescale, movieOrigin)
                {
                    continue
                }

                .pictureSubtitles.add(#move pictures)
                .container.pictureSubtitleTracks.add(track.infoIndex)
            }
        }
    }
}

impl Decoder
{
    // Reads the captions that the opened pictures hold. Only a film whose first pictures have some is read further.
    mtd readPictureCaptions(source: *ByteSource, track: *Track, samples: [..] const SampleEntry) fail
    {
        var captions: StoredCaptions
        captions.start(track.pictureKind(), track.videoConfig.toSlice())
        if captions.isOver or not .presentationTimescale
        {
            return
        }

        // The edits of the pictures say when each sample is first shown.
        var times: Array!{f64}
        times.resize(samples.count)
        times.fill(-1)
        for index in .presentationTimes.count
        {
            let sample = cast(u64, .video.sampleIndexAtRank(.pictureRank(index)))
            if sample < times.count and times[sample] < 0
            {
                times[sample] = cast(f64, .presentationTimes[index]) / .presentationTimescale
                if let second = .video.secondFieldAt(.pictureRank(index))
                {
                    times[deref second] = times[sample]
                }
            }
        }

        for sample, index in samples
        {
            if captions.isOver
            {
                return
            }

            let count = Math.min(sample.size, CaptionHeadBytes)
            try source.seek(sample.offset)
            captions.accept((try source.peek(count))[until count], times[index])
            if sample.fieldSize
            {
                let second = Math.min(sample.fieldSize, CaptionHeadBytes)
                try source.seek(sample.fieldOffset)
                captions.addPart((try source.peek(second))[until second])
            }
        }

        .pictureCaptions = captions.decode(0)
    }
}

impl IPictureSubtitleDecoder for Decoder
{
    mtd const impl pictureSubtitleTrackCount()->u32 => cast(u32, .pictureSubtitles.count)

    mtd const impl pictureSubtitleTrack(index: u32)->maybe *const Subtitle.PictureTrack => index < .pictureSubtitles.count ? ref .pictureSubtitles[index] : null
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
