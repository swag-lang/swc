using Core, Core.Errors, Swag

// Selects optional backend capabilities for a new voice.
#[Swag.EnumFlags]
public enum VoiceCreateFlags
{
    None = 0         // Requests no optional capability.
    PitchControl     // Allows playback frequency changes.
    Default = PitchControl     // Enables all supported optional capabilities.
}

// Controls one playback run and its end-of-playback lifetime.
#[Swag.EnumFlags]
public enum VoicePlayFlags
{
    None = 0          // Plays once and leaves the voice allocated when it stops.
    Loop              // Restarts at the beginning when the source reaches its end.
    DestroyOnStop     // Schedules the voice for destruction when playback stops.
    Default = DestroyOnStop     // Uses fire-and-forget lifetime without looping.
}

internal func voicePanMatrix(sourceChannels: u32, pan: f32)->[4] f32 fail
{
    if not Math.isFinite(pan)
    {
        fail BadParameterError{"pan must be finite"}
    }

    if sourceChannels == 0 or sourceChannels > 2
    {
        fail BadParameterError{"stereo pan supports mono and stereo sources"}
    }

    let clamped = Math.clamp(pan, -1, 1)
    var matrix: [4] f32
    if sourceChannels == 1
    {
        matrix[0] = Math.sqrt((1 - clamped) * 0.5)
        matrix[1] = Math.sqrt((1 + clamped) * 0.5)
    }
    else
    {
        matrix[0] = clamped <= 0 ? 1 : 1 - clamped
        matrix[1] = 0
        matrix[2] = 0
        matrix[3] = clamped >= 0 ? 1 : 1 + clamped
    }

    return matrix
}

// Reports internal playback and destruction state.
#[Swag.EnumFlags]
enum VoiceState
{
    None = 0           // The voice has not started playback.
    PlayedOnce         // At least one playback run has initialized its source buffers.
    Playing            // The backend is currently advancing this voice.
    PendingDestroy     // Destruction has been requested and will complete asynchronously.
}

// Reports that a streamed voice's opened file differs from its expected revision.
public struct SourceChangedError
{
    public using base: Swag.BaseError
}

// Controls one playback instance of a sound file.
//
// A voice borrows its source [[Audio.SoundFile]], which must remain alive until
// the voice is destroyed. Use [[Audio.Voice.play]] for fire-and-forget playback
// or [[Audio.Voice.create]] when the caller needs explicit control.
#[Swag.Opaque]
public struct Voice
{
    const StreamBufferSize  = 16 * 1024_u64     // Number of encoded bytes read per streaming step.
    const NumDecodedBuffers = 3                 // Number of decoded buffers rotated during streaming.
    const DecodedBufferSize = 65536_u64         // Least capacity in bytes of each decoded streaming buffer.

    // Playback state, owned by the voice and by the driver that drains it. A caller drives a
    // voice through its methods; touching this state from outside the module races the driver.

    internal
    {
        late allocationAllocator: IAllocator        // Allocator that owns this voice and its buffers.
        handle:          maybe *void                // Identity of the voice inside the driver.
        #[Swag.View]
        file:            maybe *const SoundFile     // Borrowed source, alive for the voice's lifetime.
        dataMutex:       Swag.Mutex                 // Serializes buffer feeding with transport changes.
        routingBusCount: u32
        routingBuses:    [16] maybe *Bus

        requestedEncoding               = SoundFileEncoding.Unknown     // Encoding the caller asked to decode to.
        createFlags: VoiceCreateFlags
        panValue:    f32     // Backend-neutral stereo pan, from -1 (left) to 1 (right).
        codec:       maybe ICodec       = null     // Decoder instance for a streamed source.
        packetCodec: maybe IPacketCodec = null     // Decoder instance for packetized media.

        playFlags:         VoicePlayFlags      // Flags 'play' was given.
        state:             VoiceState          // Where the voice is in its lifecycle.
        idxInList:         u32                 // Slot of the voice in the driver's list.
        stream:            ByteSource          // Reader over the encoded source.
        sourceVersion:     File.Version        // Expected revision of a streamed source, when supplied.
        streamCurSeek:     u64                 // Read position in the encoded source.
        streamBuffer:      Array!{u8}          // Encoded bytes waiting to be decoded.
        packetBuffer:      Array!{u8} = {}     // One compressed access unit read from its source.
        packetScratch:     Array!{u8} = {}     // Decoded packet used when a seek trims its prefix.
        packetWhole:       Array!{u8} = {}     // Decoded packet of which the container omits a part.
        decodedBuffers:    [NumDecodedBuffers] Array!{u8}     // Decoded buffers rotated while streaming.
        decodedBufferIdx:  u32                 // Buffer the mixing thread reads next.
        streamPacketIdx:   u64                 // Next compressed packet in playback order.
        packetCodecEnd:    u64                 // First packet that `packetCodec` is not set up for.
        seekDiscardFrames: u32                 // Leading decoded frames omitted after a seek.
        decodedCapacity:   u64                 // Bytes each decoded buffer holds, enough for the largest packet.

        readFrame: u64     // Source frame that the next decoded buffer starts at.
        loopStart: u64     // First frame of the range that repeats.
        loopEnd:   u64     // Frame after the last one of that range, or zero without a range.

        playbackBaseFrame: u64     // Source frame corresponding to the native origin.
        nativeFrameOrigin: u64     // Backend sample counter captured at the last seek.
    }
}

