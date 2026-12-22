//! Format: MPEG-2 transport stream reader, ISO/IEC 13818-1.
//! Supported: Packets of 188, 192, and 204 bytes, one program at a time, H.264/AVC, H.265/HEVC, MPEG-1, and MPEG-2 pictures, ADTS and LATM AAC-LC, AC-3, E-AC-3, DTS core, and MPEG Layer II and III sound, clock breaks, and lost packets.
//! Not supported: VC-1 video, scrambled programs, HE-AAC and MPEG Layer I sound, subtitles, and programs whose pictures change their sequence parameters or their packet identifier.
//! Role: This file indexes one program in a single pass over the file and drives the picture and sound decoders.
//
#global namespace MpegTs
#global internal

using Core, Core.Errors, Pixel, Audio

// How far to look for the program tables, which repeat several times a second.
private const MaxTableSearchBytes = 16 * 1024 * 1024_u64

// How far to look for the first packet.
private const FramingSearchBytes = 64 * 1024_u64

// The most sound tracks one program exposes.
private const MaxSoundTracks = 64_u64

#[Swag.NoCopy, Swag.ReflectPublic]
struct Decoder
{
    framing:     Framing
    table:       ProgramTable
    wanted:      u32     // Program number to open, or zero for the first suitable one.
    pictureOnly: bool

    layout:     ElementaryLayout     // Bytes of the picture track, which `pictures` presents.
    pictures:   ByteSource
    video:      PictureStream
    shownCount: u64
    duration:   s64     // End of the last picture on the timeline.
    sounds:     Array!{SoundIndex}     // Sound files borrow the layouts: not resized once they are open.
    soundFiles: Array!{SoundFile}
    info:       StreamInfo
}

