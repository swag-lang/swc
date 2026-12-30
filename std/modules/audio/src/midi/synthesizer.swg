#global #[Swag.StrictSafety, Swag.NeverLocks]
#global namespace Midi

using Core, Core.Errors

internal const BlockFrames      = 32_u64     // Frames rendered between two readings of the messages.
private const PercussionChannel = 9_u8       // The tenth channel, which General MIDI reserves for drums.
private const SilentLevel       = 0.0001_f32
private const MasterGain        = 0.45_f32
private const FadeSeconds       = 0.03_f32     // Length of the cut of a choked or silenced voice.
private const LimiterKnee       = 0.7_f32
private const SustainController = 64_u8

// Where a voice stands in its life.
private enum VoiceStage
{
    Free
    Attack
    Decay
    Release
}

// The state the messages of one channel leave behind.
private struct Channel
{
    program:       u8
    volume:        u8  = 100
    expression:    u8  = 127
    pan:           u8  = 64
    modulation:    u8
    isSustained:   bool
    bend:          s32         // Displacement of the wheel, from -8192 to 8191.
    bendSemitones: u8  = 2     // Pitch the wheel moves at its end, in semitones and cents.
    bendCents:     u8
    parameter:     u16 = 0x3FFF     // Registered parameter that data entry changes.
}

private impl Channel
{
    mtd const gain()->f32
    {
        let level = cast(f32, .volume) * cast(f32, .expression) / (127 * 127)
        return level * level
    }

    // Returns what the wheel multiplies the pitch of the channel by.
    mtd const bendRatio()->f32 => centsRatio(cast(f32, .bend) / 8192 * (cast(f32, .bendSemitones) * 100 + cast(f32, .bendCents)))
}

// One sounding note.
private struct Voice
{
    stage:        VoiceStage
    channel:      u8
    key:          u8
    isKeyDown:    bool
    group:        u32
    age:          u64     // Order of the note, for voice stealing.
    patch:        Patch
    velocity:     f32
    hertz:        f32
    phase:        f32
    detunedPhase: f32
    modulator:    f32
    vibratoPhase: f32
    vibratoDepth: f32     // Part of the vibrato reached, which grows once the note is held.
    level:        f32     // Envelope of the tone, from 0 to 1.
    noiseLevel:   f32
    index:        f32     // Part of the modulation left.
    sweep:        f32     // Part of the onset sweep left.
    opening:      f32     // Part of the onset opening of the filter left.
    attackStep:   f32
    decayRate:    f32
    releaseRate:  f32
    noiseRate:    f32
    indexRate:    f32
    sweepRate:    f32
    brightRate:   f32
    filter:       [2] f32
    noiseFilter:  f32
    noiseState:   u32
    left:         f32     // Gains reached at the end of the last block, which the next one starts from.
    right:        f32
    lastLeft:     f32     // Last sample, which a stolen voice lets fall instead of cutting it.
    lastRight:    f32
}

private func centsRatio(cents: f32)->f32 => Math.pow(2.0_f32, cents / 1200)

// Returns the factor that brings a level 60 dB down in `seconds`, applied once per `step` seconds.
// A time of zero keeps the level where it is.
private func fadeRate(seconds, step: f32)->f32 => seconds > 0 ? Math.exp(-6.9078 * step / seconds) : 1

// Returns the sine of `phase` turns, for a phase from 0 to 1, within 0.1 percent.
#[Swag.Inline]
private func turnSine(phase: f32)->f32
{
    let turn = 0.5 - phase
    let arch = 8 * turn - 16 * turn * Math.abs(turn)
    return arch + 0.225 * (arch * Math.abs(arch) - arch)
}

#[Swag.Inline]
private func wrapTurn(phase: f32)->f32 => phase - Math.floor(phase)

// Returns the correction that rounds the step of a sawtooth over the samples around it, which
// keeps its partials under half the sample rate from folding back as false pitches.
#[Swag.Inline]
private func stepCorrection(phase, increment: f32)->f32
{
    if phase < increment
    {
        let after = phase / increment
        return after + after - after * after - 1
    }

    if phase > 1 - increment
    {
        let before = (phase - 1) / increment
        return before * before + before + before + 1
    }

    return 0
}

#[Swag.Inline]
private func sawtooth(phase, increment: f32)->f32 => 2 * phase - 1 - stepCorrection(phase, increment)

// Leaves the levels under the knee alone and bends the ones over it below full scale.
private func limited(sample: f32)->f32
{
    let level = Math.abs(sample)
    if level <= LimiterKnee
    {
        return sample
    }

    let bent = LimiterKnee + (1 - LimiterKnee) * Math.tanh((level - LimiterKnee) / (1 - LimiterKnee))
    return sample < 0 ? -bent : bent
}

