//! Format: Pictures of a transport stream program, in one codec or in several that follow each other.
//! Supported: Any order of the codecs that the index reads. The pictures share one elementary stream and one timeline.
//! Not supported: Pictures that a later codec shows before the last one of an earlier codec. They are hidden.
//! Role: This file indexes a run of pictures for each codec, and decodes the runs one after the other.
//
#global namespace MpegTs
#global internal

using Core, Core.Errors, Pixel

// The index of pictures in one codec, up to where the program goes on in another one.
#[Swag.NoCopy]
struct PictureRun
{
    codec: TrackCodec
    index: PictureIndex

    // One of them reads the pictures, as `codec` says.
    avc:  maybe *AvcParser
    hevc: maybe *HevcParser
    vc1:  maybe *Vc1Parser
    mpeg: maybe *Mpeg2Parser
}

impl PictureRun
{
    mtd opDrop()
    {
        if .avc
        {
            Memory.delete(.avc)
        }

        if .hevc
        {
            Memory.delete(.hevc)
        }

        if .vc1
        {
            Memory.delete(.vc1)
        }

        if .mpeg
        {
            Memory.delete(.mpeg)
        }
    }

    // Every video codec enters the reader here.
    mtd open(codec: TrackCodec) fail
    {
        .codec = codec
        switch codec
        {
        case .Avc: let parser = Memory.new!{AvcParser}()
            .avc = parser
            .index.parser = parser

        case .Hevc: let parser = Memory.new!{HevcParser}()
            .hevc         = parser
            .index.parser = parser

        case .Vc1: let parser = Memory.new!{Vc1Parser}()
            .vc1 = parser
            .index.parser = parser

        case .MpegVideo: let parser = Memory.new!{Mpeg2Parser}()
            .mpeg         = parser
            .index.parser = parser

        default: fail UnsupportedFormatError{"MPEG transport stream carries pictures in an unsupported video codec"}
        }
    }

    mtd const codecName()->string
    {
        switch .codec
        {
        case .Avc:  return "H.264 / AVC"
        case .Hevc: return "H.265 / HEVC"
        case .Vc1:  return "VC-1"
        default:    return Mpeg2.codecName(.mpeg!.sequence.isMpeg1)
        }
    }
}

// The pictures of a program while it is read.
#[Swag.NoCopy]
struct PictureRuns
{
    runs:     Array!{*PictureRun}
    captions: maybe *Subtitle.CaptionData     // Numbers the pictures of all runs together.
}

impl PictureRuns
{
    mtd opDrop()
    {
        for run in .runs
        {
            Memory.delete(run)
        }
    }

    mtd const current()->*PictureIndex => ref .runs.back().index

    // Goes on in `codec` from offset `position` of the elementary stream. The index in progress must be interrupted.
    mtd start(codec: TrackCodec, position: u64) fail
        where ends .runs
    {
        var first: u64
        if not .runs.isEmpty()
        {
            let last = .current()
            discard last.finish()
            first = last.firstCaption + last.frames.count
            .captions?.keepPictures(first)
        }

        let run = Memory.new!{PictureRun}()
        .runs.add(run)
        try run.open(codec)
        run.index.captions          = .captions
        run.index.firstCaption      = first
        run.index.splitter.position = position
    }

    // Returns the first run that has pictures, or null.
    mtd const firstUsed()->maybe *PictureRun
    {
        for run in .runs where not run.index.frames.isEmpty()
        {
            return run
        }

        return null
    }

    mtd const droppedCount()->u64
    {
        var result: u64
        for run in .runs
        {
            result += run.index.dropped
        }

        return result
    }

    // Ends the last run. `isPart` says that its last picture can be cut, and `isPrefix` that its last group is.
    mtd finish(isPart, isPrefix: bool)
    {
        let last = .current()
        if isPart
        {
            last.leaveOutLast()
        }
        else if last.finish() and isPrefix
        {
            discard last.keepWholeGroups()
        }

        .captions?.keepPictures(last.firstCaption + last.frames.count)
    }

    // Moves every picture to the timeline of the program. The clock is closed on the way.
    mtd resolveTimes(clock: *ProgramClock, marks: *Array!{ClockMark}, interval: u64) fail
        where ends clock.epochs
        where ends marks
    {
        for run in .runs where not run.index.frames.isEmpty()
        {
            try run.index.settleTimes(clock)
        }

        clock.close()
        var last = Swag.S64.Min
        for run in .runs where not run.index.frames.isEmpty()
        {
            let before = last
            run.index.resolveTimes(clock, marks, interval)
            for ref frame in run.index.frames where frame.presentationTime != NoDisplaySampleTime
            {
                if frame.presentationTime <= before
                {
                    frame.presentationTime = NoDisplaySampleTime
                    continue
                }

                last = Math.max(last, frame.presentationTime)
            }
        }
    }

