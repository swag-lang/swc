//! Format: Sound frames of an elementary stream inside an MPEG-2 transport stream.
//! Supported: ADTS and LATM AAC, AC-3, E-AC-3, DTS core, and MPEG Layer II and III frames, with silence where the stream has gaps.
//! Not supported: MPEG Layer I, lossless extensions, and streams that change their sample rate or channel layout, whose other frames become silence.
//! Role: This file builds the packet table of one sound track while the stream is read once.
//
#global namespace MpegTs
#global internal

using Core, Core.Errors, Audio

// Sound follows its own sample count until the stream's clock disagrees by more than this.
// Smaller differences are the rounding of times and the jitter of the multiplexer.
private const MaxSoundDrift = 0.1_f64

// The longest silence one gap packet stands for, so a long gap never needs one large buffer.
private const MaxSilenceFrames = 4096_u64

// The most frames kept until one describes the sound. Multiplexers do so several times a second.
private const MaxUndescribedFrames = 1024_u64

// The packet a stated time puts at a place of its own.
private struct SoundAnchor
{
    packet: u32
    time:   ProgramTime
}

// A frame whose sound is not described yet.
private struct WaitingFrame
{
    frame:    ElementaryFrame
    position: u64
}

#[Swag.NoCopy]
struct SoundIndex
{
    pid:         u32
    encoding:    SoundFileEncoding
    language:    String
    skipsFrames: bool     // Only the times matter: nobody will ask for the sound.
    drivesClock: bool     // The program has neither pictures nor clock references.
    payload:     PayloadReader
    layout:      ElementaryLayout

    config:     Array!{u8}          // Decoder configuration, from the first frame.
    shape:      ElementaryFrame     // Description every frame of the track shares.
    packets:    Array!{SoundPacket}
    anchors:    Array!{SoundAnchor}
    frameBytes: u64     // Bytes of the stream that turned out to be frames.

    held:       Array!{u8}     // Bytes of the stream not examined yet.
    heldAt:     u64            // Their elementary stream offset.
    isLocked:   bool           // The bytes held start where a frame ended.
    times:      Array!{UnitTime}
    isAnchored: bool     // The count below continues from the last anchor.
    epoch:      u32
    ticks:      f64     // Expected time of the next frame.

    // Frames before the first one that describes the sound: LATM repeats its configuration only
    // now and then.
    undescribed: Array!{WaitingFrame}
    isForeign:   bool     // The last description is not the one the decoder is set up with.
}

impl SoundIndex
{
    // Takes bytes the payload reader delivered.
    mtd accept(span: PayloadSpan, clock: *ProgramClock) fail
    {
        if not span.follows
        {
            // The frame in progress lost its end.
            .held.clear()
            .heldAt     = .layout.count
            .isLocked   = false
            .isAnchored = false
        }

        if span.startsUnit and span.hasTime
        {
            let time = clock.place(span.time, .drivesClock)
            clock.coverSounds(time, 0)
            .times.add({.layout.count, time})
        }

        if .skipsFrames
        {
            return
        }

        .layout.append(span)
        .held.add(span.bytes)
        try .readFrames(clock, isLast: false)
    }

    // Reads the frames whose successor will not come to confirm them.
    mtd finish(clock: *ProgramClock) fail => try .readFrames(clock, isLast: true)

    // Reports whether the stream really is what its type says. The start of a frame is only two
    // bytes, which other data shows by accident.
    mtd const isPlayable()->bool => .anchors.count and .frameBytes >= .layout.count / 2

