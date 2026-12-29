//! Format: Sound streams inside an MPEG program stream.
//! Supported: Linear PCM of DVD video, AC-3, DTS Core, MPEG Layer II and III, and ADTS AAC streams, aligned with the pictures across clock breaks and gaps.
//! Not supported: MPEG Layer I, which the audio module does not decode.
//! Role: This file turns one elementary sound stream into an indexed sound track.
//
#global #[Swag.StrictSafety]
#global namespace MpegPs
#global internal

using Core, Core.Errors, Audio

// Sound this far from where its stream states it is moved there. Anything nearer is the slack
// between the frames of a multiplex and its clock.
private const MaxDriftNanoseconds = 100_000_000_s64

// The longest silence one packet stands for, so that a long gap never needs one large buffer.
private const SilenceFrames = 4096_u64

// Bounds the index of a stream whose times leap forward again and again.
private const MaxPackets = 4 * 1_048_576_u64

// The most bytes to look through for the first frame of a stream cut from a longer one.
private const MaxLeadIn = 64 * 1024_u64

// Frames of linear PCM one packet of the index holds.
private const PcmPacketFrames = 960_u32

// The packets of one sound stream, on the timeline of the pictures.
struct SoundIndex
{
    encoding:   SoundFileEncoding
    format:     ElementaryFrame     // The first frame, which every other one has to match.
    config:     Array!{u8}
    packets:    Array!{SoundPacket}
    frameCount: u64
    start:      s64      // When the first sample is heard, in nanoseconds.
    isTimed:    bool     // The multiplex states times for the stream.
}

// The encodings a stream identifier can stand for. The frames themselves tell which it is.
private func candidateEncodings(streamId: u8)->[..] const SoundFileEncoding
{
    const Dolby: [1] SoundFileEncoding = [.Ac3]
    const Dts:   [1] SoundFileEncoding = [.Dts]
    const Mpeg:  [3] SoundFileEncoding = [.Mp2, .Mp3, .AacLc]
    if streamId >= CodeFirstAudio and streamId <= CodeLastAudio
    {
        return Mpeg
    }

    switch streamId & 0xF8
    {
    case SubstreamAc3: return Dolby
    case SubstreamDts: return Dts
    default: return []
    }
}

impl SoundIndex
{
    // Lists the frames of the stream `source` presents. Returns false when no encoding the audio
    // module decodes explains it.
    //
    // `shifts` turns the times of each clock into those of the pictures.
    mtd build(source: *ByteSource, layout: *const StreamLayout, shifts: [..] const s64)->bool fail
        where ends .packets
        where ends .config
        where ends source.window
    {
        if (layout.streamId & 0xF8) == SubstreamPcm
        {
            try .readPcm(layout, shifts)
            return .frameCount != 0
        }

        for encoding in candidateEncodings(layout.streamId)
        {
            .encoding = encoding
            let first = try .findFirst(source)
            if first == Swag.U64.Max
            {
                continue
            }

            try .readFrames(source, first, layout.marks.toSlice(), shifts)
            return .frameCount != 0
        }

        return false
    }

    // Finds the encoding of the stream from its first frames. Returns false when the audio module decodes none.
    mtd identify(source: *ByteSource, layout: *const StreamLayout)->bool fail
        where ends .config
        where ends source.window
    {
        if (layout.streamId & 0xF8) == SubstreamPcm
        {
            discard try dvdPcmFormat(layout.samples)
            .encoding = .PcmDvd
            return layout.count != 0
        }

        for encoding in candidateEncodings(layout.streamId)
        {
            .encoding = encoding
            if (try .findFirst(source)) != Swag.U64.Max
            {
                return true
            }
        }

        return false
    }

    // Reads the frame at `at`. Returns false when no whole one starts there.
    private mtd const frameAt(source: *ByteSource, at: u64, frame: *ElementaryFrame)->bool fail
    {
        if at >= source.size()
        {
            return false
        }

        try source.seek(at)
        let count = Math.min(ElementaryFrameHeaderBytes, source.remaining())
        let bytes = try source.peek(count)
        var refusal: Swag.Error
        deref frame = catch elementaryFrame(.encoding, bytes[until count]) into refusal orelse {}
        return not refusal.value() and frame.byteSize != 0 and frame.byteSize <= source.remaining()
    }

    // Finds a frame that another of the same kind follows, which chance bytes do not produce.
    private mtd findFirst(source: *ByteSource)->u64 fail
    {
        var frame, follower: ElementaryFrame
        for at in Math.min(source.size(), MaxLeadIn)
        {
            if not try .frameAt(source, at, ref frame)
            {
                continue
            }

            if frame.isExtension
            {
                continue
            }

            // The extensions of a frame come before the next one.
            var next    = at + frame.byteSize
            var isFrame = try .frameAt(source, next, ref follower)
            while isFrame and follower.isExtension
            {
                next    += follower.byteSize
                isFrame = try .frameAt(source, next, ref follower)
            }

            if next < source.size()
            {
                if not isFrame or not matches(frame, follower)
                {
                    continue
                }
            }

            .format = frame
            try source.seek(at)
            .config = try elementaryDecoderConfig(.encoding, try source.peek(Math.min(ElementaryFrameHeaderBytes, source.remaining())))
            return at
        }

        return Swag.U64.Max
    }

