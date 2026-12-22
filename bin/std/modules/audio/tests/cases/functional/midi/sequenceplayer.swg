#global private

using Swag, Core

const Rate = 44_100_u32

func readSeconds(player: *Midi.SequencePlayer, from, seconds: f64)->Array!{s16}
{
    var result: #returntype
    result.resize(cast(u64, seconds * Rate) * 2)
    let source: ISampleSource = player
    source.readFrames(cast(u64, from * Rate), result.toSlice())
    return result
}

// Returns the pitch of the left channel from the times it crosses zero upward.
func crossingHertz(samples: [..] const s16)->f64
{
    var first, last, count: u64
    for frame in 1 until samples.count / 2 where samples[frame * 2 - 2] < 0 and samples[frame * 2] >= 0
    {
        first = count ? first : frame
        last  = frame
        count += 1
    }

    return count > 1 ? cast(f64, count - 1) * Rate / cast(f64, last - first) : 0
}

func requireHertz(samples: [..] const s16, expected: f64)
{
    let hertz = crossingHertz(samples)
    Swag.require(Math.abs(hertz - expected) < expected * 0.01, Format.toString("% Hz, expected %", hertz, expected))
}

func firstSound(samples: [..] const s16)->u64
{
    for sample, index in samples where sample
    {
        return index / 2
    }

    return Swag.U64.Max
}

// A flute from 0.5 to 1.5 seconds, then the octave from 2 to 3, on two groups.
func melody()->Midi.SequencePlayer
{
    var events: Array!{Midi.Event}
    events.add({0, 0, 0xC0, 73, 0})
    events.add({0.5, 0, 0x90, 69, 100})
    events.add({1.5, 0, 0x80, 69, 0})
    events.add({2, 1, 0x90, 81, 100})
    events.add({3, 1, 0x90, 81, 0})
    return expect Midi.SequencePlayer.create(#move events, 3)
}

func failsCreate(events: #move Array!{Midi.Event}, seconds: f64)->bool
{
    var outcome: Swag.Error
    discard catch Midi.SequencePlayer.create(#move events, seconds) into outcome
    return outcome.value() is Errors.BadParameterError
}

// Notes start and stop at their time and pitch, and the piece ends in silence.
#test
{
    var player = melody()
    let piece  = readSeconds(ref player, 0, 5)
    let onset  = firstSound(piece.toSlice())
    Swag.require(onset > Rate / 2 - 32 and onset < Rate / 2 + 200, Format.toString("onset at %", onset))

    let frames = piece.toSlice()
    requireHertz(frames[Rate * 2 * 7 / 10 until Rate * 2 * 14 / 10], 440)
    requireHertz(frames[Rate * 2 * 22 / 10 until Rate * 2 * 29 / 10], 880)
    Swag.require(firstSound(frames[Rate * 2 * 18 / 10 until Rate * 2 * 19 / 10]) == Swag.U64.Max)
    Swag.require(firstSound(frames[Rate * 2 * 35 / 10 to ]) == Swag.U64.Max)
}

// A seek plays what is held there with its program, and a run read in pieces is the same run.
#test
{
    var player = melody()
    let middle = readSeconds(ref player, 1, 0.3)
    requireHertz(middle.toSlice(), 440)

    let rest = readSeconds(ref player, 1.8, 0.1)
    Swag.require(firstSound(rest.toSlice()) == Swag.U64.Max)

    let whole = readSeconds(ref player, 0, 1)
    var other = melody()
    var at    = 0_u64
    while at < whole.count
    {
        var piece:  [606] s16
        let count = Math.min(cast(u64, piece.count), whole.count - at)
        let source: ISampleSource = ref other
        source.readFrames(at / 2, piece[until count])
        Swag.require(Slice.equals(piece[until count], whole.toSlice()[at until at + count]))
        at += count
    }
}

// A silenced group is not heard, whether it is silenced before or during its note.
#test
{
    var player = melody()
    player.setAudibleGroups([false])
    let muted = readSeconds(ref player, 0, 3)
    let onset = firstSound(muted.toSlice())
    Swag.require(onset > 2 * Rate - 32 and onset < 2 * Rate + 200)

    player.setAudibleGroups([])
    discard readSeconds(ref player, 0, 1)
    player.setAudibleGroups([false, true])
    discard readSeconds(ref player, 1, 0.1)
    Swag.require(firstSound(readSeconds(ref player, 1.1, 0.2).toSlice()) == Swag.U64.Max)
}

#test
{
    var unordered: Array!{Midi.Event}
    unordered.add({1, 0, 0x90, 60, 100})
    unordered.add({0.5, 0, 0x80, 60, 0})
    Swag.require(failsCreate(#move unordered, 2))

    var system: Array!{Midi.Event}
    system.add({0, 0, 0xF0, 0, 0})
    Swag.require(failsCreate(#move system, 2))
    Swag.require(failsCreate({}, -1) and failsCreate({}, Swag.F64.NaN) and failsCreate({}, 1e9))
}

// A voice plays a computed sound to its end, seeks in it, and has no payload to read apart.
#test
{
    expect createNoSoundEngine()
    defer destroyEngine()
    var player = melody()
    let sound  = expect player.sound()
    Swag.require(sound.sampleFrameCount() == 5 * Rate and sound.durationInSeconds() == 5)
    Swag.require(sound.numChannels() == 2 and sound.sampleEncoding() == .Pcm16 and not sound.isDataPreloaded())

    let voice = expect Voice.create(ref sound)
    defer voice.destroy()
    expect voice.seekSampleFrame(4 * Rate)
    expect voice.play()
    discard expect voice.updateNoSound()
    Swag.require(voice.playbackSampleFrame() == 5 * Rate and player.position == 5 * Rate)

    var outcome: Swag.Error
    discard catch sound.readPayload(0, 16) into outcome
    Swag.require(outcome.value() is Errors.UnsupportedFormatError)
    discard catch SoundFile.fromSource(ref player, 0, 2, 100) into outcome
    Swag.require(outcome.value() is Errors.BadParameterError)
    discard catch SoundFile.fromSource(ref player, Rate, 9, 100) into outcome
    Swag.require(outcome.value() is Errors.BadParameterError)
}
