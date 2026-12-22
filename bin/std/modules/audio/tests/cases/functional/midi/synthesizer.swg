#global private

using Swag, Core

const Rate = 44_100_u32

func render(synthesizer: *Midi.Synthesizer, seconds: f64)->Array!{s16}
{
    var result: #returntype
    result.resize(cast(u64, seconds * Rate) * 2)
    synthesizer.render(result.toSlice())
    return result
}

// Returns the power of one frequency in the left channel, by the Goertzel algorithm.
func powerAt(samples: [..] const s16, hertz: f64)->f64
{
    let coefficient = 2 * Math.cos(2 * Math.ConstF64.Pi * hertz / Rate)
    var previous, before: f64
    for frame in samples.count / 2
    {
        let next = cast(f64, samples[frame * 2]) + coefficient * previous - before
        before   = previous
        previous = next
    }

    return previous * previous + before * before - coefficient * previous * before
}

func rms(samples: [..] const s16, side: u64)->f64
{
    var sum = 0.0_f64
    for frame in samples.count / 2
    {
        let sample = cast(f64, samples[frame * 2 + side])
        sum += sample * sample
    }

    return Math.sqrt(sum / Math.max(samples.count / 2, 1))
}

func isSilent(samples: [..] const s16)->bool
{
    for sample in samples where sample
    {
        return false
    }

    return true
}

func keyHertz(key: f64)->f64 => 440 * Math.pow(2.0_f64, (key - 69) / 12)

// Whether `hertz` stands out of the semitones beside it, which tells a pitch from its neighbours.
func requirePitch(samples: [..] const s16, hertz: f64, label: string)
{
    const Semitone = 1.0594630943592953_f64
    let   wanted   = powerAt(samples, hertz)
    let   beside   = Math.max(powerAt(samples, hertz * Semitone), powerAt(samples, hertz / Semitone))
    Swag.require(wanted > 8 * beside, Format.toString("%: % Hz has power %, beside %", label, hertz, wanted, beside))
}

// A key sounds at its pitch in every family that has one, low, middle and high.
#test
{
    var synthesizer = expect Midi.Synthesizer.create()
    for program in [0_u8, 4, 6, 9, 11, 16, 19, 21, 24, 30, 33, 38, 40, 48, 52, 56, 65, 71, 73, 80, 89, 104, 110]
    {
        for key in [45_u8, 60, 69, 84]
        {
            synthesizer.reset()
            synthesizer.send(0xC0, program)
            synthesizer.send(0x90, key, 100)
            let samples = render(ref synthesizer, 0.5)
            requirePitch(samples.toSlice(), keyHertz(key), Format.toString("program % key %", program, key))
        }
    }
}

// Every program and every percussion key General MIDI names is heard, below full scale, and dies away.
#test
{
    var synthesizer = expect Midi.Synthesizer.create()
    for program in 128
    {
        synthesizer.reset()
        synthesizer.send(0xC0, cast(u8, program))
        synthesizer.send(0x90, 60, 100)
        let held  = render(ref synthesizer, 0.6)
        let level = rms(held.toSlice(), 0)
        Swag.require(level > 250 and level < 8000, Format.toString("program %: rms %", program, level))
        synthesizer.send(0x80, 60)
        discard render(ref synthesizer, 3)
        Swag.require(synthesizer.activeVoiceCount() == 0, Format.toString("program % still sounds", program))
        Swag.require(isSilent(render(ref synthesizer, 0.1).toSlice()))
    }

    for key in 35 to 81
    {
        synthesizer.reset()
        synthesizer.send(0x99, cast(u8, key), 110)
        synthesizer.send(0x89, cast(u8, key))
        let hit   = render(ref synthesizer, 0.05)
        let level = rms(hit.toSlice(), 0) + rms(hit.toSlice(), 1)
        Swag.require(level > 250 and level < 16000, Format.toString("percussion %: rms %", key, level))
        discard render(ref synthesizer, 4)
        Swag.require(synthesizer.activeVoiceCount() == 0, Format.toString("percussion % still sounds", key))
    }

    synthesizer.send(0x99, 34, 110)
    synthesizer.send(0x99, 82, 110)
    Swag.require(synthesizer.activeVoiceCount() == 0)
}

// A released note ends soon, a note under the pedal goes on until the pedal is up.
#test
{
    var synthesizer = expect Midi.Synthesizer.create()
    synthesizer.send(0xC0, 16)
    synthesizer.send(0x90, 69, 100)
    let held = render(ref synthesizer, 0.5)
    synthesizer.send(0x80, 69)
    discard render(ref synthesizer, 0.2)
    Swag.require(rms(held.toSlice(), 0) > 250 and isSilent(render(ref synthesizer, 0.1).toSlice()))

    synthesizer.send(0xB0, 64, 127)
    synthesizer.send(0x90, 69, 100)
    synthesizer.send(0x90, 72, 100)
    discard render(ref synthesizer, 0.1)

    // A note-on without velocity is a note-off.
    synthesizer.send(0x90, 69, 0)
    let pedalled = render(ref synthesizer, 0.5)
    requirePitch(pedalled.toSlice(), 440, "under the pedal")
    synthesizer.send(0xB0, 64, 0)
    discard render(ref synthesizer, 0.2)

    // The key still down goes on without the pedal.
    let after = render(ref synthesizer, 0.5)
    requirePitch(after.toSlice(), keyHertz(72), "key still down")
    Swag.require(powerAt(after.toSlice(), 440) < powerAt(pedalled.toSlice(), 440) / 1000)
}

