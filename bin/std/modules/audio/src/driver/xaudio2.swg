#global if #os == Swag.TargetOs.Windows

using Core, Core.Errors, Win32, XAudio2

private func checkXAudio2(result: HRESULT, operation: string) fail
{
    if result != S_OK
    {
        fail Swag.SystemError{operation, errorID: cast(u64, cast #bit(u32, result))}
    }
}

// Reports whether a `CoInitializeEx` result leaves the calling thread inside an apartment the
// engine can work in.
//
// `S_FALSE` means the thread was already initialized the same way, and `RPC_E_CHANGED_MODE` means
// it was already initialized the other way — which is what a window does, since showing a surface
// that accepts a drop starts OLE and OLE is apartment threaded. XAudio2 runs in either apartment,
// so both are usable and only a real failure is one.
internal func comApartmentIsUsable(result: HRESULT)->bool => result == S_OK or result == S_FALSE or result == RPC_E_CHANGED_MODE

// Reports whether this `CoInitializeEx` result is the one that must be balanced with
// `CoUninitialize`. A refused mode change took no reference, so releasing it would close an
// apartment the caller still owns.
internal func comOwnsInitialization(result: HRESULT)->bool => result == S_OK or result == S_FALSE

// Builds a source buffer with every optional playback and loop field disabled.
internal func makeXAudio2Buffer(data: *const BYTE, size: u32, context: maybe *void)->XAUDIO2_BUFFER
{
    return XAUDIO2_BUFFER{
        flags: 0,
        audioBytes: size,
        pAudioData: data,
        playBegin: 0,
        playLength: 0,
        loopBegin: 0,
        loopLength: 0,
        loopCount: 0,
        pContext: context}
}

struct XAudio2Backend
{
    engine:     maybe *IXAudio2
    master:     maybe *IXAudio2MasteringVoice
    hasInitCOM: bool     // This backend owns a reference on the apartment of the creating thread.
}

internal impl IBackend for XAudio2Backend
{
    mtd impl create() fail
    {
        Swag.assert(not .engine)
        defer #fail .destroy()

        let apartment = CoInitializeEx(null, COINIT_MULTITHREADED)
        if not comApartmentIsUsable(apartment)
        {
            try checkXAudio2(apartment, "cannot initialize COM")
        }

        .hasInitCOM = comOwnsInitialization(apartment)
        try checkXAudio2(XAudio2Create(ref .engine, 0), "cannot create XAudio2 engine")
        let engine = unwrap .engine
        try checkXAudio2(engine.vtbl.createMasteringVoice(engine, ref .master), "cannot open XAudio2 output device")

        var debug: XAUDIO2_DEBUG_CONFIGURATION
        debug.traceMask = XAUDIO2_LOG_ERRORS | XAUDIO2_LOG_WARNINGS
        engine.vtbl.setDebugConfiguration(engine, ref debug, null)

        // Context for xaudio2 threads: the application's settings, with scratch and error
        // storage of its own instead of the creating thread's.
        g_ThreadCxt = deref Swag.getContext()
        with g_ThreadCxt
        {
            let tempCapacity  = .tempAllocator.capacity
            let errorCapacity = .errorAllocator.capacity

            .resetThreadState()

            let allocator = unwrap .allocator
            .tempAllocator.setCapacity(tempCapacity, allocator)
            .errorAllocator.setCapacity(errorCapacity, allocator)
        }
    }

    mtd impl destroy()
    {
        if .master
        {
            let master = .masterVoice()
            master.vtbl.destroyVoice(master)
            .master = null
        }

        if .engine
        {
            discard .engine.vtbl.release(.engine)
            .engine = null

            // No callback can run any more.
            g_ThreadCxt.tempAllocator.release()
            g_ThreadCxt.releaseErrorStorage()
        }

        if .hasInitCOM
        {
            CoUninitialize()
            .hasInitCOM = false
        }
    }

    mtd impl stopEngine()
    {
        if .engine
        {
            .engine.vtbl.stopEngine(.engine)
        }
    }

    // Every XAudio2 voice starts with the table of IXAudio2Voice.
    private mtd masterVoice()->*IXAudio2Voice => cast(*IXAudio2Voice, cast(*void, unwrap .master))

    mtd impl setOutputVolume(volume: f32) fail
    {
        let master = .masterVoice()
        try checkXAudio2(master.vtbl.setVolume(master, volume, 0), "cannot set XAudio2 output volume")
    }

    mtd impl outputVolume()->f32 => .volume(cast(*void, unwrap .master))

    mtd impl outputChannels()->u32
    {
        let master = .masterVoice()
        var details: XAUDIO2_VOICE_DETAILS
        master.vtbl.getVoiceDetails(master, ref details)
        return details.inputChannels
    }

    mtd impl createVoice(voice: *Voice) fail
    {
        let file = unwrap voice.file

        var wfx: XAudio2.WAVEFORMATEXTENSIBLE
        wfx.format.nChannels      = cast(u16, file.channelCount)
        wfx.format.nSamplesPerSec = file.sampleRate
        wfx.format.wBitsPerSample = cast(u16, file.bitsPerSample)
        wfx.format.wFormatTag     = FORMAT_EXTENSIBLE
        wfx.format.cbSize         = #sizeof(XAudio2.WAVEFORMATEXTENSIBLE) - #sizeof(XAudio2.WAVEFORMATEX)
        wfx.dwChannelMask         = file.waveSpeakerMask

        switch file.encoding
        {
        case .Pcm8, .Pcm16, .Pcm24, .Pcm32:
            Wav.copySubformat(ref wfx.subFormat, Wav.SubformatPcm)
            voice.requestedEncoding = file.encoding

        case .Float32:
            Wav.copySubformat(ref wfx.subFormat, Wav.SubformatIeeeFloat)
            voice.requestedEncoding = file.encoding

        default:
            Wav.copySubformat(ref wfx.subFormat, Wav.SubformatPcm)
            wfx.format.wBitsPerSample = 16
            voice.requestedEncoding   = .Pcm16
        }

        wfx.format.nBlockAlign          = cast(u16, (wfx.format.nChannels * (wfx.format.wBitsPerSample / 8)))
        wfx.format.nAvgBytesPerSec      = wfx.format.nBlockAlign * wfx.format.nSamplesPerSec
        wfx.samples.wValidBitsPerSample = wfx.format.wBitsPerSample

        let flags  = voice.createFlags.has(.PitchControl) ? 0_u32 : XAUDIO2_VOICE_NOPITCH
        let engine = unwrap .engine
        var handle: maybe *IXAudio2SourceVoice
        try checkXAudio2(engine.vtbl.createSourceVoice(engine,
                                                       ref handle,
                                                       cast(*const XAudio2.WAVEFORMATEX, ref wfx.format),
                                                       flags,
                                                       XAUDIO2_DEFAULT_FREQ_RATIO,
                                                       ref g_Cb,
                                                       null,
                                                       null),
                         "cannot create XAudio2 source voice")
        voice.handle = cast(maybe *void, handle)
    }

    mtd impl destroyVoice(voice: *Voice) { destroyHandle(unwrap voice.handle) }

    mtd impl feedVoice(voice: *Voice)->bool fail
    {
        let handle = cast(*IXAudio2SourceVoice, unwrap voice.handle)
        var state: XAUDIO2_VOICE_STATE
        handle.vtbl.getState(handle, ref state, 0)
        while state.buffersQueued < Voice.NumDecodedBuffers - 1
        {
            let {buffer: data, size} = try voice.readBuffer()
            if not size
            {
                break
            }

            let buffer = makeXAudio2Buffer(cast(*const BYTE, unwrap data), cast(u32, size), voice)
            try checkXAudio2(handle.vtbl.submitSourceBuffer(handle, ref buffer, null), "cannot submit XAudio2 source buffer")
            handle.vtbl.getState(handle, ref state, 0)
        }

        return state.buffersQueued != 0
    }

    mtd impl startVoice(voice: *Voice, batchId: u32) fail
    {
        let handle = cast(*IXAudio2SourceVoice, unwrap voice.handle)
        try checkXAudio2(handle.vtbl.start(handle, 0, batchId), "cannot start XAudio2 voice")
    }

    mtd impl stopVoice(voice: *Voice, batchId: u32) fail
    {
        let handle = cast(*IXAudio2SourceVoice, unwrap voice.handle)
        try checkXAudio2(handle.vtbl.stop(handle, 0, batchId), "cannot pause XAudio2 voice")
    }

    mtd impl flushVoice(voice: *Voice) fail
    {
        let handle = cast(*IXAudio2SourceVoice, unwrap voice.handle)
        try checkXAudio2(handle.vtbl.flushSourceBuffers(handle), "cannot flush XAudio2 voice")
    }

    mtd impl playedFrames(voice: *Voice)->u64
    {
        let handle = cast(*IXAudio2SourceVoice, unwrap voice.handle)
        var state: XAUDIO2_VOICE_STATE
        handle.vtbl.getState(handle, ref state, 0)
        return state.samplesPlayed
    }

    mtd impl setFrequencyRatio(voice: *Voice, ratio: f32, batchId: u32) fail
    {
        let handle = cast(*IXAudio2SourceVoice, unwrap voice.handle)
        try checkXAudio2(handle.vtbl.setFrequencyRatio(handle, ratio, batchId), "cannot set XAudio2 voice frequency ratio")
    }

    mtd impl frequencyRatio(voice: *Voice)->f32
    {
        let handle = cast(*IXAudio2SourceVoice, unwrap voice.handle)
        var ratio: f32
        handle.vtbl.getFrequencyRatio(handle, ref ratio)
        return ratio
    }

    mtd impl setRouting(voice: *Voice, buses: [..] const (*Bus)) fail
    {
        var descriptors: [16] XAUDIO2_SEND_DESCRIPTOR
        for i in buses.count
        {
            descriptors[i].pOutputVoice = cast(*IXAudio2Voice, unwrap buses[i].handle)
        }

        var sends: XAUDIO2_VOICE_SENDS
        sends.sendCount = cast(UINT32, buses.count)
        sends.pSends    = ref descriptors
        let handle = cast(*IXAudio2Voice, unwrap voice.handle)
        try checkXAudio2(handle.vtbl.setOutputVoices(handle, buses.count ? ref sends : null), "cannot route XAudio2 voice")
    }

    mtd impl setPan(voice: *Voice, pan: f32, batchId: u32) fail
    {
        let channels = voice.file!.numChannels()
        let matrix   = try voicePanMatrix(channels, pan)
        let handle   = cast(*IXAudio2Voice, unwrap voice.handle)
        for bus in voice.route()
        {
            let destination = cast(*IXAudio2Voice, unwrap bus.handle)
            try checkXAudio2(handle.vtbl.setOutputMatrix(handle, destination, channels, bus.channelCount, ref matrix[0], batchId), "cannot set XAudio2 voice pan")
        }

        if not voice.routingBusCount
        {
            try checkXAudio2(handle.vtbl.setOutputMatrix(handle, .masterVoice(), channels, .outputChannels(), ref matrix[0], batchId), "cannot set XAudio2 voice pan")
        }
    }

    mtd impl createBus(bus: *Bus, channelCount: u32, parent: maybe *Bus) fail
    {
        var descriptor: XAUDIO2_SEND_DESCRIPTOR
        var sends:      XAUDIO2_VOICE_SENDS
        var route:      maybe *XAUDIO2_VOICE_SENDS
        if parent
        {
            descriptor.pOutputVoice = cast(*IXAudio2Voice, unwrap parent.handle)
            sends.sendCount         = 1
            sends.pSends            = ref descriptor
            route                   = ref sends
        }

        let engine = unwrap .engine
        var handle: maybe *IXAudio2SubmixVoice
        try checkXAudio2(engine.vtbl.createSubmixVoice(engine,
                                                       ref handle,
                                                       channelCount,
                                                       44100,
                                                       XAUDIO2_VOICE_USEFILTER,
                                                       audioBusProcessingStage(parent),
                                                       route,
                                                       null),
                         "cannot create XAudio2 submix")
        bus.handle = cast(maybe *void, handle)
    }

    mtd impl destroyBus(bus: *Bus) { destroyHandle(unwrap bus.handle) }

    private func destroyHandle(handle: *void)
    {
        let voice = cast(*IXAudio2Voice, handle)
        voice.vtbl.destroyVoice(voice)
    }

    mtd impl setVolume(handle: *void, volume: f32, batchId: u32) fail
    {
        let voice = cast(*IXAudio2Voice, handle)
        try checkXAudio2(voice.vtbl.setVolume(voice, volume, batchId), "cannot set XAudio2 volume")
    }

    mtd impl volume(handle: *void)->f32
    {
        let voice = cast(*IXAudio2Voice, handle)
        var volume: f32
        voice.vtbl.getVolume(voice, ref volume)
        return volume
    }
}

internal
{
    var g_ThreadCxt: Swag.Context
    var g_Cb:        IXAudio2VoiceCallback
    var g_Cbi:       IXAudio2VoiceCallbackItf

    func enterXAudio2CallbackContext()
    {
        // XAudio2 invokes these functions on native worker threads. Install the
        // application context before touching any Swag service.
        let cxt = Swag.getContext()
        if cxt == null or cxt.allocator.buffer == null
        {
            Swag.setContext(ref g_ThreadCxt)
        }
    }

    #[Swag.CallingConvention(.C)]
    {
        func onVoiceProcessingPassStart(_: *IXAudio2VoiceCallback, _: UINT32) {}
        func onVoiceProcessingPassEnd(_: *IXAudio2VoiceCallback) {}
        func onStreamEnd(_: *IXAudio2VoiceCallback) {}
        func onBufferStart(_: *IXAudio2VoiceCallback, _: maybe *void) {}
        func onLoopEnd(_: *IXAudio2VoiceCallback, _: maybe *void) {}
        func onVoiceError(_: *IXAudio2VoiceCallback, _: maybe *void, _: HRESULT) {}

        func onBufferEnd(_: *IXAudio2VoiceCallback, pBufferContext: maybe *void)
        {
            let voice = cast(maybe *Voice, pBufferContext)
            if not voice or voice.hasState(.PendingDestroy)
            {
                return
            }

            enterXAudio2CallbackContext()

            g_Driver.updateVoice(voice, .UpdateBuffers)
        }
    }
}

#init
{
    g_Cb.vtbl                        = ref g_Cbi
    g_Cbi.onVoiceProcessingPassStart = ref onVoiceProcessingPassStart
    g_Cbi.onVoiceProcessingPassEnd   = ref onVoiceProcessingPassEnd
    g_Cbi.onStreamEnd                = ref onStreamEnd
    g_Cbi.onBufferStart              = ref onBufferStart
    g_Cbi.onBufferEnd                = ref onBufferEnd
    g_Cbi.onLoopEnd                  = ref onLoopEnd
    g_Cbi.onVoiceError               = ref onVoiceError
}