impl Voice
{
    mtd recycle()
        where ends .codec
        where ends .packetCodec
    {
        .file              = null
        .sourceVersion     = {}
        .playFlags         = .None
        .state             = .None
        .idxInList         = 0
        .streamCurSeek     = 0
        .decodedBufferIdx  = 0
        .streamPacketIdx   = 0
        .seekDiscardFrames = 0
        .decodedCapacity   = 0
        .readFrame         = 0
        .loopStart         = 0
        .loopEnd           = 0
        Memory.clear(ref .routingBuses, #sizeof(.routingBuses))
        .routingBusCount   = 0
        .playbackBaseFrame = 0
        .nativeFrameOrigin = 0
        .requestedEncoding = .Unknown
        .createFlags       = .None
        .panValue          = 0
        .destroyCodec()
        .destroyPacketCodec()
    }

    mtd hasState(st: VoiceState)->bool => Atomic.get(cast(*u32, ref .state)) & cast(u32, st) ? true : false

    mtd setState(st: VoiceState)
    {
        discard Atomic.logicOr(cast(*u32, ref .state), cast(u32, st))
    }

    mtd resetState(st: VoiceState)
    {
        discard Atomic.logicAnd(cast(*u32, ref .state), ~cast(u32, st))
    }

    mtd markPendingDestroy()->bool
    {
        let oldState = Atomic.logicOr(cast(*u32, ref .state), cast(u32, VoiceState.PendingDestroy))
        return (oldState & cast(u32, VoiceState.PendingDestroy)) == 0
    }

    // The native part of the voice. A voice without a handle has none.

    mtd createNative() fail => try g_Driver.backend!.createVoice(me)

    mtd destroyNative()
    {
        if .handle
        {
            g_Driver.backend!.destroyVoice(me)
            .handle = null
        }
    }

    mtd updateNative()->bool fail
    {
        Sync.scopedLock(ref .dataMutex)
        return try g_Driver.backend!.feedVoice(me)
    }

    mtd playNative() fail => try g_Driver.backend!.startVoice(me, 0)

    mtd stopNative() fail => try g_Driver.backend!.stopVoice(me, 0)

    // Discards backend buffers after a full stop. Pause deliberately does not call this.
    mtd resetNative() fail => try g_Driver.backend!.flushVoice(me)

    mtd playedFramesNative()->u64 => g_Driver.backend!.playedFrames(me)

    // Returns the buses that receive this voice. An empty route is the mastering output.
    mtd const route()->[..] const (*Bus) => Swag.makeSlice(cast([*] const (*Bus), .routingBuses.buffer), .routingBusCount)

    // Checks that the voice can play with `pan` on `route`.
    private mtd checkPan(pan: f32, route: [..] const (*Bus)) fail
    {
        if pan == 0
        {
            return
        }

        let sourceChannels = .file!.numChannels()
        if sourceChannels == 0 or sourceChannels > 2
        {
            fail BadParameterError{"stereo pan supports mono and stereo sources"}
        }

        var isStereo = route.count != 0 or g_Driver.backend!.outputChannels() == 2
        for bus in route where bus.channelCount != 2
        {
            isStereo = false
        }

        if not isStereo
        {
            fail BadParameterError{"stereo pan requires a stereo output route"}
        }
    }

    // Applies `pan`, unless the voice is and stays centered.
    private mtd applyPan(pan: f32, batchId: u32) fail
    {
        if pan != 0 or .panValue != 0
        {
            try g_Driver.backend!.setPan(me, pan, batchId)
        }
    }

    // Moves playback to `frame` and keeps whether it runs. The caller holds `dataMutex`.
    private mtd seekLocked(frame: u64) fail
    {
        if not .handle or not .file
        {
            fail BadParameterError{"voice is not valid"}
        }

        let file = .file
        let verifiedStream = .sourceVersion.sameFile(.sourceVersion) and not file.isDataPreloaded()
        if verifiedStream
        {
            try .openSource()
            try .verifySource(ref .stream)
        }

        let target     = Math.min(frame, file.frameCount)
        let wasPlaying = .hasState(.Playing)
        if wasPlaying
        {
            try .stopNative()
        }

        try .resetNative()
        .closeData(releaseSource: not verifiedStream)
        .destroyPacketCodec()
        .moveSource(target)
        .playbackBaseFrame = target
        .nativeFrameOrigin = .playedFramesNative()
        if wasPlaying
        {
            .setState(.PlayedOnce)
            try .playNative()
            .setState(.Playing)
            g_Driver.updateVoice(me, .UpdateBuffers)
            return
        }

        // The seek discarded every queued buffer and a paused voice submits none, so the source
        // is no longer primed. Saying otherwise would make the next [[Audio.Voice.play]] take a
        // running voice for granted and start the backend on an empty queue: it would report
        // itself playing, stay silent, and never advance its played-sample count. This is the
        // same reset [[Audio.Voice.stop]] performs after discarding its own buffers.
        .resetState(.PlayedOnce)
    }

    // Sets the range that repeats, or none when `end` is zero.
    //
    // Buffers that already wait in the backend follow the previous range, so a voice that has
    // some restarts from the frame it plays.
    private mtd changeLoop(start, end: u64) fail
    {
        let previousStart = .loopStart
        let previousEnd   = .loopEnd
        if start == previousStart and end == previousEnd
        {
            return
        }

        let frame = .playbackSampleFrame()
        .loopStart = start
        .loopEnd   = end
        defer #fail
        {
            .loopStart = previousStart
            .loopEnd   = previousEnd
        }

        if .hasState(.PlayedOnce)
        {
            try .seekLocked(frame)
        }
    }
}

public impl Voice
{
    // Releases codec and streaming resources owned by this value.
    mtd opDrop()
    {
        .destroyCodec()
        .destroyPacketCodec()
    }