    private mtd readFrames(clock: *ProgramClock, isLast: bool) fail
    {
        let bytes  = .held.toSlice()
        var offset = 0_u64
        while offset < bytes.count
        {
            let rest = bytes[offset until bytes.count]
            if rest.count < ElementaryFrameHeaderBytes and not isLast
            {
                break
            }

            if not .isLocked and not .startsLikeFrame(rest)
            {
                offset += 1 + .findFrameStart(rest[1 until rest.count])
                continue
            }

            // The stream type covers every layer of MPEG audio. The first frame tells which one it is.
            if .packets.isEmpty() and (.encoding == .Mp3 or .encoding == .Mp2)
            {
                .encoding = mpegAudioEncoding(rest)
            }

            let frame = catch elementaryFrame(.encoding, rest) orelse {}
            if not frame.byteSize
            {
                .isLocked = false
                offset    += 1
                continue
            }

            if frame.byteSize > rest.count
            {
                if isLast
                {
                    .isLocked = false
                    offset    += 1
                    continue
                }

                break
            }

            if not .isLocked
            {
                // Another frame right behind this one confirms it.
                let next = rest[frame.byteSize until rest.count]
                if next.count < ElementaryFrameHeaderBytes and not isLast
                {
                    break
                }

                if next.count and not .confirms(next, frame)
                {
                    offset += 1
                    continue
                }
            }

            .isLocked   = true
            .frameBytes += frame.byteSize
            if frame.sampleFrames
            {
                try .describe(frame, rest, clock)
                try .placeFrame(frame, .heldAt + offset, clock)
            }
            else if frame.isExtension and .packets.count
            {
                // It belongs to the packet that ends where it starts.
                let packet = .packets.backPtr()
                if packet.sourceOffset + packet.byteSize == .heldAt + offset
                {
                    packet.byteSize += frame.byteSize
                }
            }

            offset += frame.byteSize
        }

        .held.remove(0, Math.min(offset, .held.count))
        .heldAt += offset
    }

    private mtd const syncBytes()->{ first, second, mask: u8 }
    {
        switch .encoding
        {
        case .AacLc:     return {0xFF, 0xF0, 0xF6}
        case .AacLatm:   return {0x56, 0xE0, 0xE0}
        case .Mp3, .Mp2: return {0xFF, 0xE0, 0xE0}
        case .Dts:       return {0x7F, 0xFE, 0xFF}
        default:         return {0x0B, 0x77, 0xFF}
        }
    }

    private mtd const startsLikeFrame(bytes: [..] const u8)->bool
    {
        let sync = .syncBytes()
        return bytes[0] == sync.first and (bytes.count < 2 or (bytes[1] & sync.mask) == sync.second)
    }

    private mtd const findFrameStart(bytes: [..] const u8)->u64
    {
        let found = Slice.findLinear(bytes, .syncBytes().first)
        return found == Swag.U64.Max ? bytes.count : found
    }

    // Takes what `frame` states about the sound. The decoder is configured once, from the first
    // frame that states anything.
    private mtd describe(frame: ElementaryFrame, bytes: [..] const u8, clock: *ProgramClock) fail
    {
        if not frame.sampleRate
        {
            return
        }

        if .packets.count
        {
            .isForeign = frame.sampleRate != .shape.sampleRate or
                         frame.channels != .shape.channels or
                         frame.speakerMask != .shape.speakerMask
            return
        }

        .config    = try elementaryDecoderConfig(.encoding, bytes)
        .shape     = frame
        .isForeign = false
        let waiting = #move .undescribed
        for item in waiting
        {
            .addPacket(item.frame, item.position, clock)
        }
    }

    private mtd placeFrame(frame: ElementaryFrame, position: u64, clock: *ProgramClock) fail
    {
        if .isForeign
        {
            .isAnchored = false
            return
        }

        if .shape.sampleRate
        {
            .addPacket(frame, position, clock)
            return
        }

        if .undescribed.count == MaxUndescribedFrames
        {
            .undescribed.removeAtOrdered(0)
        }

        .undescribed.add({frame, position})
    }

