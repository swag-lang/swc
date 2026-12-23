#global if #os == Swag.TargetOs.Linux

using Core, Core.Errors

private func checkFAudio(code: u32, operation: string) fail
{
    if code != 0
    {
        fail Swag.SystemError{operation, errorID: code}
    }
}

struct FAudioBackend
{
    mixerMutex:                                Swag.Mutex
    late FAudio_SetEngineProcedureEXT:         FAudio.FAudio_SetEngineProcedureEXT_fn
    library:                                   NativeLibrary
    engine:                                    maybe *void
    master:                                    maybe *void
    callbackContext:                           Swag.Context
    callbacks:                                 FAudio.FAudioVoiceCallback
    late FAudioCreate:                         FAudio.FAudioCreate_fn
    late FAudio_Release:                       FAudio.FAudio_Release_fn
    late FAudio_StopEngine:                    FAudio.FAudio_StopEngine_fn
    late FAudio_CreateMasteringVoice:          FAudio.FAudio_CreateMasteringVoice_fn
    late FAudio_CreateSourceVoice:             FAudio.FAudio_CreateSourceVoice_fn
    late FAudio_CreateSubmixVoice:             FAudio.FAudio_CreateSubmixVoice_fn
    late FAudioVoice_DestroyVoice:             FAudio.FAudioVoice_DestroyVoice_fn
    late FAudioVoice_SetVolume:                FAudio.FAudioVoice_SetVolume_fn
    late FAudioVoice_GetVolume:                FAudio.FAudioVoice_GetVolume_fn
    late FAudioVoice_SetOutputMatrix:          FAudio.FAudioVoice_SetOutputMatrix_fn
    late FAudioVoice_GetVoiceDetails:          FAudio.FAudioVoice_GetVoiceDetails_fn
    late FAudioVoice_SetOutputVoices:          FAudio.FAudioVoice_SetOutputVoices_fn
    late FAudioSourceVoice_Start:              FAudio.FAudioSourceVoice_Start_fn
    late FAudioSourceVoice_Stop:               FAudio.FAudioSourceVoice_Stop_fn
    late FAudioSourceVoice_FlushSourceBuffers: FAudio.FAudioSourceVoice_FlushSourceBuffers_fn
    late FAudioSourceVoice_SubmitSourceBuffer: FAudio.FAudioSourceVoice_SubmitSourceBuffer_fn
    late FAudioSourceVoice_GetState:           FAudio.FAudioSourceVoice_GetState_fn
    late FAudioSourceVoice_SetFrequencyRatio:  FAudio.FAudioSourceVoice_SetFrequencyRatio_fn
    late FAudioSourceVoice_GetFrequencyRatio:  FAudio.FAudioSourceVoice_GetFrequencyRatio_fn
}

impl FAudioBackend
{
    private mtd symbol!{T}(name: string)->T fail
    {
        let address = .library.symbol(name)
        if not address
        {
            fail Swag.SystemError{"required FAudio entry point is unavailable"}
        }

        return cast(T, address)
    }
}