    // Creates a controllable playback instance for a sound file.
    //
    // Multiple voices may borrow the same [[Audio.SoundFile]]. `file` must
    // outlive the returned voice. The caller owns the voice and must call
    // [[Audio.Voice.destroy]] unless a later playback uses
    // [[Audio.VoicePlayFlags.DestroyOnStop]]. Success returns a non-null pointer.
    func create(file: *const SoundFile, createFlags = VoiceCreateFlags.Default)->*Voice fail
        where g_Driver keeps file
        where ends file
    {
        return try createVoice(file, {}, createFlags)
    }

    // Creates a voice whose streamed payload must come from `version`.
    //
    // `version` is the [[Core.File.Version]] that supplied the sound's sample layout.
    // The voice verifies the handle it opens on a seek or payload read. A mismatch reports
    // [[Audio.SourceChangedError]]. An empty version fails with [[Core.Errors.BadParameterError]].
    // A preloaded payload is already owned by `file`. The ownership rules are those of [[Audio.Voice.create]].
    func createForVersion(file: *const SoundFile, version: File.Version, createFlags = VoiceCreateFlags.Default)->*Voice fail
        where g_Driver keeps file
        where ends file
    {
        if not version.sameFile(version)
        {
            fail BadParameterError{}
        }

        return try createVoice(file, version, createFlags)
    }

    private func createVoice(file: *const SoundFile, version: File.Version, createFlags: VoiceCreateFlags)->*Voice fail
    {
        if not g_Driver.isCreated
        {
            fail BadParameterError{"audio engine is not created"}
        }

        if not file.availableFields.has(.Data)
        {
            fail BadParameterError{"sound file has no audio data"}
        }

        let voice = g_Driver.createVoice()
        defer #fail
        {
            voice.destroyNative()
            let allocator = voice.allocationAllocator
            Memory.delete(voice, allocator)
        }

        voice.file              = file
        voice.sourceVersion     = version
        voice.createFlags       = createFlags
        voice.seekDiscardFrames = cast(u32, file.leadingTrim)

        try voice.createNative()
        g_Driver.updateVoice(voice, .Register)

        return voice
    }