private impl Voice
{
    mtd const isActive()->bool => .stage != .Free

    // Starts the envelopes of a voice that already holds its note and its patch.
    mtd start(sampleRate: f32)
    {
        let step = cast(f32, BlockFrames) / sampleRate

        // A struck or plucked string rings longer the lower it is.
        var decay = .patch.decay
        if not .patch.sustain and not .patch.isOneShot
        {
            decay *= Math.clamp(centsRatio((60 - cast(f32, .key)) * 50), 0.2, 2.5)
        }

        .stage       = .Attack
        .index       = 1
        .sweep       = 1
        .opening     = 1
        .noiseLevel  = 1
        .attackStep  = step / Math.max(.patch.attack, step)
        .decayRate   = fadeRate(decay, step)
        .releaseRate = fadeRate(.patch.release, step)
        .noiseRate   = fadeRate(.patch.noiseDecay, step)
        .indexRate   = fadeRate(.patch.indexDecay, step)
        .sweepRate   = fadeRate(.patch.sweepDecay, step)
        .brightRate  = .patch.brightDecay > 0 ? fadeRate(.patch.brightDecay, step) : 0
        .noiseState  = 0x9E37_79B9
        if not .patch.brightDecay
        {
            .opening = 0
        }
    }

    mtd release()
    {
        if .stage != .Free and not .patch.isOneShot
        {
            .stage = .Release
        }
    }

    // Cuts the voice short, a one-shot included, without a click.
    mtd fade(sampleRate: f32)
    {
        if .stage != .Free
        {
            .stage       = .Release
            .releaseRate = fadeRate(FadeSeconds, cast(f32, BlockFrames) / sampleRate)
        }
    }

    // Moves every envelope one block on, and frees the voice once nothing of it is heard.
    mtd advance()
    {
        switch #complete .stage
        {
        case .Free:
            return

        case .Attack:
            .level += .attackStep
            if .level >= 1
            {
                .level = 1
                .stage = .Decay
            }

        case .Decay:
            .level = .patch.sustain + (.level - .patch.sustain) * .decayRate

        case .Release:
            .level      *= .releaseRate
            .noiseLevel *= .releaseRate
        }

        .noiseLevel *= .noiseRate
        .index      *= .indexRate
        .sweep      *= .sweepRate
        .opening    *= .brightRate
        if .stage != .Attack and
           .level < SilentLevel and
           (not .patch.noiseDecay or .noiseLevel < SilentLevel)
        {
            .stage = .Free
        }
    }

    // Returns the pitch of the block, in hertz, under the wheel, the vibrato and the onset sweep.
    mtd blockHertz(channel: *const Channel, sampleRate: f32)->f32
    {
        let step = cast(f32, BlockFrames) / sampleRate
        .vibratoPhase = wrapTurn(.vibratoPhase + 5.5 * step)
        .vibratoDepth = Math.min(.vibratoDepth + 1.5 * step, 1)

        var cents = .patch.vibrato * Math.max(.vibratoDepth * 2 - 1, 0)
        cents += cast(f32, channel.modulation) / 127 * 50

        // A cent is so small a step that its ratio is a straight line.
        let vibrato = 1 + 0.000_577_8 * cents * turnSine(.vibratoPhase)
        let sweep   = 1 + .patch.sweep * .sweep
        return Math.min(.hertz * channel.bendRatio() * vibrato * sweep, sampleRate * 0.45)
    }