internal impl IBackend for FAudioBackend
{
    mtd impl create() fail
    {
        .library = try NativeLibrary.load("libFAudio.so.0")
        defer #fail .destroy()
        .FAudio_SetEngineProcedureEXT         = try .symbol!{FAudio.FAudio_SetEngineProcedureEXT_fn}("FAudio_SetEngineProcedureEXT")
        .FAudioCreate                         = try .symbol!{FAudio.FAudioCreate_fn}("FAudioCreate")
        .FAudio_Release                       = try .symbol!{FAudio.FAudio_Release_fn}("FAudio_Release")
        .FAudio_StopEngine                    = try .symbol!{FAudio.FAudio_StopEngine_fn}("FAudio_StopEngine")
        .FAudio_CreateMasteringVoice          = try .symbol!{FAudio.FAudio_CreateMasteringVoice_fn}("FAudio_CreateMasteringVoice")
        .FAudio_CreateSourceVoice             = try .symbol!{FAudio.FAudio_CreateSourceVoice_fn}("FAudio_CreateSourceVoice")
        .FAudio_CreateSubmixVoice             = try .symbol!{FAudio.FAudio_CreateSubmixVoice_fn}("FAudio_CreateSubmixVoice")
        .FAudioVoice_DestroyVoice             = try .symbol!{FAudio.FAudioVoice_DestroyVoice_fn}("FAudioVoice_DestroyVoice")
        .FAudioVoice_SetVolume                = try .symbol!{FAudio.FAudioVoice_SetVolume_fn}("FAudioVoice_SetVolume")
        .FAudioVoice_GetVolume                = try .symbol!{FAudio.FAudioVoice_GetVolume_fn}("FAudioVoice_GetVolume")
        .FAudioVoice_SetOutputMatrix          = try .symbol!{FAudio.FAudioVoice_SetOutputMatrix_fn}("FAudioVoice_SetOutputMatrix")
        .FAudioVoice_GetVoiceDetails          = try .symbol!{FAudio.FAudioVoice_GetVoiceDetails_fn}("FAudioVoice_GetVoiceDetails")
        .FAudioVoice_SetOutputVoices          = try .symbol!{FAudio.FAudioVoice_SetOutputVoices_fn}("FAudioVoice_SetOutputVoices")
        .FAudioSourceVoice_Start              = try .symbol!{FAudio.FAudioSourceVoice_Start_fn}("FAudioSourceVoice_Start")
        .FAudioSourceVoice_Stop               = try .symbol!{FAudio.FAudioSourceVoice_Stop_fn}("FAudioSourceVoice_Stop")
        .FAudioSourceVoice_FlushSourceBuffers = try .symbol!{FAudio.FAudioSourceVoice_FlushSourceBuffers_fn}("FAudioSourceVoice_FlushSourceBuffers")
        .FAudioSourceVoice_SubmitSourceBuffer = try .symbol!{FAudio.FAudioSourceVoice_SubmitSourceBuffer_fn}("FAudioSourceVoice_SubmitSourceBuffer")
        .FAudioSourceVoice_GetState           = try .symbol!{FAudio.FAudioSourceVoice_GetState_fn}("FAudioSourceVoice_GetState")
        .FAudioSourceVoice_SetFrequencyRatio  = try .symbol!{FAudio.FAudioSourceVoice_SetFrequencyRatio_fn}("FAudioSourceVoice_SetFrequencyRatio")
        .FAudioSourceVoice_GetFrequencyRatio  = try .symbol!{FAudio.FAudioSourceVoice_GetFrequencyRatio_fn}("FAudioSourceVoice_GetFrequencyRatio")

        // FAudio calls back on its native mixer thread. Give it separate scratch/error storage.
        .callbackContext = deref Swag.getContext()
        let temporaryCapacity = .callbackContext.tempAllocator.capacity
        let errorCapacity     = .callbackContext.errorAllocator.capacity
        .callbackContext.resetThreadState()
        let allocator = unwrap .callbackContext.allocator
        .callbackContext.tempAllocator.setCapacity(temporaryCapacity, allocator)
        .callbackContext.errorAllocator.setCapacity(errorCapacity, allocator)
        .callbacks.OnBufferEnd                = ref onFAudioBufferEnd
        .callbacks.OnBufferStart              = ref ignoreFAudioBuffer
        .callbacks.OnLoopEnd                  = ref ignoreFAudioBuffer
        .callbacks.OnStreamEnd                = ref ignoreFAudioPass
        .callbacks.OnVoiceError               = ref ignoreFAudioError
        .callbacks.OnVoiceProcessingPassEnd   = ref ignoreFAudioPass
        .callbacks.OnVoiceProcessingPassStart = ref ignoreFAudioStart
        try checkFAudio(.FAudioCreate(ref .engine, 0, FAudio.FAUDIO_DEFAULT_PROCESSOR), "cannot create FAudio engine")
        .FAudio_SetEngineProcedureEXT(unwrap .engine, ref runFAudioMixer, me)
        try checkFAudio(.FAudio_CreateMasteringVoice(.engine, ref .master, 0, 0, 0, 0, null),
                        "cannot open FAudio output device")
    }

    mtd impl stopEngine()
    {
        if .engine
        {
            // FAudio_StopEngine only changes an activity flag. Serialize that change with
            // the complete mixer procedure so no in-flight callback survives shutdown.
            .mixerMutex.lock()
            .FAudio_StopEngine(.engine)
            .mixerMutex.unlock()
        }
    }

    mtd impl destroy()
    {
        .stopEngine()
        if .master
        {
            .FAudioVoice_DestroyVoice(.master)
        }

        .master = null
        if .engine
        {
            discard .FAudio_Release(.engine)
        }

        .engine = null
        .callbackContext.tempAllocator.release()
        .callbackContext.releaseErrorStorage()
        .library.close()
    }

    mtd impl setOutputVolume(volume: f32) fail
    {
        try checkFAudio(.FAudioVoice_SetVolume(unwrap .master, volume, 0), "cannot set FAudio output volume")
    }

    mtd impl outputVolume()->f32
    {
        var volume: f32
        .FAudioVoice_GetVolume(unwrap .master, ref volume)
        return volume
    }

    mtd impl outputChannels()->u32
    {
        var details: FAudio.FAudioVoiceDetails
        .FAudioVoice_GetVoiceDetails(unwrap .master, ref details)
        return details.InputChannels
    }