    // Returns how many pictures are shown, and the times of the first and of the last one.
    mtd const shown()->struct { count: u64, first, last: s64 }
    {
        var result = {count: 0_u64, first: Swag.S64.Max, last: Swag.S64.Min}
        for run in .runs
        {
            for ref frame in run.index.frames where frame.presentationTime != NoDisplaySampleTime
            {
                result.first = Math.min(result.first, frame.presentationTime)
                result.last  = Math.max(result.last, frame.presentationTime)
                result.count += 1
            }
        }

        return result
    }

    // Returns when each picture is shown, as [[PictureIndex.displaySeconds]] does for one run.
    mtd const displaySeconds()->Array!{f64}
    {
        var result: #returntype
        for run in .runs
        {
            result.add(run.index.displaySeconds().toSlice())
        }

        return result
    }
}

// The decoder of the pictures in one codec.
#[Swag.NoCopy]
private struct DecodedRun
{
    stream: PictureStream
    first:  u64     // Rank of its first picture.
    count:  u64
}

// Decodes the pictures of a program, whose ranks go on from one codec to the next.
#[Swag.NoCopy]
struct JoinedStream
{
    runs:      Array!{*DecodedRun}
    count:     u64      // Pictures of all runs.
    hasFields: bool     // Two coded pictures make a frame in one of the runs.
    current:   u64      // The run that decodes the next picture.
    next:      u64      // Rank of that picture.
}

impl JoinedStream
{
    mtd opDrop()
    {
        for run in .runs
        {
            Memory.delete(run)
        }
    }

    // Configures the decoders with the pictures of `source`, whose times are final. `isPart` says that the
    // second field of the last frame can be missing.
    mtd open(source: *PictureRuns, isPart: bool) fail
        where ends .runs
    {
        for run in source.runs
        {
            var shown: u64
            for ref frame in run.index.frames where frame.presentationTime != NoDisplaySampleTime
            {
                shown += 1
            }

            if not shown
            {
                continue
            }

            let opened = Memory.new!{DecodedRun}()
            .runs.add(opened)
            try run.index.openStream(ref opened.stream)
            if opened.stream.kind == PictureKind.Hevc and opened.stream.hevc.showsFields
            {
                .hasFields = true
                shown      = opened.stream.hevc.shownCount()
                let isLast = run == source.runs.back()
                if isPart and isLast and shown > 1 and opened.stream.hevc.endsWithField()
                {
                    shown -= 1
                }
            }

            opened.first = .count
            opened.count = shown
            .count       += shown
        }
    }

    // Returns the run that has the picture `rank`, or the last one past the end.
    private mtd const runAt(rank: u64)->u64
    {
        var index: u64
        while index + 1 < .runs.count and rank >= .runs[index + 1].first
        {
            index += 1
        }

        return index
    }

    // Returns the decoder that has the next picture, and counts that picture.
    private mtd advance()->*PictureStream
    {
        let index = .runAt(.next)
        if index != .current
        {
            .current = index
            .runs[index].stream.seekTo(.next - .runs[index].first)
        }

        .next += 1
        return ref .runs[index].stream
    }

    mtd seekTo(rank: u64)
    {
        let index = .runAt(rank)
        if index != .current
        {
            .current = index
        }

        .next = rank
        .runs[index].stream.seekTo(rank - .runs[index].first)
    }

    mtd const presentationTimeAtRank(rank: u64)->s64
    {
        let run = .runs[.runAt(rank)]
        return run.stream.presentationTimeAtRank(rank - run.first)
    }

    // Returns the first picture from `rank` on that decodes without another one, or the count without any.
    mtd const syncRankAt(rank: u64)->u64
    {
        for index in .runAt(rank) until .runs.count
        {
            let run  = .runs[index]
            let sync = run.stream.syncRankAt(Math.max(rank, run.first) - run.first)
            if sync < run.count
            {
                return run.first + sync
            }
        }

        return .count
    }

    mtd decodeNext(source: *ByteSource, target: *Image) fail             => try .advance().decodeNext(source, target)
    mtd decodeNextPlanes(source: *ByteSource, target: *PlanarFrame) fail => try .advance().decodeNextPlanes(source, target)
    mtd decodeNextDeep(source: *ByteSource, target: *DeepFrame) fail     => try .advance().decodeNextDeep(source, target)

    // The size of the first pictures. Those of another codec can have their own.
    mtd const width()->s32  => .runs[0].stream.width()
    mtd const height()->s32 => .runs[0].stream.height()

    mtd const displaySize(width, height: s32)->struct { width, height: s32 }
    {
        let size = .runs[0].stream.displaySize(width, height)
        return {size.width, size.height}
    }
}