    // Writes one block of the oscillators of the patch.
    mtd renderTone(tone: [..] f32, hertz, sampleRate: f32)
    {
        let increment = hertz / sampleRate
        let detuned   = increment * centsRatio(.patch.detune)
        switch #complete .patch.waveform
        {
        case .Fm:

            // A modulator past half the sample rate would fold back, so high notes lose it.
            let ratio     = increment * .patch.ratio
            let room      = Math.clamp((0.45 - ratio) * 8, 0, 1)
            let depth     = .patch.index * .index * (0.4 + 0.6 * .velocity) * room / (2 * Math.ConstF32.Pi)
            let hasSecond = .patch.detune > 0
            for ref sample in tone
            {
                let shift = depth * turnSine(.modulator)
                deref sample = turnSine(wrapTurn(.phase + shift))
                if hasSecond
                {
                    deref sample = 0.5 * (deref sample + turnSine(wrapTurn(.detunedPhase + shift)))
                }

                .phase        = wrapTurn(.phase + increment)
                .detunedPhase = wrapTurn(.detunedPhase + detuned)
                .modulator    = wrapTurn(.modulator + ratio)
            }

        case .Saw:
            for ref sample in tone
            {
                deref sample  = 0.5 * (sawtooth(.phase, increment) + sawtooth(.detunedPhase, detuned))
                .phase        = wrapTurn(.phase + increment)
                .detunedPhase = wrapTurn(.detunedPhase + detuned)
            }

        case .Square:
            for ref sample in tone
            {
                let first  = sawtooth(.phase, increment) - sawtooth(wrapTurn(.phase + 0.5), increment)
                let second = sawtooth(.detunedPhase, detuned) - sawtooth(wrapTurn(.detunedPhase + 0.5), detuned)
                deref sample  = 0.5 * (first + second)
                .phase        = wrapTurn(.phase + increment)
                .detunedPhase = wrapTurn(.detunedPhase + detuned)
            }

        case .Drawbar:
            const Partials: [4] f32 = [1, 0.6, 0.4, 0.25]
            for ref sample in tone
            {
                var sum = 0.0_f32
                for partial, index in Partials
                {
                    let multiple = cast(f32, index + 1)
                    if increment * multiple < 0.45
                    {
                        sum += partial * turnSine(wrapTurn(.phase * multiple))
                    }
                }

                deref sample = sum
                .phase       = wrapTurn(.phase + increment)
            }
        }
    }

    // Runs the tone through the low-pass filter and the overdrive of the patch.
    mtd shapeTone(tone: [..] f32, hertz, sampleRate: f32)
    {
        if .patch.brightness > 0
        {
            let opening = (1 + 3 * .opening) * (0.5 + 0.5 * .velocity)
            let cutoff  = Math.min(hertz * .patch.brightness * opening, sampleRate * 0.4)
            let blend   = 1 - Math.exp(-2 * Math.ConstF32.Pi * cutoff / sampleRate)
            for ref sample in tone
            {
                .filter[0]   += (deref sample - .filter[0]) * blend
                .filter[1]   += (.filter[0] - .filter[1]) * blend
                deref sample = .filter[1]
            }
        }

        if .patch.drive > 0
        {
            for ref sample in tone
            {
                deref sample = Math.tanh(deref sample * .patch.drive)
            }
        }
    }

    // Adds one block of the voice to the interleaved stereo `mix`.
    mtd render(channel: *const Channel, sampleRate: f32, mix: [..] f32)
    {
        let oldLevel = .level
        let oldNoise = .patch.noiseDecay > 0 ? .noiseLevel : oldLevel
        .advance()
        let newLevel = .stage == .Free ? 0 : .level
        let newNoise = .stage == .Free ? 0 : (.patch.noiseDecay > 0 ? .noiseLevel : newLevel)

        var tone: [BlockFrames] f32
        let hertz = .blockHertz(channel, sampleRate)
        .renderTone(tone, hertz, sampleRate)
        .shapeTone(tone, hertz, sampleRate)

        // Every gain moves in a straight line over the block, so none of them clicks.
        let pan       = Math.clamp((cast(f32, channel.pan) - 64) / 63 + .patch.pan, -1, 1)
        let gain      = .velocity * channel.gain() * MasterGain
        let left      = gain * Math.sqrt((1 - pan) * 0.5)
        let right     = gain * Math.sqrt((1 + pan) * 0.5)
        let step      = 1.0_f32 / BlockFrames
        let noiseGate = 1 - Math.exp(-2 * Math.ConstF32.Pi * .patch.noiseCutoff / sampleRate)
        for frame in BlockFrames
        {
            let position = cast(f32, frame + 1) * step
            var sample   = tone[frame] * .patch.gain * Math.lerp(oldLevel, newLevel, cast(f32, position))
            if .patch.noise > 0
            {
                // A 32-bit xorshift gives every platform the same noise.
                .noiseState ^= .noiseState << 13
                .noiseState ^= .noiseState >> 17
                .noiseState ^= .noiseState << 5
                let white = cast(f32, .noiseState >> 8) / 8_388_608 - 1
                .noiseFilter += (white - .noiseFilter) * noiseGate
                sample       += (white - .noiseFilter) * .patch.noise * Math.lerp(oldNoise, newNoise, cast(f32, position))
            }

            .lastLeft          = sample * Math.lerp(.left, left, cast(f32, position))
            .lastRight         = sample * Math.lerp(.right, right, cast(f32, position))
            mix[frame * 2]     += .lastLeft
            mix[frame * 2 + 1] += .lastRight
        }

        .left  = left
        .right = right
    }
}

