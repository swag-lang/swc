using Core, Core.Errors

var g_Driver: Driver

// An engine that the program leaves running ends with it: its update thread waits on an event of `g_Driver`.
#drop
{
    destroyEngine()
}

// Creates the process-wide audio engine.
//
// Call this once before using [[Audio.SoundFile]], [[Audio.Voice]], or
// [[Audio.Bus]]. `kind` selects the native or headless backend. Pair a
// successful call with [[Audio.destroyEngine]] after all voices and buses have
// been released. An engine that is still running when the program ends is destroyed then.
// Sandboxed runs use [[Audio.DriverKind.NoSound]] unless explicitly launched with
// `--run-arg swag.audio.native-output=true` for a native audio integration test.
public func createEngine(kind: DriverKind = .Default) fail
    where ends any Voice
{
    if g_Driver.isCreated
    {
        fail BadParameterError{"audio engine is already created"}
    }

    // Ordinary tests and smokes stay silent. A device integration runner must opt in explicitly;
    // filesystem and settings isolation still apply to that run.
    var resolved = kind
    if Env.isSandboxed() and not Env.hasArgument("swag.audio.native-output=true")
    {
        resolved = .NoSound
    }

    try g_Driver.create(resolved)
}

// Creates the process-wide engine without opening an audio device.
//
// This is equivalent to [[Audio.createEngine]] with
// [[Audio.DriverKind.NoSound]] and is intended for deterministic tests and
// headless programs.
public func createNoSoundEngine()->void fail
    where ends any Voice => try createEngine(.NoSound)

// Destroys the process-wide audio engine and its backend resources.
//
// Voices and buses still alive are stopped and released first, so every pointer to them is
// invalid afterward. Calling this without an engine does nothing.
public func destroyEngine()
    where ends any Bus
    where ends any Voice
{
    if not g_Driver.isCreated
    {
        return
    }

    g_Driver.destroy()
}

// Returns whether the process-wide audio engine is currently available.
public func isEngineCreated()->bool => g_Driver.isCreated

// Returns the resolved backend of the current engine, or [[Audio.DriverKind.Default]] when no engine exists.
public func activeDriverKind()->DriverKind => g_Driver.kind

// Sets the mastering output gain.
//
// `volume` is a finite linear gain clamped to the range `0` through `1`. Non-finite values and
// calls without an engine fail with [[Core.Errors.BadParameterError]].
public func setOutputVolume(volume: f32) fail
{
    if not g_Driver.isCreated
    {
        fail BadParameterError{"audio engine is not created"}
    }

    if not Math.isFinite(volume)
    {
        fail BadParameterError{"output volume must be finite"}
    }

    try g_Driver.backend!.setOutputVolume(Math.clamp(volume, 0, 1))
}

// Returns the current mastering output gain as a linear value.
public func outputVolume()->f32 fail
{
    if not g_Driver.isCreated
    {
        fail BadParameterError{"audio engine is not created"}
    }

    return g_Driver.backend!.outputVolume()
}

// Sets the mastering output gain in decibels.
public func setOutputVolumeDb(decibels: f32)->void fail => try setOutputVolume(decibelsToLinearGain(decibels))

// Returns the mastering output gain in decibels.
public func outputVolumeDb()->f32 fail => linearGainToDecibels(try outputVolume())