impl Decoder
{
    private mtd openStream(source: *ByteSource) fail
    {
        try .findPackets(source)
        try .readTables(source)
        let program = try .selectProgram()
        let track   = program.pictureTrack()
        if not track
        {
            if .pictureOnly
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
        if .wanted
        {
            for ref program in .table.programs where program.number == .wanted and program.hasMap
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
        const PictureSlot = 1_u8
        const SoundSlot   = 2_u8

        let number   = program.number
        let clockPid = program.clockPid
        var slots: [PidCount] u8
        for ref track in program.tracks where track.codec == .Sound and not slots[track.pid] and .sounds.count < MaxSoundTracks
        {
            slots[track.pid] = SoundSlot + cast(u8, .sounds.count)
            var sound: SoundIndex
            sound.encoding       = track.encoding
            sound.language       = track.language
            sound.skipsFrames    = .pictureOnly
            sound.drivesClock    = not pictures and .sounds.isEmpty()
            sound.layout.pid     = track.pid
            sound.layout.framing = .framing
            .sounds.add(#move sound)
        }

        if pictures
        {
            slots[picturePid] = PictureSlot
            .layout.pid       = picturePid
            .layout.framing   = .framing
        }

        var packets = .packetReader(source)
        var payload: PayloadReader
        var packet:  Packet
        var span:    PayloadSpan
        var epoch   = 0_u32
        while try packets.next(source, ref packet)
        {
            if packet.hasClock and packet.pid == clockPid and not packet.hasError
            {
                clock.observe(packet.clock, packet.discontinuity)
            }

            let slot = slots[packet.pid]
            if slot >= SoundSlot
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
                try .checkProgram(number, pictures ? picturePid : NullPid)
            }
        }

        .layout.storedSize = packets.storedSize
        for ref sound in .sounds
        {
            sound.layout.storedSize = packets.storedSize
            try sound.finish(clock)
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

    // Fails when the selected program no longer is what the index was started for.
    private mtd const checkProgram(number, picturePid: u32) fail
    {
        for ref program in .table.programs where program.number == number
        {
            if program.isGone
            {
                fail UnsupportedFormatError{"MPEG transport stream replaces its program"}
            }

            let track = program.pictureTrack()
            let pid   = track ? track.pid : NullPid
            if pid != picturePid
            {
                fail UnsupportedFormatError{"MPEG transport stream moves its pictures to another track"}
            }
        }
    }

    private mtd indexPictures(source: *ByteSource, program: *const Program, pid: u32, parser: IPictureParser) fail
    {
        var clock: ProgramClock
        var index: PictureIndex
        index.parser = parser
        try .scan(source, program, pid, ref index, ref clock)
        try index.settleTimes(ref clock)
        clock.close()
        index.resolveTimes(ref clock)

        var first = Swag.S64.Max
        var last  = Swag.S64.Min
        for ref frame in index.frames where frame.presentationTime != NoDisplaySampleTime
        {
            first       = Math.min(first, frame.presentationTime)
            last        = Math.max(last, frame.presentationTime)
            .shownCount += 1
        }

        if not .shownCount
        {
            fail InvalidFormatError{"MPEG transport stream program shows no picture"}
        }

        let rate = try frameRateOf(.shownCount, last - first, parser.frameRate())
        .duration = last + cast(s64, Math.round(cast(f64, ClockRate) / rate.framesPerSecond()))
        .pictures = try source.openLayout(ref .layout, .ReadWrite | .Delete)
        try parser.openStream(ref .video, #move index.frames)

        let width   = .video.width()
        let height  = .video.height()
        let display = .video.displaySize(width, height)
        .info.width         = width
        .info.height        = height
        .info.displayWidth  = display.width
        .info.displayHeight = display.height
        .info.frameRate     = rate
        .info.frameCount    = .shownCount
        try .openSounds(source, ref clock)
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

impl IDecoder for Decoder
{
    mtd impl format()->StreamFormat => {"MPEG transport stream", ".ts;.m2ts;.mts;.m2t"}

    mtd impl open(source: *ByteSource)->StreamInfo fail
    {
        try .openStream(source)
        return .info
    }

    mtd impl seekFrame(_: *ByteSource, index: u64) fail
    {
        if index >= .shownCount
        {
            fail BadParameterError{"MPEG transport stream frame index exceeds the frame count"}
        }

        .video.seekTo(index)
    }

    mtd impl decodeFrame(_: *ByteSource, target: *Image) fail => try .video.decodeNext(ref .pictures, target)
    mtd impl syncFrameAt(index: u64)->u64 => index >= .shownCount ? .shownCount : Math.min(.video.syncRankAt(index), .shownCount)
}

impl IVideoSignatureProbe for Decoder
{
    mtd impl matchesSignature(bytes: [..] const u8)->bool => findFraming(bytes, searches: false).stride != 0
}

impl IPlanarDecoder for Decoder
{
    mtd impl hasPlanarFrames()->bool => .shownCount != 0
    mtd impl decodeFramePlanes(_: *ByteSource, target: *PlanarFrame) fail => try .video.decodeNextPlanes(ref .pictures, target)
}

impl IAudioDecoder for Decoder
{
    mtd impl audioTrackCount()->u32 => cast(u32, .soundFiles.count)
    mtd impl audioTrack(index: u32)->maybe *const SoundFile => index < .soundFiles.count ? ref .soundFiles[index] : null
}

impl IPictureOnlyDecoder for Decoder
{
    mtd impl skipOtherTracks() { .pictureOnly = true }
}

impl ITimedDecoder for Decoder
{
    mtd impl frameTimestamp(index: u64)->f64 =>
        index < .shownCount ? cast(f64, .video.presentationTimeAtRank(index)) / cast(f64, ClockRate) : cast(f64, .duration) / cast(f64, ClockRate)

    mtd impl frameAtTime(seconds: f64)->u64
    {
        let target = seconds * cast(f64, ClockRate)
        if not .shownCount or target >= cast(f64, .duration)
        {
            return .shownCount
        }

        var low  = 0_u64
        var high = .shownCount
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

impl IProgramDecoder for Decoder
{
    mtd impl selectProgram(number: u32) { .wanted = number }
    mtd const impl programCount()->u32 => cast(u32, .table.programs.count)

    mtd const impl program(index: u32)->ProgramInfo
    {
        let program = ref .table.programs[index]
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