// The wheel moves the pitch by two semitones, or by the range its registered parameter sets.
#test
{
    var synthesizer = expect Midi.Synthesizer.create()
    synthesizer.send(0xC0, 16)
    synthesizer.send(0x90, 69, 100)
    synthesizer.send(0xE0, 0x7F, 0x7F)
    requirePitch(render(ref synthesizer, 0.5).toSlice(), keyHertz(71), "two semitones up")
    synthesizer.send(0xE0, 0, 0)
    requirePitch(render(ref synthesizer, 0.5).toSlice(), keyHertz(67), "two semitones down")
    synthesizer.send(0xB0, 101, 0)
    synthesizer.send(0xB0, 100, 0)
    synthesizer.send(0xB0, 6, 12)
    requirePitch(render(ref synthesizer, 0.5).toSlice(), keyHertz(57), "an octave down")
    synthesizer.send(0xB0, 121, 0)
    requirePitch(render(ref synthesizer, 0.5).toSlice(), 440, "after a controller reset")
}

// Volume, expression and velocity set how loud a note is and pan where it stands, on its own channel.
#test
{
    var synthesizer = expect Midi.Synthesizer.create()
    synthesizer.send(0xC1, 16)
    synthesizer.send(0x91, 69, 127)
    synthesizer.send(0xB0, 7, 0)
    discard render(ref synthesizer, 0.1)
    let full = render(ref synthesizer, 0.3)
    Swag.require(Math.abs(rms(full.toSlice(), 0) - rms(full.toSlice(), 1)) < 1)

    for controller in [7_u8, 11]
    {
        synthesizer.send(0xB1, controller, controller == 7 ? 50 : 64)
        discard render(ref synthesizer, 0.1)
        let half  = render(ref synthesizer, 0.3)
        let ratio = rms(half.toSlice(), 0) / rms(full.toSlice(), 0)
        Swag.require(ratio > 0.2 and ratio < 0.3, Format.toString("controller %: ratio %", controller, ratio))
        synthesizer.send(0xB1, controller, controller == 7 ? 100 : 127)
    }

    for value in [0_u8, 127]
    {
        synthesizer.send(0xB1, 10, value)
        discard render(ref synthesizer, 0.1)
        let placed = render(ref synthesizer, 0.1)
        let left   = rms(placed.toSlice(), 0)
        let right  = rms(placed.toSlice(), 1)
        Swag.require(value ? right > 250 and left < 20 : left > 250 and right < 20)
    }

    synthesizer.reset()
    synthesizer.send(0xC0, 16)
    synthesizer.send(0x90, 69, 40)
    discard render(ref synthesizer, 0.1)
    Swag.require(rms(render(ref synthesizer, 0.3).toSlice(), 0) < rms(full.toSlice(), 0) * 0.5)
}

// More notes than voices stay within the bound and the scale; the newest one is heard and the
// ones given up are the released ones first.
#test
{
    var synthesizer = expect Midi.Synthesizer.create()
    synthesizer.send(0xC0, 16)
    synthesizer.send(0x90, 127, 127)
    synthesizer.send(0xC1, 89)
    for key in 63
    {
        synthesizer.send(0x91, cast(u8, key), 30)
    }

    discard render(ref synthesizer, 1.5)
    Swag.require(synthesizer.activeVoiceCount() == Midi.Synthesizer.MaxVoices)
    synthesizer.send(0x81, 20)
    synthesizer.send(0x90, 69, 127)
    Swag.require(synthesizer.activeVoiceCount() == Midi.Synthesizer.MaxVoices)
    var isReleasedGone = true
    for ref voice in synthesizer.voices where voice.channel == 1 and voice.key == 20
    {
        isReleasedGone = false
    }

    Swag.require(isReleasedGone)
    requirePitch(render(ref synthesizer, 0.5).toSlice(), 440, "newest note")

    // Full organ chords at full volume would pass full scale without the limiter.
    for channel in 6_u8
    {
        synthesizer.send(0xC2 + channel, 16)
        synthesizer.send(0xB2 + channel, 7, 127)
        for key in 16_u8
        {
            synthesizer.send(0x92 + channel, 40 + key, 127)
        }
    }

    Swag.require(synthesizer.activeVoiceCount() == Midi.Synthesizer.MaxVoices)
    let crowd = render(ref synthesizer, 0.3)
    var peak, previous, jump: s32
    for frame in crowd.count / 2
    {
        let sample = cast(s32, crowd[frame * 2])
        peak     = Math.max(peak, Math.abs(sample))
        jump     = Math.max(jump, Math.abs(sample - previous))
        previous = sample
    }

    // A sample past full scale would wrap to the other sign.
    Swag.require(peak > 28_000 and peak <= 32_767 and jump < 20_000, Format.toString("peak %, jump %", peak, jump))
}

// The same messages give the same samples, however the time is cut into calls.
#test
{
    var whole: Array!{s16}
    for pass in 2
    {
        var synthesizer = expect Midi.Synthesizer.create()
        synthesizer.send(0xC0, 40)
        synthesizer.send(0x90, 62, 90)
        synthesizer.send(0x99, 38, 90)
        if not pass
        {
            whole = render(ref synthesizer, 0.2)
            continue
        }

        var pieces: Array!{s16}
        pieces.resize(whole.count)
        var at   = 0_u64
        var size = 2_u64
        while at < pieces.count
        {
            let count = Math.min(size, pieces.count - at)
            synthesizer.render(pieces.toSlice()[at until at + count])
            at   += count
            size = size * 3 % 1022 + 2
        }

        Swag.require(Slice.equals(whole.toSlice(), pieces.toSlice()))
    }

    for rate in [7_999_u32, 192_001]
    {
        var outcome: Swag.Error
        discard catch Midi.Synthesizer.create(rate) into outcome
        Swag.require(outcome.value() is Errors.BadParameterError)
    }
}
