using Core, Core.Errors

#static if #command == Swag.CompilerCommand.Test
{
    var g_FailNextNoSoundPanForTest: bool
}

// What voices and buses of this backend start with, so that a handle of either gives its gain.
struct NoSoundObject
{
    volume: f32 = 1
}

struct NoSoundVoice
{
    using object: NoSoundObject

    pan:            f32
    frequencyRatio: f32 = 1
    isPlaying:      bool
    busCount:       u32
    buses:          [16] maybe *Bus
    samplesPlayed:  u64
}

struct NoSoundBus
{
    using object: NoSoundObject

    numChannels: u32
    parent:      maybe *Bus
}

// Records what the engine asks for without playing it.
//
// Nothing feeds its voices in the background: a caller that wants one to advance calls
// `Voice.updateNative`, which makes tests deterministic.
struct NoSoundBackend
{
    masterVolume: f32 = 1
}

internal impl IBackend for NoSoundBackend
{
    mtd impl create() fail { .masterVolume = 1 }

    mtd impl destroy() {}

    mtd impl stopEngine() {}

    mtd impl setOutputVolume(volume: f32) fail { .masterVolume = volume }

    mtd impl outputVolume()->f32 => .masterVolume

    mtd impl outputChannels()->u32 => 2

    mtd impl createVoice(voice: *Voice) fail
    {
        voice.handle = Memory.new!{NoSoundVoice}(voice.allocationAllocator)
        let encoding = voice.file!.encoding
        switch encoding
        {
        case .Pcm8, .Pcm16, .Pcm24, .Pcm32, .Float32: voice.requestedEncoding = encoding
        default: voice.requestedEncoding = .Pcm16
        }
    }

    mtd impl destroyVoice(voice: *Voice)
    {
        Memory.delete(cast(*NoSoundVoice, unwrap voice.handle), voice.allocationAllocator)
    }

    mtd impl feedVoice(voice: *Voice)->bool fail
    {
        let handle = cast(*NoSoundVoice, unwrap voice.handle)
        while handle.isPlaying
        {
            let {size} = try voice.readBuffer()
            handle.samplesPlayed += size / voice.decodedBytesPerFrame()
            if voice.playFlags.has(.Loop)
            {
                return size != 0
            }

            handle.isPlaying = size != 0

            // A range that repeats has no end to reach: each call plays one buffer of it.
            if voice.isBeforeLoopEnd()
            {
                return handle.isPlaying
            }
        }

        return false
    }

    mtd impl startVoice(voice: *Voice, _: u32) fail { cast(*NoSoundVoice, unwrap voice.handle).isPlaying = true }

    mtd impl stopVoice(voice: *Voice, _: u32) fail { cast(*NoSoundVoice, unwrap voice.handle).isPlaying = false }

    mtd impl flushVoice(voice: *Voice) fail { cast(*NoSoundVoice, unwrap voice.handle).isPlaying = false }

    mtd impl playedFrames(voice: *Voice)->u64 => cast(*NoSoundVoice, unwrap voice.handle).samplesPlayed

    mtd impl setFrequencyRatio(voice: *Voice, ratio: f32, _: u32) fail
    {
        cast(*NoSoundVoice, unwrap voice.handle).frequencyRatio = ratio
    }

    mtd impl frequencyRatio(voice: *Voice)->f32 => cast(*NoSoundVoice, unwrap voice.handle).frequencyRatio

    mtd impl setRouting(voice: *Voice, buses: [..] const (*Bus)) fail
    {
        let handle = cast(*NoSoundVoice, unwrap voice.handle)
        Memory.clear(ref handle.buses, #sizeof(handle.buses))
        handle.busCount = cast(u32, buses.count)
        for i in buses.count
        {
            handle.buses[i] = buses[i]
        }
    }

    mtd impl setPan(voice: *Voice, pan: f32, _: u32) fail
    {
        #static if #command == Swag.CompilerCommand.Test
        {
            if g_FailNextNoSoundPanForTest
            {
                g_FailNextNoSoundPanForTest = false
                fail SystemError{"injected no-sound pan failure"}
            }
        }

        cast(*NoSoundVoice, unwrap voice.handle).pan = pan
    }

    mtd impl createBus(bus: *Bus, channelCount: u32, parent: maybe *Bus) fail
    {
        let handle = Memory.new!{NoSoundBus}(bus.allocationAllocator)
        handle.numChannels = channelCount
        handle.parent      = parent
        bus.handle         = handle
    }

    mtd impl destroyBus(bus: *Bus)
    {
        Memory.delete(cast(*NoSoundBus, unwrap bus.handle), bus.allocationAllocator)
    }

    mtd impl setVolume(handle: *void, volume: f32, _: u32) fail { cast(*NoSoundObject, handle).volume = volume }

    mtd impl volume(handle: *void)->f32 => cast(*NoSoundObject, handle).volume
}
