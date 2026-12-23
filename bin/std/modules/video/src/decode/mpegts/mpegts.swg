//! Format: MPEG-2 transport stream reader, ISO/IEC 13818-1.
//! Supported: Packets of 188, 192, and 204 bytes, one program at a time, H.264/AVC, H.265/HEVC, VC-1, MPEG-1, and MPEG-2 pictures, ADTS and LATM AAC-LC and HE-AAC, AC-3, E-AC-3, DTS core, and MPEG Layer II and III sound, DVB and Blu-ray subtitle pictures, clock breaks, and lost packets.
//! Not supported: Scrambled programs, MPEG Layer I sound, teletext, and programs whose pictures change their codec.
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

// One program, indexed by a single pass over a file or over its beginning.
#[Swag.NoCopy]
struct StreamIndex
{
    framing:  Framing
    table:    ProgramTable
    options:  IndexOptions
    isPrefix: bool     // More of the file follows, which is not indexed.
    cancel:   maybe *u32
    shift:    s64     // Distance from the first clock of the program to the timeline.

    layout:     ElementaryLayout     // Bytes of the picture track, which `pictures` presents.
    pictures:   ByteSource
    video:      PictureStream
    duration:   s64     // End of the last picture on the timeline.
    sounds:     Array!{SoundIndex}     // Sound files borrow the layouts: not resized once they are open.
    soundFiles: Array!{SoundFile}
    subtitles:  Array!{SubtitleIndex}     // Not resized either once their tracks are open.
    info:       StreamInfo
}

impl StreamIndex
{
    mtd build(source: *ByteSource, isPrefix: bool, options: IndexOptions, cancel: maybe *u32) fail
    {
        .options  = options
        .isPrefix = isPrefix
        .cancel   = cancel
        try .findPackets(source)
        try .readTables(source)
        let program = try .selectProgram()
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

        // Every video codec enters the reader here.
        switch track.codec
        {
        case .Avc:
            var parser: AvcParser
            try .indexPictures(source, program, track.pid, ref parser)
            .info.codecName = "H.264 / AVC"

        case .Hevc:
            var parser: HevcParser
            try .indexPictures(source, program, track.pid, ref parser)
            .info.codecName = "H.265 / HEVC"

        case .Vc1:
            var parser: Vc1Parser
            try .indexPictures(source, program, track.pid, ref parser)
            .info.codecName = "VC-1"

        case .MpegVideo:
            var parser: Mpeg2Parser
            try .indexPictures(source, program, track.pid, ref parser)
            .info.codecName = Mpeg2.codecName(parser.sequence.isMpeg1)

        default:
            fail UnsupportedFormatError{"MPEG transport stream carries pictures in an unsupported video codec"}
        }
    }

    private mtd findPackets(source: *ByteSource) fail
    {
        var head: Array!{u8}
        head.resize(Math.min(source.size(), FramingSearchBytes))
        try source.readStored(0, head.toSlice())
        .framing = findFraming(head.toSlice(), searches: true)
        if not .framing.stride
        {
            fail InvalidFormatError{"MPEG transport stream has no synchronized packets"}
        }
    }

    private mtd const packetReader(source: *ByteSource)->PacketReader =>
    {framing: .framing, storedSize: source.size(), position: .framing.start}