    // Creates and immediately starts a voice.
    //
    // The default play flags provide fire-and-forget lifetime by scheduling the
    // voice for destruction when playback finishes. The returned pointer can be
    // retained to adjust playback while it remains valid.
    #[Swag.Discardable]
    func play(file: *const SoundFile, createFlags = VoiceCreateFlags.Default, playFlags = VoicePlayFlags.Default)->*Voice fail
        where g_Driver keeps file
        where ends file
    {
        let voice = try create(file, createFlags)
        defer #fail voice.destroy()
        try voice.play(playFlags)
        return voice
    }

    // Starts or resumes this voice.
    //
    // The default keeps the voice allocated after it stops. Add
    // [[Audio.VoicePlayFlags.DestroyOnStop]] for automatic cleanup, or call
    // [[Audio.Voice.destroy]] explicitly. Calling this while already playing
    // has no effect.
    // Fails with [[Core.Errors.BadParameterError]] when the voice is not valid.
    mtd play(playFlags = VoicePlayFlags.None) fail
        where g_Driver keeps .file
        where g_Driver keeps me
    {
        .dataMutex.lock()
        defer .dataMutex.unlock()
        if not .handle
        {
            fail BadParameterError{"voice is not valid"}
        }

        if .hasState(.Playing)
        {
            return
        }

        .playFlags = playFlags
        try .playNative()
        .setState(.Playing)

        if not .hasState(.PlayedOnce)
        {
            .setState(.PlayedOnce)
            .nativeFrameOrigin = .playedFramesNative()
        }

        // A buffer callback queued just before pause is deliberately ignored while the voice is
        // offline. Always request a refill on resume so that callback cannot leave a running
        // backend with an empty queue.
        g_Driver.updateVoice(me, .UpdateBuffers)
    }

    // Pauses playback while preserving the current stream position.
    //
    // Calling this on a voice that is not playing has no effect.
    mtd pause() fail
    {
        .dataMutex.lock()
        defer .dataMutex.unlock()
        if not .hasState(.Playing)
        {
            return
        }

        try .stopNative()
        .resetState(.Playing)
    }

    // Stops playback, discards queued backend buffers, and rewinds to the beginning.
    //
    // If the active play flags include
    // [[Audio.VoicePlayFlags.DestroyOnStop]], this also schedules destruction.
    mtd stop() fail
        where g_Driver keeps .file
        where g_Driver keeps me
        where ends .codec
        where ends .packetCodec
        where ends .stream
    {
        .dataMutex.lock()
        defer .dataMutex.unlock()
        if not .hasState(.PlayedOnce)
        {
            return
        }

        if .hasState(.Playing)
        {
            try .stopNative()
        }

        try .resetNative()
        .closeBuffer()
        .seekDiscardFrames = cast(u32, .file!.leadingTrim)
        .playbackBaseFrame = 0
        .nativeFrameOrigin = .playedFramesNative()
        .resetState(.Playing | .PlayedOnce)
        if .playFlags.has(.DestroyOnStop)
        {
            .destroy()
        }
    }

    // Seeks to a decoded sample frame and preserves whether playback was running.
    //
    // Compressed packet sources restart on the packet containing `frame`; decoded frames before
    // the requested position are discarded before submission. Indexed PCM sources seek directly
    // inside their chunk. The backend queue is flushed, so [[Audio.Voice.playbackSampleFrame]]
    // immediately uses the new position as its origin. A `frame` past the end is clamped to it.
    // Fails with [[Core.Errors.BadParameterError]] when the voice is not valid.
    // A streamed voice made with [[Audio.Voice.createForVersion]] keeps its position
    // when the source cannot be opened at the expected revision.
    mtd seekSampleFrame(frame: u64) fail
        where g_Driver keeps .file
        where g_Driver keeps me
    {
        .dataMutex.lock()
        defer .dataMutex.unlock()
        try .seekLocked(frame)
    }

