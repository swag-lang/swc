//! Format: MPEG-2 transport stream reader, ISO/IEC 13818-1.
//! Supported: Packets of 188, 192, and 204 bytes, one program at a time, H.264/AVC, H.265/HEVC, VC-1, MPEG-1, and MPEG-2 pictures, ADTS and LATM AAC-LC and HE-AAC, AC-3, E-AC-3, DTS core, and MPEG Layer II and III sound, DVB and Blu-ray subtitle pictures, closed captions, teletext subtitles, pictures that go on in another codec, clock breaks, and lost packets.
//! Not supported: Scrambled programs, MPEG Layer I sound, and programs without pictures that get some later.
//! Role: This file indexes one program in a single pass over the file, or over its beginning, and drives the picture and sound decoders.
//
#global namespace MpegTs
#global internal

using Core, Core.Errors, Pixel, Audio

// How far to look for the program tables, which repeat several times a second.
private const MaxTableSearchBytes = 16 * 1024 * 1024_u64

// How far to look for the first packet.
private const FramingSearchBytes = 64 * 1024_u64

// The most sound tracks one program exposes, and the most subtitle streams.
private const MaxSoundTracks     = 64_u64
private const MaxSubtitleStreams = 64_u64

// How far before the end of a file to look for the time of its last pictures.
private const TailSearchBytes = 4 * 1024 * 1024_u64

// How often the pass over a file looks whether it is still wanted.
private const CancelCheckPackets = 4096_u32

// How many pictures lie between two marks of an index.
private const MarkInterval = 64_u64

// The clock of the stream at one indexed picture.
struct ClockMark
{
    offset: u64     // Where the picture starts in the elementary stream.
    time:   s64     // On the timeline of the index.
    shift:  s64     // Distance from the clock of the stream to that timeline.
}

impl ClockMark
{
    // Returns the 33-bit counter that the stream stated for the picture.
    mtd const raw()->u64 => cast(u64, (.time - .shift) & (ClockModulo - 1))
}

// One program, indexed by a single pass over a file, over its beginning or over another part of it.
#[Swag.NoCopy]
struct StreamIndex
{
    framing:  Framing
    table:    ProgramTable
    options:  IndexOptions
    isPrefix: bool     // More of the file follows, which is not indexed.
    begin:    u64      // Where the index starts. It starts and ends in the middle of the file when `limit` is set.
    limit:    u64
    number:   u32     // Number of the program.
    cancel:   maybe *u32
    shift:    s64     // Distance from the first clock of the program to the timeline.

    layout:     ElementaryLayout     // Bytes of the picture track, which `pictures` presents.
    pictures:   ByteSource
    video:      JoinedStream
    duration:   s64     // End of the last picture on the timeline.
    marks:      Array!{ClockMark}      // In decoding order: every one of a part, some of them otherwise.
    sounds:     Array!{SoundIndex}     // Sound files borrow the layouts: not resized once they are open.
    soundFiles: Array!{SoundFile}
    subtitles:  Array!{SubtitleIndex}      // Not resized either once their tracks are open.
    texts:      Array!{Subtitle.Track}     // Closed captions of the pictures, then pages of teletext.
    info:       StreamInfo
}

impl StreamIndex
{
    mtd build(source: *ByteSource, isPrefix: bool, options: IndexOptions, cancel: maybe *u32) fail
        where .cancel keeps cancel
    {
        .options  = options
        .isPrefix = isPrefix
        .cancel   = cancel
        let program = try .findProgram(source)
        let track   = program.pictureTrack()
        if not track
        {
            if .options.pictureOnly
            {
                fail UnsupportedFormatError{"MPEG transport stream program has no picture track"}
            }

            try .indexSounds(source, program)
            return
        }

        try .indexPictures(source, program, track)
    }

    // Reads the tables and chooses the program to index.
    private mtd findProgram(source: *ByteSource)->*const Program fail
    {
        try .findPackets(source)
        try .readTables(source)
        let result = try .selectProgram()
        .number = result.number
        return result
    }