    private mtd readTables(source: *ByteSource) fail
    {
        var packets = .packetReader(source)
        packets.storedSize = Math.min(packets.storedSize, MaxTableSearchBytes)
        var packet: Packet
        while not .table.isComplete() and try packets.next(source, ref packet)
        {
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
    private mtd scan(source: *ByteSource, program: *const Program, picturePid: u32, pictures: maybe *PictureIndex, clock: *ProgramClock) fail
    {
        const PictureSlot  = 1_u8
        const SoundSlot    = 2_u8
        const SubtitleSlot = SoundSlot + cast(u8, MaxSoundTracks)

        let number   = program.number
        var clockPid = program.clockPid
        var slots: [PidCount] u8
        for ref track in program.tracks where track.codec == .Sound and not slots[track.pid] and .sounds.count < MaxSoundTracks
        {
            slots[track.pid] = SoundSlot + cast(u8, .sounds.count)
            var sound: SoundIndex
            sound.encoding       = track.encoding
            sound.language       = track.language
            sound.skipsFrames    = .options.pictureOnly
            sound.drivesClock    = not pictures and .sounds.isEmpty()
            sound.layout.pid     = track.pid
            sound.layout.framing = .framing
            .sounds.add(#move sound)
        }

        for ref track in program.tracks where track.codec == .Subtitle and not slots[track.pid]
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
        let codec   = track ? track.codec : TrackCodec.Other
        var packets = .packetReader(source)
        var payload: PayloadReader
        var packet:  Packet
        var span:    PayloadSpan
        var epoch   = 0_u32
        var scanned = 0_u32
        while try packets.next(source, ref packet)
        {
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
                    try pictures.interrupt(not isSplice)
                }

                if span.startsUnit and span.hasTime
                {
                    pictures.addTime(clock.place(span.time, drives: true))
                }

                epoch = clock.current
                .layout.append(span)
                try pictures.accept(span.bytes)
            }
            else if .table.accept(ref packet)
            {
                for ref known in .table.programs where known.number == number
                {
                    clockPid = known.clockPid
                }

                let moved = try .movedPictures(number, pictures ? pid : NullPid, codec)
                if moved != pid and pictures and not slots[moved]
                {
                    slots[pid]   = 0
                    slots[moved] = PictureSlot
                    try pictures.interrupt(payload.isUnfinished())
                    payload = {}
                    pid     = moved
                    .layout.moveTo(pid, packet.position)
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

        try pictures.interrupt(payload.isUnfinished() or packets.endsInsidePacket())
        if not pictures.frames.count
        {
            if payload.isScrambled
            {
                fail UnsupportedFormatError{"MPEG transport stream program is scrambled"}
            }

            if pictures.dropped
            {
                fail UnsupportedFormatError{"MPEG transport stream has no intact random access picture"}
            }

            fail InvalidFormatError{"MPEG transport stream program has no coded picture"}
        }
    }

    // Returns where the pictures of the selected program, found in track `picturePid` so far, go on.
    // Fails when it no longer is what the index was started for.
    private mtd const movedPictures(number, picturePid: u32, codec: TrackCodec)->u32 fail
    {
        for ref program in .table.programs where program.number == number
        {
            if program.isGone
            {
                fail UnsupportedFormatError{"MPEG transport stream replaces its program"}
            }

            for ref track in program.tracks where track.pid == picturePid and track.codec == codec
            {
                return picturePid
            }

            // A radio program between two others has no pictures for a while.
            let track = program.pictureTrack()
            if track
            {
                if track.codec != codec
                {
                    fail UnsupportedFormatError{"MPEG transport stream changes the codec of its pictures"}
                }

                return track.pid
            }
        }

        return picturePid
    }

    private mtd indexPictures(source: *ByteSource, program: *const Program, pid: u32, parser: IPictureParser) fail
    {
        var clock: ProgramClock
        var index: PictureIndex
        index.parser = parser
        try .scan(source, program, pid, ref index, ref clock)
        if index.finish() and .isPrefix and not index.keepWholeGroups()
        {
            fail InvalidFormatError{"MPEG transport stream prefix holds no whole group of pictures"}
        }

        try index.settleTimes(ref clock)
        clock.close()
        index.resolveTimes(ref clock)

        var shownCount = 0_u64
        var first      = Swag.S64.Max
        var last       = Swag.S64.Min
        for ref frame in index.frames where frame.presentationTime != NoDisplaySampleTime
        {
            first      = Math.min(first, frame.presentationTime)
            last       = Math.max(last, frame.presentationTime)
            shownCount += 1
        }

        if not shownCount
        {
            fail InvalidFormatError{"MPEG transport stream program shows no picture"}
        }

        let rate = try frameRateOf(shownCount, last - first, parser.frameRate())
        .shift    = clock.epochs[0].shift
        .duration = last + cast(s64, Math.round(cast(f64, ClockRate) / rate.framesPerSecond()))
        .pictures = try source.openLayout(ref .layout, .ReadWrite | .Delete)
        try index.openStream(ref .video)

        let width   = .video.width()
        let height  = .video.height()
        let display = .video.displaySize(width, height)
        .info.width         = width
        .info.height        = height
        .info.displayWidth  = display.width
        .info.displayHeight = display.height
        .info.frameRate     = rate
        .info.frameCount    = shownCount
        try .openSounds(source, ref clock)
        for ref subtitle in .subtitles
        {
            subtitle.placeCues(ref clock)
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
        for ref subtitle in .subtitles
        {
            subtitle.placeCues(ref clock)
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
        var packets = .packetReader(source)
        var payload: PayloadReader
        var packet:  Packet
        var span:    PayloadSpan
        var last    = Swag.S64.Min
        packets.position += (source.size() - .framing.start - tail) / .framing.stride * .framing.stride
        while try packets.next(source, ref packet)
        {
            if packet.pid != .layout.pid or not payload.accept(ref packet, packets.resyncs, ref span)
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

        return last < 0 ? 0 : cast(f64, last) / cast(f64, ClockRate) + 1 / .info.frameRate.framesPerSecond()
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
    options: IndexOptions
    index:   ProgressiveIndex!{StreamIndex}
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
        let stream = try .index.select(index)
        stream.video.seekTo(index)
    }

    mtd impl decodeFrame(_: *ByteSource, target: *Image) fail
    {
        let stream = .index.decoding()
        try stream.video.decodeNext(ref stream.pictures, target)
    }

    mtd impl syncFrameAt(index: u64)->u64 => .index.syncRankAt(index)
}

impl IDeferredDecoder for Decoder
{
    mtd impl frameCount()->u64        => .index.frameCount()
    mtd impl frameRate()->FrameRate   => .index.frameRate()
    mtd impl durationInSeconds()->f64 => .index.durationInSeconds()
    mtd impl requestCancel() { .index.requestCancel() }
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
        let stream = .index.decoding()
        try stream.video.decodeNextPlanes(ref stream.pictures, target)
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

impl IPictureOnlyDecoder for Decoder
{
    mtd impl skipOtherTracks() { .options.pictureOnly = true }
}

impl ITimedDecoder for Decoder
{
    mtd impl frameTimestamp(index: u64)->f64 => .index.frameTimestamp(index)
    mtd impl frameAtTime(seconds: f64)->u64  => .index.frameAtTime(seconds)
}

impl IProgramDecoder for Decoder
{
    mtd impl selectProgram(number: u32) { .options.program = number }
    mtd const impl programCount()->u32 => cast(u32, .index.latest().table.programs.count)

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