// Plays MIDI channel messages as stereo `f32` samples with the module's own General MIDI voices.
//
// Every sound is computed: sine modulation, band-limited sawtooths and squares, and filtered noise,
// shaped by one recipe per instrument family and one per percussion key of the tenth channel. There
// is no sample bank to install or to license, and the same messages give the same samples on every
// run. The voices suggest their instruments; they do not imitate a recorded one.
//
// The channels follow their program, volume, expression, pan, modulation, sustain pedal, pitch
// wheel and wheel range. At most [[Audio.Midi.Synthesizer.MaxVoices]] notes sound together: one
// more takes over the quietest, and a released note before a held one. Bank selection and
// system-exclusive messages have no effect.
//
// ```swag
// var synthesizer = try Midi.Synthesizer.create()
// synthesizer.send(0xC0, 40)          // A violin on the first channel.
// synthesizer.send(0x90, 69, 100)     // The A above middle C.
//
// var second: Array!{f32}
// second.resize(2 * 44_100)
// synthesizer.render(second.toSlice())
// ```
#[Swag.Opaque]
public struct Synthesizer
{
    const MaxVoices = 64_u32     // Notes that can sound together.

    internal
    {
        sampleRate:    f32
        channels:      [16] Channel
        voices:        [MaxVoices] Voice
        noteCount:     u64
        residual:      [2] f32     // What stolen voices left, on its way to zero.
        residualRate:  f32
        pending:       [BlockFrames * 2] f32     // Block being handed out.
        pendingFrames: u64     // Frames of it left to hand out.
    }
}

public impl Synthesizer
{
    // Creates a silent synthesizer that renders at `sampleRate` frames per second.
    //
    // Fails with [[Core.Errors.BadParameterError]] outside 8000 to 192000 hertz.
    func create(sampleRate: u32 = 44_100)->Synthesizer fail
    {
        if sampleRate < 8_000 or sampleRate > 192_000
        {
            fail BadParameterError{"a synthesizer needs a sample rate from 8000 to 192000"}
        }

        with var result: #returntype
        {
            .sampleRate   = cast(f32, sampleRate)
            .residualRate = Math.exp(-1 / (0.002 * cast(f32, sampleRate)))
        }

        return result
    }

    // Silences every voice at once and brings the channels back to their power-on state.
    mtd reset()
    {
        for ref voice in .voices
        {
            voice.stage = .Free
        }

        for ref channel in .channels
        {
            deref channel = {}
        }

        .noteCount     = 0
        .residual      = [0, 0]
        .pendingFrames = 0
    }

    // Applies one channel message.
    //
    // `status` holds the kind of message and its channel, as a MIDI stream spells them, and the
    // data bytes their seven bits. A message with one data byte ignores `data2`. System messages
    // and controllers the synthesizer does not follow are ignored. The message is heard from the
    // next block of 32 frames on. `group` names what the note belongs to, such as a track, for
    // [[Audio.Midi.Synthesizer.silenceGroup]].
    mtd send(status, data1: u8, data2: u8 = 0, group: u32 = 0)
    {
        let index = status & 0x0F
        let value = data2 & 0x7F
        let first = data1 & 0x7F
        switch status >> 4
        {
        case 0x8:
            .stopNote(index, first)

        case 0x9:
            if value
            {
                .startNote(index, first, value, group)
            }
            else
            {
                .stopNote(index, first)
            }

        case 0xB:
            .control(index, first, value)

        case 0xC:
            .channels[index].program = first

        case 0xE:
            .channels[index].bend = ((cast(s32, value) << 7) | first) - 8192
        }
    }

    // Cuts the notes sent with `group`, percussion included, in a short fade.
    mtd silenceGroup(group: u32)
    {
        for ref voice in .voices where voice.isActive() and voice.group == group
        {
            voice.fade(.sampleRate)
        }
    }

    // Writes the next frames as interleaved left and right samples, whose full scale is one.
    //
    // `samples` holds an even number of them. The result does not depend on how a stretch of time is
    // cut into calls.
    mtd render(samples: [..] f32)
    {
        Swag.assert(samples.count % 2 == 0)
        var written = 0_u64
        while written < samples.count
        {
            if not .pendingFrames
            {
                .renderBlock()
            }

            let start = (BlockFrames - .pendingFrames) * 2
            let count = Math.min(.pendingFrames * 2, samples.count - written)
            Slice.copy(samples[written until written + count], .pending[start until start + count])
            .pendingFrames -= count / 2
            written        += count
        }
    }