    mtd impl createVoice(voice: *Voice) fail
    {
        let file = unwrap voice.file
        if not file.channelCount or file.channelCount > 8
        {
            fail BadParameterError{"FAudio supports one through eight source channels"}
        }

        if file.sampleRate < 1000 or file.sampleRate > 200000
        {
            fail BadParameterError{"FAudio source sample rate must be between 1000 and 200000 Hz"}
        }

        var format: FAudio.FAudioWaveFormatExtensible
        format.Format.wFormatTag     = FAudio.FAUDIO_FORMAT_EXTENSIBLE
        format.Format.nChannels      = cast(u16, file.channelCount)
        format.Format.nSamplesPerSec = file.sampleRate
        format.Format.wBitsPerSample = cast(u16, file.bitsPerSample)
        format.Format.cbSize         = 22
        format.dwChannelMask         = file.waveSpeakerMask
        format.SubFormat             = {Data1: 1, Data2: 0, Data3: 0x0010, Data4: [0x80, 0, 0, 0xAA, 0, 0x38, 0x9B, 0x71]}
        switch file.encoding
        {
        case .Pcm8, .Pcm16, .Pcm24, .Pcm32:
            voice.requestedEncoding = file.encoding

        case .Float32:
            format.SubFormat.Data1  = 3
            voice.requestedEncoding = .Float32

        default:
            format.Format.wBitsPerSample = 16
            voice.requestedEncoding      = .Pcm16
        }

        format.Samples.wValidBitsPerSample = format.Format.wBitsPerSample
        format.Format.nBlockAlign          = cast(u16, file.channelCount * (format.Format.wBitsPerSample / 8))
        format.Format.nAvgBytesPerSec      = file.sampleRate * format.Format.nBlockAlign
        let flags = voice.createFlags.has(.PitchControl) ? 0_u32 : FAudio.FAUDIO_VOICE_NOPITCH
        try checkFAudio(.FAudio_CreateSourceVoice(unwrap .engine, ref voice.handle, ref format.Format, flags, FAudio.FAUDIO_DEFAULT_FREQ_RATIO, ref .callbacks, null, null), "cannot create FAudio source voice")
    }

    mtd impl destroyVoice(voice: *Voice) { .FAudioVoice_DestroyVoice(unwrap voice.handle) }

    mtd impl feedVoice(voice: *Voice)->bool fail
    {
        let handle = unwrap voice.handle
        var state: FAudio.FAudioVoiceState
        .FAudioSourceVoice_GetState(handle, ref state, 0)
        while state.BuffersQueued < Voice.NumDecodedBuffers - 1
        {
            let {buffer, size} = try voice.readBuffer()
            if not size
            {
                break
            }

            if size > Swag.U32.Max
            {
                fail OverflowError{"audio buffer exceeds the native size limit"}
            }

            let submitted = FAudio.FAudioBuffer{AudioBytes: cast(u32, size),
                                                pAudioData: cast(maybe [*] const u8, buffer), pContext: voice}
            try checkFAudio(.FAudioSourceVoice_SubmitSourceBuffer(handle, ref submitted, null), "cannot submit FAudio source buffer")
            .FAudioSourceVoice_GetState(handle, ref state, 0)
        }

        return state.BuffersQueued != 0
    }

    mtd impl startVoice(voice: *Voice, batchId: u32) fail
    {
        Sync.scopedLock(ref .mixerMutex)
        try checkFAudio(.FAudioSourceVoice_Start(unwrap voice.handle, 0, batchId), "cannot start FAudio voice")
    }

    mtd impl stopVoice(voice: *Voice, batchId: u32) fail
    {
        Sync.scopedLock(ref .mixerMutex)
        try checkFAudio(.FAudioSourceVoice_Stop(unwrap voice.handle, 0, batchId), "cannot pause FAudio voice")
    }

    mtd impl flushVoice(voice: *Voice) fail
    {
        Sync.scopedLock(ref .mixerMutex)
        try checkFAudio(.FAudioSourceVoice_FlushSourceBuffers(unwrap voice.handle), "cannot flush FAudio voice")
    }

    mtd impl playedFrames(voice: *Voice)->u64
    {
        var state: FAudio.FAudioVoiceState
        .FAudioSourceVoice_GetState(unwrap voice.handle, ref state, 0)
        return state.SamplesPlayed
    }

    mtd impl setFrequencyRatio(voice: *Voice, ratio: f32, batchId: u32) fail
    {
        Sync.scopedLock(ref .mixerMutex)
        if ratio < 1.0 / 1024.0 or ratio > FAudio.FAUDIO_DEFAULT_FREQ_RATIO
        {
            fail BadParameterError{"FAudio frequency ratio must be between 1/1024 and 2"}
        }

        try checkFAudio(.FAudioSourceVoice_SetFrequencyRatio(unwrap voice.handle, ratio, batchId), "cannot set FAudio voice frequency ratio")
    }