    // Goes on with `next`, another index of the sound that this voice plays, without a gap.
    //
    // A long recording can be indexed in parts, each as a [[Audio.SoundFile]] over packets of the same
    // file. `next` must hold the packet that the voice decodes next. The decoder, the queued buffers, the
    // volume and the playback state stay, and positions count from the start of `next` from then on.
    // The voice borrows `next` instead of the previous sound, which can be released on return.
    //
    // Fails with [[Core.Errors.BadParameterError]], and keeps the previous sound, when the voice is not
    // valid, repeats its sound or a range, or has stopped at its end, and when `next` is not a packet
    // stream of the same file and format that holds that packet and the frame being heard.
    mtd continueWith(next: *const SoundFile) fail
        where .file keeps next
    {
        .dataMutex.lock()
        defer .dataMutex.unlock()
        if not .handle or not .file
        {
            fail BadParameterError{"voice is not valid"}
        }

        if .loopEnd or .playFlags.has(.Loop)
        {
            fail BadParameterError{"a voice that repeats cannot change its sound"}
        }

        // A voice that has played to its end no longer knows what comes next.
        let native = .hasState(.PlayedOnce) ? .playedFramesNative() : .nativeFrameOrigin
        let heard  = .playbackBaseFrame + (native - Math.min(native, .nativeFrameOrigin))
        if heard > .readFrame
        {
            fail BadParameterError{"the voice has played its sound to the end"}
        }

        .playbackBaseFrame = try .continueSource(next, heard)
        .nativeFrameOrigin = native
    }

    // Repeats the sample frames from `start` until `end` without a gap, until [[Audio.Voice.clearLoopRange]].
    //
    // The frame `end` is the first one after the range. A voice before `end` plays up to it, then
    // goes back to `start` each time. A voice at or past `end` plays on to the end of its source,
    // as after a seek there. The range stays when the voice stops, and applies to its next run.
    // Changing the range of a running voice restarts it from the frame that it plays.
    // Fails with [[Core.Errors.BadParameterError]] when the voice is not valid, or when the range
    // is empty or ends after the source.
    mtd setLoopRange(start, end: u64) fail
        where g_Driver keeps .file
        where g_Driver keeps me
    {
        .dataMutex.lock()
        defer .dataMutex.unlock()
        if not .handle or not .file
        {
            fail BadParameterError{"voice is not valid"}
        }

        if start >= end or end > .file.frameCount
        {
            fail BadParameterError{"loop range must hold frames of the sound"}
        }

        try .changeLoop(start, end)
    }

    // Stops repeating the range of [[Audio.Voice.setLoopRange]], and plays on to the end of the source.
    //
    // Calling this on a voice without a range has no effect.
    mtd clearLoopRange() fail
        where g_Driver keeps .file
        where g_Driver keeps me
    {
        .dataMutex.lock()
        defer .dataMutex.unlock()
        try .changeLoop(0, 0)
    }

    // Returns the range that repeats, whose two ends are zero when there is none.
    mtd loopRange()->{ start: u64, end: u64 } => {.loopStart, .loopEnd}

    // Returns the decoded source sample frame currently heard at the output device.
    mtd playbackSampleFrame()->u64
    {
        if not .handle or not .file
        {
            return 0
        }

        let native   = .playedFramesNative()
        let advanced = native >= .nativeFrameOrigin ? native - .nativeFrameOrigin : 0
        let frame    = .playbackBaseFrame + advanced
        if .playbackBaseFrame < .loopEnd and frame >= .loopEnd
        {
            return .loopStart + (frame - .loopStart) % (.loopEnd - .loopStart)
        }

        return Math.min(frame, .file.frameCount)
    }

    // Returns the output-device playback position in seconds.
    mtd playbackPositionSeconds()->f64
    {
        if not .file or not .file.sampleRate
        {
            return 0
        }

        return cast(f64, .playbackSampleFrame()) / cast(f64, .file.sampleRate)
    }

    // Schedules this voice and its native resources for destruction.
    //
    // Destruction is idempotent and completes on the audio update path. Do not
    // use the pointer after requesting destruction.
    mtd destroy()
        where g_Driver keeps .file
        where g_Driver keeps me
    {
        if not .markPendingDestroy()
        {
            return
        }

        g_Driver.updateVoice(me, .Destroy)
    }

    // Returns whether the voice is currently marked as playing.
    mtd isPlaying()->bool => .handle != null and .hasState(.Playing)

