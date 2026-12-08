#global #[Swag.Proven(.BoundCheck | .Overflow)]
#global if #os == Swag.TargetOs.Windows

using Swag, Core, Core.Errors, Win32, XAudio2

func hresultErrorId(result: HRESULT)->u64 => cast(u64, cast #bit (u32, result))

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

struct XAudio2DriverNative
{
    xAudio2:        maybe *IXAudio2
    masteringVoice: maybe *IXAudio2MasteringVoice
    hasInitCOM:     bool
    speakerMask:    u32
    x3DInstance:    X3DAUDIO_HANDLE
}

impl XAudio2DriverNative
{
    // Create the xaudio2 engine
    mtd createXAudio2(initCOM: bool = true) fail
    {
        Swag.assert(not .xAudio2)

        var result: HRESULT
        defer #fail .destroyXAudio2()

        if initCOM
        {
            result = CoInitializeEx(null, COINIT_MULTITHREADED)
            if not comApartmentIsUsable(result)
            {
                fail SystemError{"failed to initialize COM", errorID: hresultErrorId(result)}
            }

            .hasInitCOM = comOwnsInitialization(result)
        }

        result = XAudio2Create(ref .xAudio2, 0)
        if result != S_OK
        {
            fail SystemError{"cannot create xaudio2 device", errorID: hresultErrorId(result)}
        }

        let safeXAudio2 = unwrap .xAudio2

        let createMasteringVoice = safeXAudio2.vtbl.createMasteringVoice
        result = createMasteringVoice(safeXAudio2, ref .masteringVoice)
        if result != S_OK
        {
            fail SystemError{"cannot create xaudio2 mastering voice", errorID: hresultErrorId(result)}
        }

        let safeMasteringVoice = unwrap .masteringVoice

        var debug: XAUDIO2_DEBUG_CONFIGURATION
        debug.traceMask = XAUDIO2_LOG_ERRORS | XAUDIO2_LOG_WARNINGS

        // debug.breakMask = XAUDIO2_LOG_ERRORS | XAUDIO2_LOG_WARNINGS
        safeXAudio2.vtbl.setDebugConfiguration(safeXAudio2, ref debug, null)

        let getChannelMask = safeMasteringVoice.vtbl.getChannelMask
        result = getChannelMask(safeMasteringVoice, ref .speakerMask)
        if result != S_OK
        {
            fail SystemError{"cannot get xaudio2 channel mask", errorID: hresultErrorId(result)}
        }

        X3DAudioInitialize(.speakerMask, X3DAUDIO_SPEED_OF_SOUND, .x3DInstance)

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

    // Destroys the xaudio2 engine
    // Synchronously stops the xaudio2 processing thread: after this returns, no
    // mixer pass runs and no voice callback can fire.
    mtd stopEngineXAudio2()
    {
        if .xAudio2
        {
            let stopEngine  = .xAudio2.vtbl.stopEngine
            let safeXAudio2 = .xAudio2
            stopEngine(safeXAudio2)
        }
    }

    mtd destroyXAudio2()
    {
        if .masteringVoice
        {
            let safeMasteringVoice = .masteringVoice
            safeMasteringVoice.vtbl.destroyVoice(cast(*IXAudio2Voice, cast(*void, safeMasteringVoice)))
            .masteringVoice = null
        }

        if .xAudio2
        {
            let safeXAudio2 = .xAudio2
            let release     = safeXAudio2.vtbl.release
            discard release(safeXAudio2)
            .xAudio2 = null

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
}

impl XAudio2DriverNative
{
    mtd setOutputVolumeXAudio2(volume: f32) fail
    {
        if not .masteringVoice
        {
            return
        }

        let safeMasteringVoice = .masteringVoice
        let setVolume = safeMasteringVoice.vtbl.setVolume
        let hr        = setVolume(cast(*IXAudio2Voice, cast(*void, safeMasteringVoice)), volume, 0)
        if hr != S_OK
        {
            fail SystemError{"setOutputVolume", errorID: hresultErrorId(hr)}
        }
    }

    mtd outputVolumeXAudio2()->f32
    {
        if not .masteringVoice
        {
            return 0
        }

        var volume: f32
        let safeMasteringVoice = .masteringVoice
        safeMasteringVoice.vtbl.getVolume(cast(*IXAudio2Voice, cast(*void, safeMasteringVoice)), ref volume)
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
            if not voice
            {
                return
            }

            let safeVoice = voice
            if safeVoice.hasState(.PendingDestroy)
            {
                return
            }

            enterXAudio2CallbackContext()

            g_Driver.updateVoice(safeVoice, .UpdateBuffers)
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

impl Voice
{
    func createXAudio2(voice: *Voice, createFlags = VoiceCreateFlags.Default) fail
    {
        Swag.assert(g_Driver.xAudio2.xAudio2 != null, "driver should be created first")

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

        var flags: DWORD
        if not createFlags.has(.PitchControl)
        {
            flags |= XAUDIO2_VOICE_NOPITCH
        }

        var handle: maybe *IXAudio2SourceVoice
        let safeXAudio2       = unwrap g_Driver.xAudio2.xAudio2
        let createSourceVoice = safeXAudio2.vtbl.createSourceVoice
        let hr = createSourceVoice(safeXAudio2,
                                   ref handle,
                                   cast(*const XAudio2.WAVEFORMATEX, ref wfx.format),
                                   flags,
                                   XAUDIO2_DEFAULT_FREQ_RATIO,
                                   ref g_Cb,
                                   null,
                                   null)
        if hr != S_OK
        {
            fail SystemError{"createSourceVoice", errorID: hresultErrorId(hr)}
        }

        voice.handle = cast(maybe *void, handle)
    }

    mtd destroyXAudio2()
    {
        if not .handle
        {
            return
        }

        let safeHandle = .handle
        let handle     = cast(*IXAudio2SourceVoice, safeHandle)
        handle.vtbl.destroyVoice(cast(*IXAudio2Voice, cast(*void, handle)))
        .handle = null
    }

    mtd updateXAudio2()->bool fail
    {
        if not .handle
        {
            return false
        }

        let safeHandle = .handle
        let handle     = cast(*IXAudio2SourceVoice, safeHandle)
        var voiceState: XAUDIO2_VOICE_STATE
        let getState   = handle.vtbl.getState
        getState(handle, ref voiceState, 0)
        while voiceState.buffersQueued < NumDecodedBuffers - 1
        {
            let {buffer: ptrBuffer, size: sizeBuffer} = try .readBuffer()
            if not sizeBuffer
            {
                break
            }

            let safePtrBuffer      = unwrap ptrBuffer
            let buffer             = makeXAudio2Buffer(cast(*const BYTE, safePtrBuffer), cast(u32, sizeBuffer), me)
            let submitSourceBuffer = handle.vtbl.submitSourceBuffer
            let hr                 = submitSourceBuffer(handle, ref buffer, null)
            if hr != S_OK
            {
                fail SystemError{"submitSourceBuffer", errorID: hresultErrorId(hr)}
            }

            getState(handle, ref voiceState, 0)
        }

        return voiceState.buffersQueued != 0
    }

    mtd playXAudio2(batchId: u32 = 0) fail
    {
        if not .handle
        {
            return
        }

        let safeHandle = .handle
        let handle     = cast(*IXAudio2SourceVoice, safeHandle)
        let start      = handle.vtbl.start
        let hr         = start(handle, 0, batchId)
        if hr != S_OK
        {
            fail SystemError{"start", errorID: hresultErrorId(hr)}
        }
    }

    mtd stopXAudio2(batchId: u32 = 0) fail
    {
        if not .handle
        {
            return
        }

        let safeHandle = .handle
        let handle     = cast(*IXAudio2SourceVoice, safeHandle)
        let stop       = handle.vtbl.stop
        let hr         = stop(handle, 0, batchId)
        if hr != S_OK
        {
            fail SystemError{"stop", errorID: hresultErrorId(hr)}
        }
    }

    mtd resetXAudio2() fail
    {
        if not .handle
        {
            return
        }

        let handle = cast(*IXAudio2SourceVoice, .handle)
        let hr     = handle.vtbl.flushSourceBuffers(handle)
        if hr != S_OK
        {
            fail SystemError{"cannot flush XAudio2 source buffers", errorID: hresultErrorId(hr)}
        }
    }

    mtd playedFramesXAudio2()->u64
    {
        if not .handle
        {
            return 0
        }

        let handle = cast(*IXAudio2SourceVoice, .handle)
        var voiceState: XAUDIO2_VOICE_STATE
        handle.vtbl.getState(handle, ref voiceState, 0)
        return voiceState.samplesPlayed
    }
}

internal impl Voice
{
    mtd validatePanMasterXAudio2() fail
    {
        let destination = cast(*IXAudio2Voice, cast(*void, unwrap g_Driver.xAudio2.masteringVoice))
        var details: XAUDIO2_VOICE_DETAILS
        destination.vtbl.getVoiceDetails(destination, ref details)
        if details.inputChannels != 2
        {
            fail BadParameterError{"stereo pan requires a stereo output route"}
        }
    }

    mtd setPanXAudio2(pan: f32, batchId: u32 = 0) fail
    {
        if not .handle
        {
            return
        }

        if pan == 0 and .panValue == 0
        {
            return
        }

        let file = unwrap .file
        let sourceChannels = file.numChannels()
        if sourceChannels == 0 or sourceChannels > 2
        {
            fail BadParameterError{"stereo pan supports mono and stereo sources"}
        }

        let matrix = try voicePanMatrix(sourceChannels, pan)

        let source = cast(*IXAudio2SourceVoice, .handle)
        if .routingBusCount
        {
            for i in .routingBusCount
            {
                let bus         = unwrap .routingBuses[i]
                let destination = cast(*IXAudio2Voice, unwrap bus.handle)
                let setMatrix   = source.vtbl.setOutputMatrix
                let hr          = setMatrix(cast(*IXAudio2Voice, cast(*void, source)), destination, sourceChannels, bus.channelCount, ref matrix[0], batchId)
                if hr != S_OK
                {
                    fail SystemError{"setOutputMatrix", errorID: hresultErrorId(hr)}
                }
            }
        }
        else
        {
            let destination = cast(*IXAudio2Voice, cast(*void, unwrap g_Driver.xAudio2.masteringVoice))
            var details: XAUDIO2_VOICE_DETAILS
            destination.vtbl.getVoiceDetails(destination, ref details)
            let setMatrix = source.vtbl.setOutputMatrix
            let hr        = setMatrix(cast(*IXAudio2Voice, cast(*void, source)), destination, sourceChannels, details.inputChannels, ref matrix[0], batchId)
            if hr != S_OK
            {
                fail SystemError{"setOutputMatrix", errorID: hresultErrorId(hr)}
            }
        }
    }

    // Sets this voice's XAudio2 gain as a linear value from `0` through `1`.
    mtd setVolumeXAudio2(volume: f32, batchId: u32 = 0) fail
    {
        if not .handle
        {
            return
        }

        let safeHandle = .handle
        let handle     = cast(*IXAudio2SourceVoice, safeHandle)
        let v          = Math.clamp(volume, 0, 1)
        let setVolume  = handle.vtbl.setVolume
        let hr         = setVolume(cast(*IXAudio2Voice, cast(*void, handle)), v, batchId)
        if hr != S_OK
        {
            fail SystemError{"setVolume", errorID: hresultErrorId(hr)}
        }
    }

    // Returns this voice's current XAudio2 linear gain.
    mtd volumeXAudio2()->f32 fail
    {
        if not .handle
        {
            return 0
        }

        let safeHandle = .handle
        let handle     = cast(*IXAudio2SourceVoice, safeHandle)
        var volume: f32
        handle.vtbl.getVolume(cast(*IXAudio2Voice, cast(*void, handle)), ref volume)
        return volume
    }

    // Sets this voice's XAudio2 playback frequency ratio.
    //
    // The voice must have been created with
    // [[Audio.VoiceCreateFlags.PitchControl]]. Prefer
    // [[Audio.Voice.setFrequencyRatio]] in backend-independent code.
    mtd setFrequencyRatioXAudio2(ratio: f32, batchId: u32 = 0) fail
    {
        if not .handle
        {
            return
        }

        let safeHandle        = .handle
        let handle            = cast(*IXAudio2SourceVoice, safeHandle)
        let setFrequencyRatio = handle.vtbl.setFrequencyRatio
        let hr                = setFrequencyRatio(handle, ratio, batchId)
        if hr != S_OK
        {
            fail SystemError{"setFrequencyRatio", errorID: hresultErrorId(hr)}
        }
    }

    // Returns this voice's XAudio2 playback frequency ratio.
    mtd frequencyRatioXAudio2()->f32 fail
    {
        if not .handle
        {
            return 0
        }

        let handle = cast(*IXAudio2SourceVoice, .handle)
        var ratio: f32
        handle.vtbl.getFrequencyRatio(handle, ref ratio)
        return ratio
    }

    // Replaces this voice's XAudio2 output buses.
    //
    // An empty slice routes to the mastering voice. Prefer
    // [[Audio.Voice.setRouting]] in backend-independent code.
    mtd setRoutingXAudio2(buses: [..] const (*Bus)) fail
    {
        const MaxBus = 16
        var sfxSend:      [MaxBus] XAUDIO2_SEND_DESCRIPTOR
        var sfxSendList:  XAUDIO2_VOICE_SENDS
        var pSFXSEndList: maybe *XAUDIO2_VOICE_SENDS

        let count = buses.count
        if count > MaxBus
        {
            fail SystemError{"too many buses", errorID: count}
        }

        if count
        {
            for i in count
            {
                let bus = buses[i]
                let safeBusHandle = unwrap bus.handle
                sfxSend[i].pOutputVoice = cast(*IXAudio2Voice, cast(*void, safeBusHandle))
            }

            sfxSendList.sendCount = cast(UINT32, count)
            sfxSendList.pSends    = ref sfxSend
            pSFXSEndList          = ref sfxSendList
        }

        let safeHandle      = unwrap .handle
        let handle          = cast(*IXAudio2SourceVoice, safeHandle)
        let setOutputVoices = handle.vtbl.setOutputVoices
        let hr              = setOutputVoices(cast(*IXAudio2Voice, cast(*void, handle)), pSFXSEndList)
        if hr != S_OK
        {
            fail SystemError{"setOutputVoices", errorID: hresultErrorId(hr)}
        }
    }
}

impl Bus
{
    func createXAudio2(bus: *Bus, numChannels: u32, parent: maybe *Bus = null) fail
    {
        var sfxSend:      XAUDIO2_SEND_DESCRIPTOR
        var sfxSendList:  XAUDIO2_VOICE_SENDS
        var pSFXSEndList: maybe *XAUDIO2_VOICE_SENDS

        if parent
        {
            if not parent.handle
            {
                fail BadParameterError{"parent bus invalid"}
            }

            let safeParentHandle = parent.handle
            sfxSend.pOutputVoice  = cast(*IXAudio2Voice, cast(*void, safeParentHandle))
            sfxSendList.sendCount = 1
            sfxSendList.pSends    = ref sfxSend
            pSFXSEndList          = ref sfxSendList
        }

        var handle: maybe *IXAudio2SubmixVoice
        let safeXAudio2       = unwrap g_Driver.xAudio2.xAudio2
        let createSubmixVoice = safeXAudio2.vtbl.createSubmixVoice
        let stage             = audioBusProcessingStage(parent)
        let hr                = createSubmixVoice(safeXAudio2,
                                                  ref handle,
                                                  numChannels,
                                                  44100,
                                                  XAUDIO2_VOICE_USEFILTER,
                                                  stage,
                                                  pSFXSEndList,
                                                  null)
        if hr != S_OK
        {
            fail SystemError{"createSubmixVoice", errorID: hresultErrorId(hr)}
        }

        bus.handle = cast(maybe *void, handle)
    }

    mtd destroyXAudio2()
    {
        if not .handle
        {
            return
        }

        let safeHandle = .handle
        let handle     = cast(*IXAudio2SubmixVoice, safeHandle)
        handle.vtbl.destroyVoice(cast(*IXAudio2Voice, cast(*void, handle)))
        .handle = null
    }
}

internal impl Bus
{
    // Sets this XAudio2 submix gain as a linear value from `0` through `1`.
    mtd setVolumeXAudio2(volume: f32, batchId: u32 = 0) fail
    {
        if not .handle
        {
            return
        }

        let safeHandle = .handle
        let handle     = cast(*IXAudio2SubmixVoice, safeHandle)
        let v          = Math.clamp(volume, 0, 1)
        let setVolume  = handle.vtbl.setVolume
        let hr         = setVolume(cast(*IXAudio2Voice, cast(*void, handle)), v, batchId)
        if hr != S_OK
        {
            fail SystemError{"setVolume", errorID: hresultErrorId(hr)}
        }
    }

    // Returns this XAudio2 submix's current linear gain.
    mtd volumeXAudio2()->f32 fail
    {
        if not .handle
        {
            return 0
        }

        let safeHandle = .handle
        let handle     = cast(*IXAudio2SubmixVoice, safeHandle)
        var volume: f32
        handle.vtbl.getVolume(cast(*IXAudio2Voice, cast(*void, handle)), ref volume)
        return volume
    }
}
