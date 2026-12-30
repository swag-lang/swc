#global #[Swag.StrictSafety]

using Core, Core.Errors

// Selects the engine backend.
public enum DriverKind
{
    Default     // Selects XAudio2 on Windows, FAudio on Linux, and no-sound elsewhere.
    NoSound     // Preserves audio state and validation without producing sound.
    XAudio2     // Uses the Windows XAudio2 backend and fails where it is unavailable.
    FAudio      // Uses the Linux FAudio/SDL audio backend and fails where it is unavailable.
}

// Connects voices and buses to an audio system.
//
// [[Voice]] and [[Bus]] validate their arguments and own the state that every backend shares, so a
// backend only talks to its audio system. `createVoice` and `createBus` store their native object
// in `handle`, and the other methods receive voices and buses that have one. A `batchId` other
// than zero defers a change where the audio system supports operation sets.
interface IBackend
{
    mtd create() fail
    mtd destroy()
        where ends me

    // Halts the audio thread. No mixer pass and no voice callback runs after it returns.
    mtd stopEngine()

    mtd setOutputVolume(volume: f32) fail
    mtd outputVolume()->f32

    // Returns the channel count of the mastering output.
    mtd outputChannels()->u32

    // Creates the native voice of `voice.file`, and chooses the encoding that it plays.
    mtd createVoice(voice: *Voice) fail
    mtd destroyVoice(voice: *Voice)
        where ends voice

    // Submits decoded buffers until the queue of the voice is full. Returns whether the voice still
    // has something to play.
    mtd feedVoice(voice: *Voice)->bool fail
        where ends voice
    mtd startVoice(voice: *Voice, batchId: u32) fail
    mtd stopVoice(voice: *Voice, batchId: u32) fail

    // Discards the buffers that a stopped voice has not played.
    mtd flushVoice(voice: *Voice) fail

    // Returns how many source frames the voice has played since its creation.
    mtd playedFrames(voice: *Voice)->u64
    mtd setFrequencyRatio(voice: *Voice, ratio: f32, batchId: u32) fail
    mtd frequencyRatio(voice: *Voice)->f32

    // Sends the voice to `buses`, or to the mastering output when there are none.
    mtd setRouting(voice: *Voice, buses: [..] const (*Bus)) fail

    // Applies `pan` to each destination of the voice. The source is mono or stereo.
    mtd setPan(voice: *Voice, pan: f32, batchId: u32) fail

    mtd createBus(bus: *Bus, channelCount: u32, parent: maybe *Bus) fail
    mtd destroyBus(handle: *void, allocator: Swag.IAllocator)
        where ends handle

    // The gain of a voice or of a bus, whichever `handle` belongs to.
    mtd setVolume(handle: *void, volume: f32, batchId: u32) fail
    mtd volume(handle: *void)->f32
}

// Returns the backend that `.Default` selects on this system.
func defaultDriverKind()->DriverKind
{
    #static if #os == Swag.TargetOs.Windows
    {
        return .XAudio2
    }
    else if #os == Swag.TargetOs.Linux
    {
        return .FAudio
    }
    else
    {
        return .NoSound
    }
}

// Orders each child bus before its parent in backends that process submix stages.
func audioBusProcessingStage(parent: maybe *Bus)->u32
{
    var stage    = Swag.U32.Max
    var ancestor = parent
    while ancestor
    {
        stage    -= 1
        ancestor = ancestor.parent
    }

    return stage
}