    // Describes the tracks of the program that `build` would index, from the tables alone.
    mtd listTracks(source: *ByteSource)->Array!{TrackInfo} fail
    {
        var result: #returntype
        let program  = try .findProgram(source)
        let pictures = program.pictureTrack()
        for ref track in program.tracks
        {
            if result.count == MaxDescribedTracks
            {
                break
            }

            var info = TrackInfo{id: track.pid, codecId: track.name, language: track.language}
            if info.language.isEmpty() and track.services.count >= 3
            {
                // The first page or service of a subtitle stream starts with its language.
                info.language = Text.decode(track.services.toSlice()[until 3], .Windows1252)
            }

            switch track.codec
            {
            case .Sound:
                info.kind = .Sound
                info.setObstacle(.None)
                if track.isGuess
                {
                    if try .holdsSound(source, track)
                    {
                        info.codecId = String.from(soundName(track.encoding))
                    }
                    else
                    {
                        info.kind = track.part ? .Sound : .Other
                        info.setObstacle(.Codec)
                    }
                }

            case .Subtitle:
                info.kind = .Subtitle
                info.setObstacle(.None)

            case .Teletext:

                // The other pages are those of a magazine.
                var pages: Subtitle.TeletextDecoder
                info.kind = .Subtitle
                info.setObstacle(pages.open(track.services.toSlice()) ? .None : .Codec)

            case .Other:
                info.setObstacle(.Codec)

            default:
                info.kind      = .Picture
                info.isDefault = track == pictures
                info.setObstacle(not track.isSupportedPicture() ? .Codec : info.isDefault ? .None : .Unselected)
            }

            result.add(#move info)
        }

        return result
    }

    // Reads the first packets of a track to tell whether they hold the sound that its type suggests.
    private mtd holdsSound(source: *ByteSource, track: *const Track)->bool fail
    {
        const MaxProbedPackets = 65_536_u64

        var packets = .packetReader(source)
        var payload = PayloadReader{extension: track.part}
        for _ in MaxProbedPackets
        {
            let next = try packets.next(source)
            if not next.hasPacket
            {
                break
            }

            let packet = next.packet
            var span: PayloadSpan
            if packet.pid == track.pid and payload.accept(ref packet, packets.resyncs, ref span)
            {
                return startsLikeElementaryFrame(track.encoding, span.bytes)
            }
        }

        return false
    }

    private mtd findPackets(source: *ByteSource) fail
    {
        var head: Array!{u8}
        head.resize(Math.min(.endOf(source) - .begin, FramingSearchBytes))
        try source.readStored(.begin, head.toSlice())
        .framing = findFraming(head.toSlice(), searches: true)
        if not .framing.stride
        {
            fail InvalidFormatError{"MPEG transport stream has no synchronized packets"}
        }

        .framing.start += .begin
    }

    private mtd const endOf(source: *ByteSource)->u64 => .limit ? .limit : source.size()

    private mtd const packetReader(source: *ByteSource)->PacketReader =>
    {framing: .framing, storedSize: .endOf(source), position: .framing.start}

    private mtd readTables(source: *ByteSource) fail
    {
        var packets = .packetReader(source)
        packets.storedSize = Math.min(packets.storedSize, .begin + MaxTableSearchBytes)
        while not .table.isComplete()
        {
            let next = try packets.next(source)
            if not next.hasPacket
            {
                break
            }

            let packet = next.packet
            discard .table.accept(ref packet)
        }
    }

    private mtd const selectProgram()->*const Program fail
    {
        if .options.program
        {
            for ref program in .table.programs where program.number == .options.program and program.hasMap
            {
                return program
            }

            fail BadParameterError{"MPEG transport stream has no program with the requested number"}
        }

        // The first program a viewer would expect: one with pictures, decodable if possible.
        var result: maybe *const Program
        var best = 0_u32
        for ref program in .table.programs where program.hasMap and not program.isGone
        {
            let picture = program.pictureTrack()
            let value   = picture ? (picture.isSupportedPicture() ? 3_u32 : 2_u32) : cast(u32, program.hasSound())
            if value > best
            {
                result = program
                best   = value
            }
        }

        if not result
        {
            fail UnsupportedFormatError{"MPEG transport stream has no program with pictures or sound"}
        }

        return result
    }

    // Reads the whole file once and hands every payload of the program to its index.
    private mtd scan(source: *ByteSource, program: *const Program, picturePid: u32, pictures: maybe *PictureRuns, clock: *ProgramClock) fail
    {
        const PictureSlot  = 1_u8
        const SoundSlot    = 2_u8
        const SubtitleSlot = SoundSlot + cast(u8, MaxSoundTracks)

        var number   = program.number
        var clockPid = program.clockPid
        var slots: [PidCount] u8
        for ref track in program.tracks where track.codec == .Sound and not slots[track.pid] and .sounds.count < MaxSoundTracks
        {
            slots[track.pid] = SoundSlot + cast(u8, .sounds.count)
            var sound: SoundIndex
            sound.encoding          = track.encoding
            sound.language          = track.language
            sound.skipsFrames       = .options.pictureOnly
            sound.drivesClock       = not pictures and .sounds.isEmpty()
            sound.payload.extension = track.part
            sound.layout.extension  = track.part
            sound.layout.pid        = track.pid
            sound.layout.framing    = .framing
            .sounds.add(#move sound)
        }

        for ref track in program.tracks where (track.codec == .Subtitle or track.codec == .Teletext) and not slots[track.pid]
        {
            if .options.pictureOnly or .subtitles.count == MaxSubtitleStreams
            {
                break
            }

            slots[track.pid] = SubtitleSlot + cast(u8, .subtitles.count)
            var subtitle: SubtitleIndex
            subtitle.layout.pid     = track.pid
            subtitle.layout.framing = .framing
            subtitle.open(track, source.path())
            .subtitles.add(#move subtitle)
        }

        if pictures
        {
            slots[picturePid] = PictureSlot
            .layout.pid       = picturePid
            .layout.framing   = .framing
        }

        var pid     = picturePid
        let track   = program.pictureTrack()
        var codec   = track ? track.codec : TrackCodec.Other
        var packets = .packetReader(source)
        var payload: PayloadReader
        var epoch   = 0_u32
        var scanned = 0_u32
        for
        {
            let next = try packets.next(source)
            if not next.hasPacket
            {
                break
            }

            let packet = next.packet
            var span: PayloadSpan
            scanned += 1
            if scanned % CancelCheckPackets == 0
            {
                try checkCancelled(.cancel)
            }

            if packet.hasClock and packet.pid == clockPid and not packet.hasError
            {
                clock.observe(packet.clock, packet.discontinuity)
            }

            let slot = slots[packet.pid]
            if slot >= SubtitleSlot
            {
                let subtitle = ref .subtitles[slot - SubtitleSlot]
                if subtitle.payload.accept(ref packet, packets.resyncs, ref span)
                {
                    subtitle.accept(span, clock)
                }
            }
            else if slot >= SoundSlot
            {
                let sound = ref .sounds[slot - SoundSlot]
                if sound.payload.accept(ref packet, packets.resyncs, ref span)
                {
                    try sound.accept(span, clock)
                }
            }
            else if slot == PictureSlot and pictures
            {
                if not payload.accept(ref packet, packets.resyncs, ref span)
                {
                    continue
                }

                if not span.follows and .layout.count
                {
                    // Files joined end to end break the packet counter as a loss does. The new
                    // clock and the new PES packet tell that nothing is missing.
                    let isSplice = clock.current != epoch and span.startsUnit
                    try pictures.current().interrupt(not isSplice)
                }

                if span.startsUnit and span.hasTime
                {
                    pictures.current().addTime(clock.place(span.time, drives: true))
                }

                epoch = clock.current
                .layout.append(span)
                try pictures.current().accept(span.bytes)
            }
            else if .table.accept(ref packet)
            {
                number = try .followedProgram(number, codec)
                for ref known in .table.programs where known.number == number
                {
                    clockPid = known.clockPid
                    .followSounds(known, slots, packet.position)
                }

                let moved = try .movedPictures(number, pictures ? pid : NullPid, codec)
                if (moved.pid == pid and moved.codec == codec) or
                   not pictures or
                   (moved.pid != pid and slots[moved.pid])
                {
                    continue
                }

                slots[pid]       = 0
                slots[moved.pid] = PictureSlot
                try pictures.current().interrupt(payload.isUnfinished())
                payload = {}
                pid     = moved.pid
                .layout.moveTo(pid, packet.position)
                if moved.codec != codec
                {
                    codec = moved.codec
                    try pictures.start(codec, .layout.count)
                }
            }
        }

        .layout.storedSize = packets.storedSize
        for ref sound in .sounds
        {
            sound.layout.storedSize = packets.storedSize
            try sound.finish(clock)
        }

        for ref subtitle in .subtitles
        {
            subtitle.layout.storedSize = packets.storedSize
            if not .isPrefix
            {
                subtitle.finish()
            }
        }

        if not pictures
        {
            return
        }

        try pictures.current().interrupt(payload.isUnfinished() or packets.endsInsidePacket())
        if not pictures.firstUsed()
        {
            if payload.isScrambled
            {
                fail UnsupportedFormatError{"MPEG transport stream program is scrambled"}
            }

            if pictures.droppedCount()
            {
                fail UnsupportedFormatError{"MPEG transport stream has no intact random access picture"}
            }

            fail InvalidFormatError{"MPEG transport stream program has no coded picture"}
        }
    }

    // Returns the program that goes on with the selected one: itself, or the one that replaces it, with
    // pictures of the same codec if possible. A recorder or a splice can renumber it.
    private mtd const followedProgram(number: u32, codec: TrackCodec)->u32 fail
    {
        var isComplete = true
        var result     = number
        var other      = number
        for ref program in .table.programs
        {
            if program.number == number and not program.isGone
            {
                return number
            }

            if program.isGone
            {
                continue
            }

            // Its map can come later.
            isComplete = isComplete and program.hasMap
            let track = program.pictureTrack()
            if result == number and
               program.hasMap and
               (track ? track.codec == codec : codec == .Other and program.hasSound())
            {
                result = program.number
            }
            else if other == number and
                    codec != .Other and
                    program.hasMap and
                    track and
                    track.isSupportedPicture()
            {
                other = program.number
            }
        }

        if result == number and isComplete
        {
            if other != number
            {
                return other
            }

            fail UnsupportedFormatError{"MPEG transport stream replaces its program"}
        }

        return result
    }

    // Moves the sounds whose packets are no longer in `program` to a track of the same codec there.
    private mtd followSounds(program: *const Program, slots: [..] u8, position: u64)
    {
        for ref sound in .sounds
        {
            let pid = sound.layout.lastPid()
            var isThere: bool
            var next:    maybe *const Track
            for ref track in program.tracks where track.codec == .Sound and track.part == sound.layout.extension
            {
                isThere = isThere or track.pid == pid
                let isSame = track.encoding == sound.encoding or (track.encoding == .Mp3 and sound.encoding == .Mp2)
                if isSame and
                   not slots[track.pid] and
                   (not next or (next.language != sound.language and track.language == sound.language))
                {
                    next = track
                }
            }

            if isThere or not next
            {
                continue
            }

            // What the last packet left open is cut there.
            slots[next.pid] = slots[pid]
            slots[pid]      = 0
            sound.payload   = {extension: next.part, isBroken: true}
            sound.layout.moveTo(next.pid, position)
        }
    }

    // Returns where the pictures of the selected program, found in track `picturePid` so far, go on, and in
    // which codec. Fails when it no longer is what the index was started for.
    private mtd const movedPictures(number, picturePid: u32, codec: TrackCodec)->struct { pid: u32, codec: TrackCodec } fail
    {
        for ref program in .table.programs where program.number == number and not program.isGone
        {
            for ref track in program.tracks where track.pid == picturePid and track.codec == codec
            {
                return {picturePid, codec}
            }

            // A radio program between two others has no pictures for a while.
            let track = program.pictureTrack()
            if track
            {
                if track.codec != codec and (codec == .Other or not track.isSupportedPicture())
                {
                    fail UnsupportedFormatError{"MPEG transport stream changes the codec of its pictures"}
                }

                return {track.pid, track.codec}
            }
        }

        return {picturePid, codec}
    }

    private mtd indexPictures(source: *ByteSource, program: *const Program, track: *const Track) fail
    {
        var clock:    ProgramClock
        var captions: Subtitle.CaptionData
        var index:    PictureRuns

        // A part around one time is only there to show a picture.
        if not .options.pictureOnly and not .limit
        {
            index.captions = ref captions
        }

        try index.start(track.codec, 0)
        try .scan(source, program, track.pid, ref index, ref clock)
        index.finish(isPart: .limit != 0, isPrefix: .isPrefix)
        let run = index.firstUsed()
        if not run
        {
            fail InvalidFormatError{"MPEG transport stream prefix holds no whole group of pictures"}
        }

        try index.resolveTimes(ref clock, ref .marks, .limit ? 1 : MarkInterval)
        let shown = index.shown()
        if not shown.count
        {
            fail InvalidFormatError{"MPEG transport stream program shows no picture"}
        }

        var rate = try frameRateOf(shown.count, shown.last - shown.first, run.index.parser!.frameRate())
        .shift    = clock.epochs[0].shift
        .duration = shown.last + cast(s64, Math.round(cast(f64, ClockRate) / rate.framesPerSecond()))
        .pictures = try source.openLayout(ref .layout, .ReadWrite | .Delete)
        .texts    = captions.decode(index.displaySeconds().toSlice(), .endInSeconds())
        try .video.open(ref index, isPart: .limit != 0)
        if .video.hasFields
        {
            // Two pictures make a frame, which lasts twice as long.
            let span = .video.presentationTimeAtRank(.video.count - 1) - .video.presentationTimeAtRank(0)
            rate = try frameRateOf(.video.count, span, .video.runs.count == 1 ? try Hevc.frameRateOfFields(rate) : rate)
        }

        let width   = .video.width()
        let height  = .video.height()
        let display = .video.displaySize(width, height)
        .info.width         = width
        .info.height        = height
        .info.displayWidth  = display.width
        .info.displayHeight = display.height
        .info.frameRate     = rate
        .info.frameCount    = .video.count
        .info.codecName     = run.codecName()
        try .openSounds(source, ref clock)
        for ref subtitle in .subtitles
        {
            subtitle.placeCues(ref clock)
            subtitle.takePages(ref clock, .endInSeconds(), ref .texts)
        }
    }

    // Opens a program without pictures: its sound is its whole content.
    private mtd indexSounds(source: *ByteSource, program: *const Program) fail
    {
        var clock: ProgramClock
        try .scan(source, program, NullPid, null, ref clock)
        var hasSound = false
        for ref sound in .sounds where sound.isPlayable()
        {
            hasSound = true
            break
        }

        if not hasSound
        {
            fail UnsupportedFormatError{"MPEG transport stream has no pictures and no sound in a supported codec"}
        }

        clock.close()
        .info.codecName = "MPEG transport stream audio"
        try .openSounds(source, ref clock)
        .shift = clock.epochs[0].shift
        for ref sound in .soundFiles
        {
            let end = sound.timelineStartSeconds() + cast(f64, sound.durationInSeconds())
            .duration = Math.max(.duration, cast(s64, end * cast(f64, ClockRate)))
        }

        for ref subtitle in .subtitles
        {
            subtitle.placeCues(ref clock)
            subtitle.takePages(ref clock, .endInSeconds(), ref .texts)
        }
    }

    // Opens the tracks that hold sound. They read the file by themselves, so there are none
    // when the stream comes from memory.
    private mtd openSounds(source: *ByteSource, clock: *const ProgramClock) fail
    {
        let path = source.path()
        for ref sound in .sounds
        {
            if path.count and sound.isPlayable()
            {
                .soundFiles.add(try sound.openSound(path, clock))
            }

            sound.packets.free()
            sound.anchors.free()
            sound.held.free()
        }
    }

    // Returns when the last pictures of `source` end, from the last time their track states.
    mtd estimateEnd(source: *ByteSource)->f64 fail
    {
        let tail    = Math.min(source.size() - .framing.start, TailSearchBytes)
        let pid     = .info.frameCount ? .layout.lastPid() : .sounds[0].layout.lastPid()
        var packets = .packetReader(source)
        var payload: PayloadReader
        var last    = Swag.S64.Min
        packets.position += (source.size() - .framing.start - tail) / .framing.stride * .framing.stride
        for
        {
            let next = try packets.next(source)
            if not next.hasPacket
            {
                break
            }

            let packet = next.packet
            var span: PayloadSpan
            if packet.pid != pid or not payload.accept(ref packet, packets.resyncs, ref span)
            {
                continue
            }

            if span.startsUnit and span.hasTime
            {
                // The timeline starts at zero, whatever the clock said there.
                let time = (cast(s64, span.time) + .shift) & (ClockModulo - 1)
                last = Math.max(last, time)
            }
        }

        if last < 0
        {
            return 0
        }

        // The clock starts over every 26.5 hours. The size of the file tells how often it did.
        let share    = cast(f64, source.size() - .framing.start) / cast(f64, .layout.storedSize - .framing.start)
        let expected = cast(f64, .duration) * share
        let turns    = Math.round((expected - cast(f64, last)) / cast(f64, ClockModulo))
        let end      = cast(f64, last) + Math.max(turns, 0) * cast(f64, ClockModulo)
        let period   = .info.frameRate.isValid() ? 1 / .info.frameRate.framesPerSecond() : 0
        return end / cast(f64, ClockRate) + period
    }

    // Returns the mark of the picture shown at `time`, in an index that has one for every picture.
    mtd const markAt(time: s64)->ClockMark
    {
        for mark in .marks where mark.time == time
        {
            return mark
        }

        return .marks[0]
    }

    // Finds the picture stored shortly after packet `position` that states the 33-bit time `raw`, and
    // reports whether this index has it.
    mtd const findPicture(position, raw: u64)->struct { rank: u64, isFound: bool }
    {
        if .marks.isEmpty() or position >= .layout.storedSize
        {
            return {0, false}
        }

        let offset = .layout.offsetBefore(position)
        var low    = 0_u64
        var high   = .marks.count
        while low < high
        {
            let middle = low + (high - low) / 2
            if .marks[middle].offset <= offset
            {
                low = middle + 1
            }
            else
            {
                high = middle
            }
        }

        // The place is not exact, and the clock can break between it and the picture. The other clocks can
        // give a picture the same time: the right one is stored near the place.
        let nearest = 0.4 * cast(f64, ClockRate) / .info.frameRate.framesPerSecond()
        var result: #returntype
        var away    = Swag.U64.Max
        for index in low - Math.min(low, 1) until Math.min(low + 1, .marks.count)
        {
            let mark = ref .marks[index]
            let time = mark.time + ProgramClock.distance(mark.raw(), raw)
            let rank = .frameAtTime((cast(f64, time) + nearest) / cast(f64, ClockRate))
            if rank < .info.frameCount and Math.abs(cast(f64, .video.presentationTimeAtRank(rank) - time)) <= nearest
            {
                let start    = .markBefore(time).offset
                let distance = start > offset ? start - offset : offset - start
                if distance < away
                {
                    result = {rank, true}
                    away   = distance
                }
            }
        }

        return result
    }

    // Returns the last mark at `time` or before it.
    private mtd const markBefore(time: s64)->ClockMark
    {
        var low  = 0_u64
        var high = .marks.count
        while low + 1 < high
        {
            let middle = low + (high - low) / 2
            if .marks[middle].time <= time
            {
                low = middle
            }
            else
            {
                high = middle
            }
        }

        return .marks[low]
    }

    // Returns the subtitle track at `index` in the order of the streams, or `null` past the end.
    mtd const subtitleTrack(index: u32)->maybe *const Subtitle.PictureTrack
    {
        var rank = cast(u64, index)
        for ref subtitle in .subtitles
        {
            if rank < subtitle.tracks.count
            {
                return ref subtitle.tracks[rank]
            }

            rank -= subtitle.tracks.count
        }

        return null
    }

    mtd const subtitleTrackCount()->u32
    {
        var result = 0_u64
        for ref subtitle in .subtitles
        {
            result += subtitle.tracks.count
        }

        return cast(u32, result)
    }

    // The program tables list no picture track.
    mtd const holdsSoundAlone()->bool => .table.isComplete() and not .info.frameCount and not .soundFiles.isEmpty()

    mtd const endInSeconds()->f64        => cast(f64, .duration) / cast(f64, ClockRate)
    mtd const syncRankAt(rank: u64)->u64 => rank >= .info.frameCount ? .info.frameCount : Math.min(.video.syncRankAt(rank), .info.frameCount)

    mtd const frameTimestamp(rank: u64)->f64
    {
        return rank < .info.frameCount ? cast(f64, .video.presentationTimeAtRank(rank)) / cast(f64, ClockRate) : .endInSeconds()
    }

    mtd const frameAtTime(seconds: f64)->u64
    {
        let target = seconds * cast(f64, ClockRate)
        if not .info.frameCount or target >= cast(f64, .duration)
        {
            return .info.frameCount
        }

        var low  = 0_u64
        var high = .info.frameCount
        while low < high
        {
            let middle = low + (high - low) / 2
            if cast(f64, .video.presentationTimeAtRank(middle)) <= target
            {
                low = middle + 1
            }
            else
            {
                high = middle
            }
        }

        return low ? low - 1 : 0
    }
}

// Returns the rate of `count` pictures whose first and last times are `span` clock ticks apart.
private func frameRateOf(count: u64, span: s64, declared: FrameRate)->FrameRate fail
{
    let intervals = count - 1
    if not intervals or span <= 0
    {
        return declared.isValid() ? declared : try FrameRate.create(25, 1)
    }

    // Times are rounded to a tick. A usual rate that explains them within that rounding is the
    // rate the stream was made at.
    let usual: [9] FrameRate = [
        declared,
        try FrameRate.create(24_000, 1001), try FrameRate.create(24, 1), try FrameRate.create(25, 1),
        try FrameRate.create(30_000, 1001), try FrameRate.create(30, 1), try FrameRate.create(50, 1),
        try FrameRate.create(60_000, 1001), try FrameRate.create(60, 1)]
    for rate in usual where rate.isValid()
    {
        let expected = cast(f64, intervals) * cast(f64, ClockRate) / rate.framesPerSecond()
        if Math.abs(expected - cast(f64, span)) <= 1.5
        {
            return rate
        }
    }

    // Halve both terms until they fit, which keeps far more precision than the times have.
    var numerator   = intervals * ClockRate
    var denominator = cast(u64, span)
    let divisor     = cast(u64, try Math.gcd(cast(s64, numerator), cast(s64, denominator)))
    numerator   /= divisor
    denominator /= divisor
    while numerator > Swag.U32.Max or denominator > Swag.U32.Max
    {
        numerator   >>= 1
        denominator >>= 1
    }

    return try FrameRate.create(cast(u32, numerator), Math.max(cast(u32, denominator), 1))
}

// Reads one program of a transport stream. The pictures of a long file are available before all of
// it has been read.
#[Swag.NoCopy, Swag.ReflectPublic]
struct Decoder
{
    options:  IndexOptions
    index:    ProgressiveIndex!{StreamIndex}
    nearby:   NearbyIndex
    inNearby: bool     // The next picture comes from the part around a time, not from the index.
}

impl Decoder
{
    // Returns the index that decodes the next picture.
    private mtd decoding()->*StreamIndex => .inNearby ? unwrap .nearby.part : .index.decoding()

    // Finds the picture at `seconds` past what is indexed. Returns false when the index has it.
    private mtd findNearby(source: *ByteSource, seconds: f64, picture: *NearbyPicture)->bool fail
    {
        let window = .index.latest()
        if .index.frameCount() or seconds < window.endInSeconds() or not window.info.frameCount
        {
            return false
        }

        let duration = .index.durationInSeconds()
        let wanted   = cast(s64, Math.min(seconds, duration) * cast(f64, ClockRate))
        deref picture = try .nearby.find(source, window, wanted, cast(s64, duration * cast(f64, ClockRate)), ref .index.cancel)
        return true
    }
}

impl IDecoder for Decoder
{
    mtd impl format()->StreamFormat => {"MPEG transport stream", ".ts;.m2ts;.mts;.m2t"}

    mtd impl open(source: *ByteSource)->StreamInfo fail
    {
        try .index.open(source, .options)
        return .index.streamInfo()
    }

    mtd impl seekFrame(_: *ByteSource, index: u64) fail
    {
        .inNearby = false
        let stream = try .index.select(index)
        stream.video.seekTo(index)
    }

    mtd impl decodeFrame(_: *ByteSource, target: *Image) fail
    {
        let stream = .decoding()
        try stream.video.decodeNext(ref stream.pictures, target)
    }

    mtd impl syncFrameAt(index: u64)->u64 => .index.syncRankAt(index)
}

impl IDeferredDecoder for Decoder
{
    mtd impl frameCount()->u64        => .index.frameCount()
    mtd impl frameRate()->FrameRate   => .index.frameRate()
    mtd impl durationInSeconds()->f64 => .index.durationInSeconds()
    mtd impl isIndexing()->bool       => .index.isGrowing()
    mtd impl waitForIndex() { .index.waitForIndex() }
    mtd impl requestCancel() { .index.requestCancel() }
}

impl ITrackListDecoder for Decoder
{
    mtd impl readTracks(source: *ByteSource)->Array!{TrackInfo} fail
    {
        var index: StreamIndex
        return try index.listTracks(source)
    }
}

impl IVideoSignatureProbe for Decoder
{
    mtd impl matchesSignature(bytes: [..] const u8)->bool => findFraming(bytes, searches: false).stride != 0
}

impl IPlanarDecoder for Decoder
{
    mtd impl hasPlanarFrames()->bool => .index.latest().info.frameCount != 0

    mtd impl decodeFramePlanes(_: *ByteSource, target: *PlanarFrame) fail
    {
        let stream = .decoding()
        try stream.video.decodeNextPlanes(ref stream.pictures, target)
    }
}

impl IDeepDecoder for Decoder
{
    mtd impl decodeFrameDeep(_: *ByteSource, target: *DeepFrame) fail
    {
        let stream = .decoding()
        try stream.video.decodeNextDeep(ref stream.pictures, target)
    }
}

impl IAudioDecoder for Decoder
{
    mtd impl audioTrackCount()->u32 => cast(u32, .index.latest().soundFiles.count)

    mtd impl audioTrack(index: u32)->maybe *const SoundFile
    {
        let stream = .index.latest()
        return index < stream.soundFiles.count ? ref stream.soundFiles[index] : null
    }
}

impl IPictureSubtitleDecoder for Decoder
{
    mtd const impl pictureSubtitleTrackCount()->u32 => .index.latest().subtitleTrackCount()
    mtd const impl pictureSubtitleTrack(index: u32)->maybe *const Subtitle.PictureTrack => .index.latest().subtitleTrack(index)
}

impl ISubtitleDecoder for Decoder
{
    mtd const impl subtitleTrackCount()->u32 => cast(u32, .index.latest().texts.count)

    mtd const impl subtitleTrack(index: u32)->maybe *const Subtitle.Track
    {
        let stream = .index.latest()
        return index < stream.texts.count ? ref stream.texts[index] : null
    }
}

impl IPictureOnlyDecoder for Decoder
{
    mtd impl skipOtherTracks() { .options.pictureOnly = true }
}

impl ITimedDecoder for Decoder
{
    mtd impl frameTimestamp(index: u64)->f64 => .index.frameTimestamp(index)
    mtd impl frameAtTime(seconds: f64)->u64  => .index.frameAtTime(seconds)
}

impl ITimeSeekDecoder for Decoder
{
    mtd impl seekTime(source: *ByteSource, seconds: f64, position: *FramePosition)->bool fail
    {
        var picture: NearbyPicture
        if not try .findNearby(source, seconds, ref picture)
        {
            return false
        }

        picture.part!.video.seekTo(picture.rank)
        .inNearby = true
        let time = cast(f64, picture.time) / cast(f64, ClockRate)
        deref position = {.index.frameAtTime(time), time, true, picture.position, picture.raw}
        return true
    }

    mtd const impl resolvePosition(position: FramePosition)->FramePosition fail
    {
        var window = .index.latest()
        var found  = window.findPicture(position.storedAt, position.clock)
        if not found.isFound
        {
            if not try .index.checkComplete()
            {
                return position
            }

            // The last index can have come since.
            window = .index.latest()
            found  = window.findPicture(position.storedAt, position.clock)
        }

        // The picture can be missing from the index of the whole file. The one at its time stands for it.
        let rank = found.isFound ? found.rank : Math.min(window.frameAtTime(position.seconds), window.info.frameCount - 1)
        return {rank, window.frameTimestamp(rank), false}
    }
}

impl IKeyPictureDecoder for Decoder
{
    mtd impl seekKeyPicture(source: *ByteSource, seconds: f64)->bool fail
    {
        var picture: NearbyPicture
        if not try .findNearby(source, seconds, ref picture)
        {
            return false
        }

        // A part that starts with a gradual refresh has no such point.
        let part = unwrap picture.part
        var rank = picture.rank
        while rank and part.syncRankAt(rank) != rank
        {
            rank -= 1
        }

        part.video.seekTo(part.syncRankAt(rank) == rank ? rank : picture.rank)
        .inNearby = true
        return true
    }
}

impl IProgramDecoder for Decoder
{
    mtd impl selectProgram(number: u32) { .options.program = number }
    mtd const impl programCount()->u32 => cast(u32, .index.latest().table.programs.count)
    mtd const impl programNumber()->u32 => .index.latest().number

    mtd const impl program(index: u32)->ProgramInfo
    {
        let program = ref .index.latest().table.programs[index]
        with var result: #returntype
        {
            .number      = program.number
            .hasPictures = program.pictureTrack() != null
        }

        for ref track in program.tracks where track.codec == .Sound
        {
            result.soundTrackCount += 1
        }

        return result
    }
}
