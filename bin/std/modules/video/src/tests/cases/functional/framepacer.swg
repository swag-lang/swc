#global if #command == Swag.CompilerCommand.Test
#global private

using Swag, Core.Errors, Audio

// Fractional frame rates stay on one exact clock over four hours without duration drift.
#test
{
    let rate  = expect FrameRate.create(30_000, 1_001)
    var pacer = expect FramePacer.create(rate, 1_000_000_000, 90_000)
    const Start = 1_000_000_000_000_u64
    var slot: FrameSlot
    Swag.require(expect pacer.tryAccept(Start, ref slot))
    Swag.require(slot.index == 0 and slot.decodeTime == 0 and slot.duration == 3003)
    Swag.require(slot.skippedFrames == 0)
    Swag.require(not expect pacer.tryAccept(Start + 33_366_666, ref slot))
    Swag.require(slot.index == 0)
    Swag.require(expect pacer.tryAccept(Start + 33_366_667, ref slot))
    Swag.require(slot.index == 1 and slot.decodeTime == 3003 and slot.duration == 3003)
    Swag.require(expect pacer.tryAccept(Start + 100_100_000, ref slot))
    Swag.require(slot.index == 3 and slot.decodeTime == 9009 and slot.skippedFrames == 1)
    Swag.require(expect pacer.tryAccept(Start + 4_u64 * 60 * 60 * 1_000_000_000, ref slot))
    Swag.require(slot.index == 431_568 and slot.decodeTime == slot.index * 3003)
    Swag.require(slot.duration == 3003 and slot.skippedFrames == 431_564)
    Swag.require(expect pacer.tryAccept(Start + 10_u64 * 24 * 60 * 60 * 1_000_000_000, ref slot))
    Swag.require(slot.index == 25_894_105 and slot.decodeTime == slot.index * 3003)
}

// Integer clock ticks alternate frame durations while late pictures report skipped slots.
#test
{
    var pacer = expect FramePacer.create(expect FrameRate.create(60, 1), 1000, 1000)
    var slot: FrameSlot
    Swag.require(expect pacer.tryAccept(10_000, ref slot))
    Swag.require(slot.duration == 17)
    Swag.require(expect pacer.tryAccept(10_017, ref slot))
    Swag.require(slot.index == 1 and slot.decodeTime == 17 and slot.duration == 16)
    Swag.require(expect pacer.tryAccept(10_034, ref slot))
    Swag.require(slot.index == 2 and slot.decodeTime == 33 and slot.duration == 17)
    Swag.require(expect pacer.tryAccept(10_100, ref slot))
    Swag.require(slot.index == 6 and slot.decodeTime == 100 and slot.skippedFrames == 3)
    let missed = expect pacer.slotAt(5)
    Swag.require(missed.index == 5 and missed.decodeTime == 83)
    Swag.require(missed.duration == 17 and missed.skippedFrames == 0)
}

// A shared recording origin preserves the first sound and picture offsets.
#test
{
    let rate  = expect FrameRate.create(30, 1)
    var video = expect FramePacer.createWithOrigin(rate, 1_000_000_000, 90_000, 1_000_000_000)
    var audio = expect SampleTimeline.createWithOrigin(48_000, 1_000_000_000, 1_000_000_000)
    var slot: FrameSlot
    Swag.require(expect video.tryAccept(1_100_000_000, ref slot))
    let samples = expect audio.place(1_100_000_000, 480)
    Swag.require(slot.index == 3 and slot.decodeTime == 9_000 and slot.skippedFrames == 3)
    Swag.require(samples.startSample == 4_800 and samples.silenceFrames == 4_800)
    Swag.require(samples.acceptedFrames == 480)
}

// Invalid clocks and a backwards timestamp leave the accepted position intact.
#test
{
    let rate = expect FrameRate.create(60, 1)
    var rejected: Swag.Error
    discard catch FramePacer.create(rate, 0, 90_000) into rejected
    Swag.require(rejected.value() is BadParameterError)
    discard catch FramePacer.create(rate, 1_000_000_000, 30) into rejected
    Swag.require(rejected.value() is BadParameterError)
    discard catch FramePacer.create(expect FrameRate.create(1, Swag.U32.Max), 1, Swag.U32.Max) into rejected
    Swag.require(rejected.value() is BadParameterError)

    var reduced = expect FramePacer.create(expect FrameRate.create(1_000_000_000, 1_000_000_000),
                                           1_000_000_000,
                                           90_000)
    var reducedSlot: FrameSlot
    Swag.require(expect reduced.tryAccept(0, ref reducedSlot))
    Swag.require(expect reduced.tryAccept(1_000_000_000, ref reducedSlot))
    Swag.require(reducedSlot.index == 1 and reducedSlot.decodeTime == 90_000)

    var pacer = expect FramePacer.create(rate, 1_000, 90_000)
    var slot: FrameSlot
    Swag.require(expect pacer.tryAccept(0, ref slot))
    discard catch pacer.tryAccept(Swag.U64.Max, ref slot) into rejected
    Swag.require(rejected.value() is OverflowError)
    Swag.require(expect pacer.tryAccept(17, ref slot))
    Swag.require(slot.index == 1 and slot.decodeTime == 1500)
    discard catch pacer.tryAccept(16, ref slot) into rejected
    Swag.require(rejected.value() is BadParameterError)
}

// An ignored picture still advances the monotonic input clock, without changing the output slot.
#test
{
    var pacer = expect FramePacer.create(expect FrameRate.create(60, 1), 1000, 1000)
    var slot: FrameSlot
    Swag.require(expect pacer.tryAccept(0, ref slot))

    let accepted = slot
    slot = FrameSlot{99, 88, 77, 66}
    Swag.require(not expect pacer.tryAccept(10, ref slot))
    Swag.require(slot.index == 99 and slot.decodeTime == 88 and slot.duration == 77 and slot.skippedFrames == 66)

    var rejected: Swag.Error
    discard catch pacer.tryAccept(9, ref slot) into rejected
    Swag.require(rejected.value() is BadParameterError)
    Swag.require(slot.index == 99 and slot.decodeTime == 88 and slot.duration == 77 and slot.skippedFrames == 66)

    Swag.require(accepted.index == 0)
    Swag.require(expect pacer.tryAccept(17, ref slot))
    Swag.require(slot.index == 1 and slot.decodeTime == 17)
}
