#global internal
#global namespace Viewers.Midi

using Core, Audio

// Plays a score through the synthesizer of the audio module.
//
// A machine without an audio output still plays it, silently, against a clock: the play head, the
// seeks and the end of the piece behave the same way. The output is opened by the first
// [[ScorePlayback.play]], so reading a score never touches the device.
#[Swag.NoCopy]
struct ScorePlayback
{
    player:    Audio.Midi.SequencePlayer     // Read by the voice from the audio thread, so it must not move.
    sound:     Audio.SoundFile
    voice:     maybe *Audio.Voice     // The open output; null while the score plays against the clock.
    hasEngine: bool     // Whether a reference on the shared audio engine is held.
    isReady:   bool     // Whether a score was loaded and can be played.
    isPlaying: bool
    isMuted:   bool
    volume:    f32 = 1
    duration:  f64     // Length of the score, in seconds.
    origin:    f64     // Second the score is parked at, or the clock started from.
    clock:     Time.Stopwatch
}

impl ScorePlayback
{
    // Takes the messages of `document`. A score that is empty, not playable or too long stays unready.
    mtd load(document: *Document)
        where .player keeps document
    {
        if not document.isPlayable or document.performance.isEmpty() or document.durationSeconds <= 0
        {
            return
        }

        .player   = catch Audio.Midi.SequencePlayer.create(#move document.performance, document.durationSeconds)
        {
            return
        }
        .sound    = catch .player.sound()
        {
            return
        }
        .duration = document.durationSeconds
        .isReady  = true
    }

    // Opens the audio output, or leaves the score to the clock when there is none.
    //
    // The driver that plays nothing keeps no time either, so it counts as no output unless
    // `acceptsNoSound`.
    mtd connect(acceptsNoSound = false)
        where ends any Voice
    {
        if .voice or not .isReady or not Sound.acquireEngine()
        {
            return
        }

        .hasEngine = true
        if Audio.activeDriverKind() == .NoSound and not acceptsNoSound
        {
            .disconnect()
            return
        }

        catch
        {
            .voice = try Audio.Voice.create(ref .sound)
            try .voice.setVolume(.isMuted ? 0 : .volume)
            try .voice.seekSampleFrame(.frameAt(.origin))
            return
        }

        .disconnect()
    }

    // Returns where the score stands, in seconds. The last notes die away after its end.
    mtd position()->f64
    {
        if not .isPlaying
        {
            return .origin
        }

        let seconds = .voice ? .voice.playbackPositionSeconds() : .origin + cast(f64, .clock.elapsedMicroseconds()) / 1_000_000
        return Math.min(seconds, .duration)
    }

    // Reports whether the score has been played through, its last notes included when it is heard.
    mtd hasEnded()->bool
    {
        if not .isPlaying
        {
            return false
        }

        return .voice ? .voice.playbackSampleFrame() >= .sound.sampleFrameCount() : .position() >= .duration
    }

    // Plays from the current position, or from the start when the score stands at its end.
    mtd play()
        where ends any Voice
    {
        if not .isReady or .isPlaying
        {
            return
        }

        .connect()
        if .origin >= .duration
        {
            .seek(0)
        }

        if .voice
        {
            catch .voice.play() { .disconnect() }
        }

        .clock.restart()
        .isPlaying = true
    }

    mtd pause()
        where ends any Voice
    {
        if not .isPlaying
        {
            return
        }

        .origin    = .position()
        .isPlaying = false
        if .voice
        {
            catch .voice.pause() { .disconnect() }
        }
    }

    // Stops and goes back to the start.
    mtd stop()
        where ends any Voice
    {
        .isPlaying = false
        if .voice
        {
            catch .voice.stop() { .disconnect() }
        }

        .seek(0)
    }

    // Moves to `seconds`, within the score, and goes on playing when it was.
    mtd seek(seconds: f64)
        where ends any Voice
    {
        .origin = Math.clamp(seconds, 0, .duration)
        .clock.restart()
        if not .voice
        {
            return
        }

        catch
        {
            try .voice.seekSampleFrame(.frameAt(.origin))

            // A voice that has handed over its last buffer has stopped, and a seek leaves it so.
            if .isPlaying and not .voice.isPlaying()
            {
                try .voice.play()
            }

            return
        }

        .disconnect()
    }

    mtd setMuted(muted: bool)
    {
        .isMuted = muted
        .applyVolume()
    }

    // Sets the volume, from 0 to 1.
    mtd setVolume(volume: f32)
    {
        .volume = Math.clamp(volume, 0, 1)
        .applyVolume()
    }

    // Closes the audio output. The voice lets go of the player before this returns.
    mtd disconnect()
        where ends any Voice
    {
        if .voice
        {
            catch .voice.stop()
            .voice.destroy()
            .voice = null
        }

        if .hasEngine
        {
            Sound.releaseEngine()
            .hasEngine = false
        }
    }

    private mtd applyVolume()
    {
        if .voice
        {
            catch .voice.setVolume(.isMuted ? 0 : .volume)
        }
    }

    private mtd frameAt(seconds: f64)->u64 => cast(u64, Math.round(seconds * .sound.sampleRateHz()))
}