    mtd impl frequencyRatio(voice: *Voice)->f32
    {
        var ratio: f32
        .FAudioSourceVoice_GetFrequencyRatio(unwrap voice.handle, ref ratio)
        return ratio
    }

    mtd impl setRouting(voice: *Voice, buses: [..] const (*Bus)) fail
    {
        var descriptors: [16] FAudio.FAudioSendDescriptor
        for i in buses.count
        {
            descriptors[i].pOutputVoice = buses[i].handle
        }

        let sends = FAudio.FAudioVoiceSends{SendCount: cast(u32, buses.count), pSends: ref descriptors[0]}
        try checkFAudio(.FAudioVoice_SetOutputVoices(unwrap voice.handle, buses.count ? ref sends : null), "cannot route FAudio voice")
    }

    mtd impl setPan(voice: *Voice, pan: f32, batchId: u32) fail
    {
        let channels = voice.file!.numChannels()
        let matrix   = try voicePanMatrix(channels, pan)
        for bus in voice.route()
        {
            try checkFAudio(.FAudioVoice_SetOutputMatrix(unwrap voice.handle, unwrap bus.handle, channels, bus.channelCount, ref matrix[0], batchId), "cannot set FAudio voice pan")
        }

        if not voice.routingBusCount
        {
            try checkFAudio(.FAudioVoice_SetOutputMatrix(unwrap voice.handle, unwrap .master, channels, .outputChannels(), ref matrix[0], batchId), "cannot set FAudio voice pan")
        }
    }

    mtd impl createBus(bus: *Bus, channelCount: u32, parent: maybe *Bus) fail
    {
        if channelCount > 8
        {
            fail BadParameterError{"audio bus supports at most 8 channels"}
        }

        var descriptor = FAudio.FAudioSendDescriptor{pOutputVoice: parent ? parent.handle : null}
        let sends      = FAudio.FAudioVoiceSends{SendCount: 1, pSends: ref descriptor}
        try checkFAudio(.FAudio_CreateSubmixVoice(unwrap .engine,
                                                  ref bus.handle,
                                                  channelCount,
                                                  44100,
                                                  0,
                                                  audioBusProcessingStage(parent),
                                                  parent ? ref sends : null,
                                                  null),
                        "cannot create FAudio submix")
    }

    mtd impl destroyBus(bus: *Bus) { .FAudioVoice_DestroyVoice(unwrap bus.handle) }

    mtd impl setVolume(handle: *void, volume: f32, batchId: u32) fail
    {
        try checkFAudio(.FAudioVoice_SetVolume(handle, volume, batchId), "cannot set FAudio volume")
    }

    mtd impl volume(handle: *void)->f32
    {
        var volume: f32
        .FAudioVoice_GetVolume(handle, ref volume)
        return volume
    }
}

#[Swag.CallingConvention(.C)]
private func runFAudioMixer(procedure: FAudio.FAudioEngineCallEXT, engine: *FAudio.FAudio, output: *f32, user: *void)
{
    let native  = cast(*FAudioBackend, user)
    let context = Swag.getContext()
    if context == null or context.allocator.buffer == null
    {
        Swag.setContext(ref native.callbackContext)
    }

    native.mixerMutex.lock()
    procedure(engine, output)
    native.mixerMutex.unlock()
}

#[Swag.CallingConvention(.C)]
private func ignoreFAudioBuffer(_: *FAudio.FAudioVoiceCallback, _: maybe *void) {}
#[Swag.CallingConvention(.C)]
private func ignoreFAudioPass(_: *FAudio.FAudioVoiceCallback) {}
#[Swag.CallingConvention(.C)]
private func ignoreFAudioError(_: *FAudio.FAudioVoiceCallback, _: maybe *void, _: u32) {}
#[Swag.CallingConvention(.C)]
private func ignoreFAudioStart(_: *FAudio.FAudioVoiceCallback, _: u32) {}

#[Swag.CallingConvention(.C)]
private func onFAudioBufferEnd(_: *FAudio.FAudioVoiceCallback, context: maybe *void)
{
    let voice = cast(maybe *Voice, context)
    if not voice or voice.hasState(.PendingDestroy)
    {
        return
    }

    let current = Swag.getContext()
    if current == null or current.allocator.buffer == null
    {
        Swag.setContext(ref g_Driver.fAudio.callbackContext)
    }

    g_Driver.updateVoice(voice, .UpdateBuffers)
}
