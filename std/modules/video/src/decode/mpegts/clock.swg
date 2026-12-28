//! Format: Program clocks and presentation times of an MPEG-2 transport stream.
//! Supported: 33-bit counters that wrap, signalled and unsignalled clock breaks, and programs without a clock.
//! Role: This file places the times of every track of a program on one timeline that never goes back.
//
#global #[Swag.StrictSafety]
#global namespace MpegTs
#global internal

using Core

// A clock reference repeats at least every tenth of a second. One that moves this far ahead, or
// a presentation time this far from its clock, belongs to another recording.
private const MaxClockStep = 10 * cast(s64, ClockRate)

// A multiplexer that rewrites clock references can put one before the last, by less than the
// tenth of a second that may separate two of them.
private const MaxClockJitter = cast(s64, ClockRate) / 10

// The most a clock can move across a signalled break and still count as the same clock.
private const MaxSignalledStep = cast(s64, ClockRate)

// The most a picture can precede the one before it in decoding order, without a clock to ask.
private const MaxReorderStep = cast(s64, ClockRate)

// A presentation time on the clock of one continuous part of the stream.
struct ProgramTime
{
    epoch: u32     // Index of that part.
    ticks: s64     // Position on its clock, which does not wrap.
}

// The stretch of a clock some tracks cover.
private struct ClockRange
{
    isUsed: bool
    start:  s64
    end:    s64
}

impl ClockRange
{
    mtd cover(start, end: s64)
    {
        .start  = .isUsed ? Math.min(.start, start) : start
        .end    = .isUsed ? Math.max(.end, end) : end
        .isUsed = true
    }
}

// What the tracks of a program cover on the clock of one part.
private struct ClockEpoch
{
    pictures: ClockRange
    sounds:   ClockRange
    shift:    s64     // Distance from this clock to the common timeline.
}

// Follows the clock of a program through its packets.
struct ProgramClock
{
    epochs:       Array!{ClockEpoch}
    current:      u32
    hasReference: bool
    raw:          u64      // Last 33-bit value seen.
    ticks:        s64      // The same instant without wrapping.
    isPacketized: bool     // The program sent clock references.
}

impl ProgramClock
{
    // Returns the shortest way from one counter value to another around their common modulus.
    func distance(origin, target: u64)->s64
    {
        let forward = cast(s64, (target + cast(u64, ClockModulo) - origin) & cast(u64, ClockModulo - 1))
        return forward >= ClockModulo / 2 ? forward - ClockModulo : forward
    }

    // Takes a clock reference of the program.
    mtd observe(value: u64, isSignalled: bool)
    {
        if not .hasReference
        {
            .restart(value)
            .isPacketized = true
            return
        }

        let step = distance(.raw, value)
        if not .isPacketized
        {
            // Presentation times drove the clock until now, and they run ahead of it.
            .isPacketized = true
            if Math.abs(step) > MaxClockStep
            {
                .startEpoch(value)
                return
            }
        }
        else if step < -MaxClockJitter or step > (isSignalled ? MaxSignalledStep : MaxClockStep)
        {
            .startEpoch(value)
            return
        }

        .raw   = value
        .ticks += step
    }

    // Places a presentation time. In a program without clock references, the times of the
    // track that `drives` the timeline replace them.
    mtd place(value: u64, drives: bool)->ProgramTime
    {
        if not .hasReference
        {
            .restart(value)
        }

        let step = distance(.raw, value)
        if .isPacketized
        {
            // The first times of a new clock can come just before its first reference.
            if Math.abs(step) > MaxClockStep
            {
                return {.current + 1, cast(s64, value)}
            }

            return {.current, .ticks + step}
        }

        if drives
        {
            if step < -MaxReorderStep or step > MaxClockStep
            {
                .startEpoch(value)
                return {.current, .ticks}
            }

            .raw   = value
            .ticks += step
            return {.current, .ticks}
        }

        return {.current, .ticks + step}
    }

    mtd coverPictures(time: ProgramTime, duration: s64)
        where ends .epochs
    {
        .epochAt(time.epoch).pictures.cover(time.ticks, time.ticks + duration)
    }

    mtd coverSounds(time: ProgramTime, duration: s64)
        where ends .epochs
    {
        .epochAt(time.epoch).sounds.cover(time.ticks, time.ticks + duration)
    }

    // Lays the parts end to end and moves the first track to start at zero.
    //
    // Pictures decide where a part begins: a sound that overlaps the part before it loses a
    // packet unnoticed, while a picture out of its place shows.
    mtd close()
    {
        var hasEnd: bool
        var end:    s64
        for ref epoch in .epochs
        {
            let pictures = epoch.pictures
            let sounds   = epoch.sounds
            if not pictures.isUsed and not sounds.isUsed
            {
                continue
            }

            let start = pictures.isUsed ? pictures.start : sounds.start
            if hasEnd
            {
                epoch.shift = end - start
            }
            else
            {
                epoch.shift = -(sounds.isUsed ? Math.min(start, sounds.start) : start)
                hasEnd      = true
            }

            end = Math.max(end, (pictures.isUsed ? pictures.end : sounds.end) + epoch.shift)
        }
    }

    // Returns a time on the common timeline. The clock must be closed.
    mtd const resolve(time: ProgramTime)->s64 => time.ticks + .epochs[time.epoch].shift

    private mtd restart(value: u64)
    {
        .hasReference = true
        .raw          = value
        .ticks        = cast(s64, value)
    }

    private mtd startEpoch(value: u64)
    {
        .current += 1
        .restart(value)
    }

    private mtd epochAt(index: u32)->*ClockEpoch
    {
        if index >= .epochs.count
        {
            .epochs.resize(cast(u64, index) + 1)
        }

        return ref .epochs[index]
    }
}