    private func matches(a, b: ElementaryFrame)->bool => a.sampleRate == b.sampleRate and a.channels == b.channels

    // Returns the last time stated up to `at` since the mark `next`, and moves past it.
    private func takeTime(marks: [..] const Mpeg2.TimeMark, shifts: [..] const s64, at: u64, next: *u64)->s64
    {
        var stated = NoDisplaySampleTime
        while (deref next) < marks.count and marks[deref next].offset <= at
        {
            let mark = marks[deref next]
            deref next += 1
            if mark.epoch < shifts.count and shifts[mark.epoch] != NoDisplaySampleTime
            {
                stated = mark.time + shifts[mark.epoch]
            }
        }

        return stated
    }

    // Cuts linear PCM, which has no frames of its own, into packets of one size.
    private mtd readPcm(layout: *const StreamLayout, shifts: [..] const s64) fail
    {
        let marks  = layout.marks.toSlice()
        let format = try dvdPcmFormat(layout.samples)
        .encoding          = .PcmDvd
        .isTimed           = marks.count != 0
        .format.sampleRate = format.sampleRate
        .format.channels   = format.channels
        .config.add(layout.samples)

        let groupBytes = format.groupBytes()
        var at         = 0_u64
        var markAt     = 0_u64
        while layout.count - at >= groupBytes
        {
            if .packets.count > MaxPackets
            {
                fail UnsupportedFormatError{"MPEG program stream sound exceeds 4194304 packets"}
            }

            let groups = Math.min((layout.count - at) / groupBytes, PcmPacketFrames / DvdPcmGroupFrames)
            let frames = cast(u32, groups) * DvdPcmGroupFrames
            let size   = groups * groupBytes
            if .place(takeTime(marks, shifts, at, ref markAt))
            {
                .packets.add({at, cast(u32, size), frames})
                .frameCount += frames
            }

            at += size
        }
    }

    private mtd readFrames(source: *ByteSource, first: u64, marks: [..] const Mpeg2.TimeMark, shifts: [..] const s64) fail
    {
        .isTimed = marks.count != 0
        var at     = first
        var markAt = 0_u64
        var frame: ElementaryFrame
        while at < source.size()
        {
            if .packets.count > MaxPackets
            {
                fail UnsupportedFormatError{"MPEG program stream sound exceeds 4194304 packets"}
            }

            if not try .frameAt(source, at, ref frame)
            {
                // Damaged bytes: the next frame is where its header says so.
                at += 1
                continue
            }

            if frame.isExtension and .packets.count
            {
                // It belongs to the packet that ends where it starts.
                let packet = .packets.backPtr()
                if packet.byteSize and packet.sourceOffset + packet.byteSize == at
                {
                    packet.byteSize += frame.byteSize
                }

                at += frame.byteSize
                continue
            }

            if .place(takeTime(marks, shifts, at, ref markAt))
            {
                // A voice decodes one format, so sound in another keeps its place in silence.
                if matches(frame, .format)
                {
                    .packets.add({at + frame.headerSize, frame.byteSize - frame.headerSize, frame.sampleFrames})
                }
                else
                {
                    .packets.add({0, 0, frame.sampleFrames})
                }

                .frameCount += frame.sampleFrames
            }

            at += frame.byteSize
        }
    }

    // Moves the end of the sound to where the next frame starts. Returns false for a frame that
    // sound already covers, which happens where a recording was joined.
    private mtd place(stated: s64)->bool
    {
        if stated == NoDisplaySampleTime
        {
            // The frames before the first stated time belong to a packet that was cut away.
            return .frameCount != 0 or not .isTimed
        }

        if not .frameCount
        {
            .start = stated
            return true
        }

        let rate  = cast(f64, .format.sampleRate)
        let end   = cast(f64, .start) + cast(f64, .frameCount) * cast(f64, Mpeg2.TimesPerSecond) / rate
        let drift = cast(f64, stated) - end
        if drift < -MaxDriftNanoseconds
        {
            return false
        }

        if drift > MaxDriftNanoseconds
        {
            var silence = cast(u64, Math.round(drift * rate / cast(f64, Mpeg2.TimesPerSecond)))
            while silence
            {
                let part = Math.min(silence, SilenceFrames)
                .packets.add({0, 0, cast(u32, part)})
                .frameCount += part
                silence     -= part
            }
        }

        return true
    }

    // Opens the track, with the first picture shown at `origin`. The layout has to outlive it.
    mtd const open(path: string, layout: IByteLayout, origin: s64)->SoundFile fail
    {
        var options: PacketStreamOptions
        options.layout      = layout
        options.speakerMask = .format.speakerMask

        // Sound from before the first picture is decoded and not heard. Sound without a time starts
        // with the pictures.
        let lead = not .isTimed ? 0.0 : cast(f64, .start - origin) / cast(f64, Mpeg2.TimesPerSecond)
        if lead >= 0
        {
            options.timelineStartSeconds = lead
        }
        else
        {
            options.leadingTrimFrames = cast(u64, Math.round(-lead * cast(f64, .format.sampleRate)))
        }

        return try SoundFile.openPacketStream(path,
                                              .encoding,
                                              .format.sampleRate,
                                              .format.channels,
                                              .frameCount,
                                              .packets.toSlice(),
                                              .config.toSlice(),
                                              options)
    }
}