    // Sets this voice's linear gain.
    //
    // Finite `volume` values are clamped to the range `0` through `1`; non-finite values fail
    // with [[Core.Errors.BadParameterError]]. `batchId` is forwarded to backends that support
    // deferred operation sets.
    mtd setVolume(volume: f32, batchId: u32 = 0) fail
    {
        if not .handle
        {
            fail BadParameterError{"voice is not valid"}
        }

        if not Math.isFinite(volume)
        {
            fail BadParameterError{"voice volume must be finite"}
        }

        try g_Driver.backend!.setVolume(.handle, Math.clamp(volume, 0, 1), batchId)
    }

    // Returns this voice's current linear gain.
    mtd volume()->f32 fail
    {
        if not .handle
        {
            fail BadParameterError{"voice is not valid"}
        }

        return g_Driver.backend!.volume(.handle)
    }

    // Sets this voice's gain in decibels.
    //
    // `batchId` is forwarded to backends that support deferred operation sets.
    mtd setVolumeDb(decibels: f32, batchId: u32 = 0) fail => try .setVolume(decibelsToLinearGain(decibels), batchId)

    // Returns this voice's current gain in decibels.
    mtd volumeDb()->f32 fail => linearGainToDecibels(try .volume())

    // Sets this voice's stereo pan.
    //
    // `pan` is clamped to `-1` (left) through `1` (right). Center is `0`.
    // Mono sources use equal-power panning; stereo sources use balance. Nonzero
    // pan requires a mono or stereo source and stereo output routes. `batchId`
    // is forwarded to backends that support deferred operation sets.
    mtd setPan(pan: f32, batchId: u32 = 0) fail
    {
        if not .handle
        {
            fail BadParameterError{"voice is not valid"}
        }

        if not Math.isFinite(pan)
        {
            fail BadParameterError{"pan must be finite"}
        }

        let clamped = Math.clamp(pan, -1, 1)
        try .checkPan(clamped, .route())
        try .applyPan(clamped, batchId)
        .panValue = clamped
    }

    // Returns this voice's stereo pan, from `-1` (left) through `1` (right).
    mtd pan()->f32 fail
    {
        if not .handle
        {
            fail BadParameterError{"voice is not valid"}
        }

        return .panValue
    }

    // Sets the playback frequency ratio.
    //
    // `1` preserves the source pitch, values below `1` lower it, and values
    // above `1` raise it. Create the voice with
    // [[Audio.VoiceCreateFlags.PitchControl]] before changing this value.
    // The ratio must be finite and greater than zero.
    mtd setFrequencyRatio(ratio: f32, batchId: u32 = 0) fail
    {
        if not .handle
        {
            fail BadParameterError{"voice is not valid"}
        }

        if not Math.isFinite(ratio) or ratio <= 0
        {
            fail BadParameterError{"frequency ratio must be finite and greater than zero"}
        }

        if not .createFlags.has(.PitchControl)
        {
            fail BadParameterError{"voice was created without pitch control"}
        }

        try g_Driver.backend!.setFrequencyRatio(me, ratio, batchId)
    }

    // Returns the current playback frequency ratio.
    mtd frequencyRatio()->f32 fail
    {
        if not .handle
        {
            fail BadParameterError{"voice is not valid"}
        }

        return g_Driver.backend!.frequencyRatio(me)
    }

    // Replaces the buses that receive this voice.
    //
    // An empty slice routes directly to the mastering output. Every bus must be
    // valid and must outlive this routing relationship.
    // If the backend installs the new route but fails while reapplying the current pan,
    // the route remains changed and some destinations may have received the new pan. Retry
    // [[Audio.Voice.setPan]] after handling the error to apply the current pan to every route.
    mtd setRouting(buses: [..] const (*Bus)) fail
        where .allocationAllocator keeps buses
        where .routingBuses keeps buses
    {
        if not .handle
        {
            fail BadParameterError{"voice is not valid"}
        }

        for bus in buses where not bus.handle
        {
            fail BadParameterError{"routing contains an invalid bus"}
        }

        if buses.count > .routingBuses.count
        {
            fail BadParameterError{"too many output buses"}
        }

        try .checkPan(.panValue, buses)
        try g_Driver.backend!.setRouting(me, buses)

        Memory.clear(ref .routingBuses, #sizeof(.routingBuses))
        .routingBusCount = cast(u32, buses.count)
        for i in buses.count
        {
            .routingBuses[i] = buses[i]
        }

        try .applyPan(.panValue, 0)
    }
}