    // Returns how many notes sound, the ones dying away included.
    mtd const activeVoiceCount()->u32
    {
        var result = 0_u32
        for ref voice in .voices where voice.isActive()
        {
            result += 1
        }

        return result
    }
}

private impl Synthesizer
{
    // Returns the voice a new note takes: a free one, or else the one that is missed least.
    mtd claimVoice()->*Voice
    {
        var quietest = ref .voices[0]
        var least    = Swag.F32.Max
        for ref voice in .voices
        {
            if not voice.isActive()
            {
                return voice
            }

            // Released notes go first and the notes of the chord being struck last, although they have
            // no level yet. Of two equal voices, the older one goes.
            var score = voice.level * voice.velocity
            if voice.stage == .Attack
            {
                score = 2
            }
            else if voice.stage == .Decay
            {
                score += 1
            }

            if score < least or (score == least and voice.age < quietest.age)
            {
                quietest = voice
                least    = score
            }
        }

        .residual[0] += quietest.lastLeft
        .residual[1] += quietest.lastRight
        return quietest
    }

    mtd startNote(index, key, velocity: u8, group: u32)
    {
        let isPercussion = index == PercussionChannel
        if isPercussion and not hasPercussion(key)
        {
            return
        }

        let channel = ref .channels[index]
        let patch   = isPercussion ? percussionPatch(key) : melodicPatch(channel.program)
        for ref voice in .voices where voice.isActive() and voice.channel == index
        {
            if patch.chokeGroup and voice.patch.chokeGroup == patch.chokeGroup
            {
                voice.fade(.sampleRate)
            }
            else if voice.key == key
            {
                voice.isKeyDown = false
                voice.release()
            }
        }

        let strength = cast(f32, velocity) / 127
        .noteCount += 1

        with let voice = .claimVoice()
        {
            deref voice = {}
            .channel    = index
            .key        = key
            .isKeyDown  = true
            .group      = group
            .age        = me.noteCount
            .patch      = patch
            .velocity   = strength * Math.sqrt(strength)
            .hertz      = patch.fixedHertz > 0 ? patch.fixedHertz : 440 * centsRatio((cast(f32, key) - 69) * 100)
            .start(me.sampleRate)
        }
    }

    mtd stopNote(index, key: u8)
    {
        let isSustained = .channels[index].isSustained
        for ref voice in .voices where voice.isActive() and voice.channel == index and voice.key == key
        {
            voice.isKeyDown = false
            if not isSustained
            {
                voice.release()
            }
        }
    }

    mtd control(index, controller, value: u8)
    {
        let channel = ref .channels[index]
        switch controller
        {
        case 1:
            channel.modulation = value

        case 7:
            channel.volume = value

        case 10:
            channel.pan = value

        case 11:
            channel.expression = value

        case SustainController:
            channel.isSustained = value >= 64
            if not channel.isSustained
            {
                .releaseLiftedKeys(index)
            }

        // The registered parameter 0 is the range of the wheel, in semitones then cents.
        case 101:
            channel.parameter = (channel.parameter & 0x7F) | (cast(u16, value) << 7)

        case 100:
            channel.parameter = (channel.parameter & 0x3F80) | value

        case 98, 99:
            channel.parameter = 0x3FFF

        case 6 where channel.parameter == 0:
            channel.bendSemitones = value

        case 38 where channel.parameter == 0:
            channel.bendCents = value

        case 120:
            for ref voice in .voices where voice.isActive() and voice.channel == index
            {
                voice.fade(.sampleRate)
            }

        // A controller reset leaves the program, the volume and the pan alone.
        case 121:
            channel.modulation  = 0
            channel.expression  = 127
            channel.bend        = 0
            channel.parameter   = 0x3FFF
            channel.isSustained = false
            .releaseLiftedKeys(index)

        case 123 to 127:
            for ref voice in .voices where voice.isActive() and voice.channel == index
            {
                voice.isKeyDown = false
            }

            if not channel.isSustained
            {
                .releaseLiftedKeys(index)
            }
        }
    }

    // Releases the notes the pedal of the channel alone was holding.
    mtd releaseLiftedKeys(index: u8)
    {
        for ref voice in .voices where voice.isActive() and voice.channel == index and not voice.isKeyDown
        {
            voice.release()
        }
    }

    mtd renderBlock()
    {
        var mix: [BlockFrames * 2] f32
        for ref voice in .voices where voice.isActive()
        {
            voice.render(ref .channels[voice.channel], .sampleRate, mix)
        }

        for sample, index in mix
        {
            let side = index & 1
            .residual[side] *= .residualRate
            .pending[index] = limited(sample + .residual[side])
        }

        .pendingFrames = BlockFrames
    }
}