    private mtd const confirms(bytes: [..] const u8, frame: ElementaryFrame)->bool
    {
        // A lossless extension sits between two core frames of DTS-HD.
        const DtsExtensionSync = 0x6458_2025_u32
        if .encoding == .Dts and
           bytes.count >= 4 and
           Math.make32(bytes[0], bytes[1], bytes[2], bytes[3]) == DtsExtensionSync
        {
            return true
        }

        let next = catch elementaryFrame(.encoding, bytes) orelse {}
        return next.byteSize != 0 and
               (not next.sampleFrames or
                not frame.sampleFrames or
                not next.sampleRate or
                not frame.sampleRate or
                (next.sampleRate == frame.sampleRate and next.channels == frame.channels))
    }

    // Puts a frame of the described sound at its time.
    private mtd addPacket(frame: ElementaryFrame, position: u64, clock: *ProgramClock)
    {
        var stated: ProgramTime
        let isStated = .takeTime(position, ref stated)
        let ticks    = cast(f64, frame.sampleFrames) * cast(f64, ClockRate) / cast(f64, .shape.sampleRate)
        if isStated
        {
            let drift    = Math.abs(cast(f64, stated.ticks) - .ticks)
            let isSteady = .isAnchored and stated.epoch == .epoch and drift <= MaxSoundDrift * cast(f64, ClockRate)
            if not isSteady
            {
                .anchors.add({cast(u32, .packets.count), stated})
                .isAnchored = true
                .epoch      = stated.epoch
                .ticks      = cast(f64, stated.ticks)
            }
        }

        // A frame before the first stated time has no known place.
        if .anchors.isEmpty()
        {
            return
        }

        .packets.add({
            sourceOffset: position + frame.headerSize,
            byteSize: frame.byteSize - frame.headerSize,
            sampleFrameCount: frame.sampleFrames})
        clock.coverSounds({.epoch, cast(s64, .ticks)}, cast(s64, ticks))
        .ticks += ticks
    }

    // Returns the last time stated up to `position` and forgets it with the ones before.
    private mtd takeTime(position: u64, time: *ProgramTime)->bool
    {
        var count = 0_u64
        while count < .times.count and .times[count].offset <= position
        {
            count += 1
        }

        if not count
        {
            return false
        }

        deref time = .times[count - 1].time
        .times.removeAtOrdered(0, count)
        return true
    }

    // Opens the track on the closed clock. The layout is borrowed: this index must stay where it is.
    mtd openSound(path: string, clock: *const ProgramClock)->SoundFile fail
    {
        // Lay the runs of packets out at their times. The space between two runs is silence, and
        // packets a later run would play over are dropped.
        var packets: Array!{SoundPacket}
        packets.reserve(.packets.count)
        let origin = clock.resolve(.anchors[0].time)
        var frames = 0_u64
        for anchor, index in .anchors
        {
            let last    = index + 1 == .anchors.count ? .packets.count : cast(u64, .anchors[index + 1].packet)
            let seconds = cast(f64, clock.resolve(anchor.time) - origin) / cast(f64, ClockRate)
            var target  = cast(s64, Math.round(seconds * cast(f64, .shape.sampleRate)))
            var first   = cast(u64, anchor.packet)

            // Times are rounded: a run that starts within half a packet of the last one continues it.
            let slack = cast(s64, .shape.sampleFrames) / 2
            while first < last and target + slack < cast(s64, frames)
            {
                target += .packets[first].sampleFrameCount
                first  += 1
            }

            if first == last
            {
                continue
            }

            var silence = target > cast(s64, frames) + slack ? cast(u64, target) - frames : 0
            while silence
            {
                let count = Math.min(silence, MaxSilenceFrames)
                packets.add({sampleFrameCount: cast(u32, count)})
                silence -= count
                frames  += count
            }

            for packet in .packets[first until last]
            {
                packets.add(packet)
                frames += packet.sampleFrameCount
            }
        }

        let start = Math.max(cast(f64, origin) / cast(f64, ClockRate), 0)
        return try SoundFile.openPacketStream(path, .encoding, .shape.sampleRate, .shape.channels, frames, packets.toSlice(), .config.toSlice(), {speakerMask: .shape.speakerMask, timelineStartSeconds: start, language: .language.toString(), layout: ref .layout})
    }
}
