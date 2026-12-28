#global #[Swag.StrictSafety]
#global namespace Midi

using Core, Core.Errors

private const TailSeconds = 2.0_f64     // Silence kept after the piece for its last notes to die.
private const MaxSeconds  = 7.0_f64 * 24 * 3600

// One channel message at its time in a piece.
public struct Event
{
    public
    {
        seconds: f64     // Time from the start of the piece, tempo changes applied.
        group:   u32     // Part the message belongs to, such as the index of its track.
        status:  u8      // Kind of message and channel, from 0x80 to 0xEF.
        data1:   u8      // First data byte, from 0 to 127.
        data2:   u8      // Second data byte, or zero for a message that has one.
    }
}

// Plays a list of timed MIDI messages through a [[Audio.Midi.Synthesizer]], from any position.
//
// The player is an [[Audio.ISampleSource]]: give it to [[Audio.SoundFile.fromSource]], or call
// [[Audio.Midi.SequencePlayer.sound]], to hear it through a [[Audio.Voice]]. Samples are computed as
// they are read, so a long piece costs its messages and no more. A seek reads the messages before the
// new position for the programs, controllers and pedals they set, and starts again the pitched notes
// still held there. Frames past the end of the piece carry its last notes for two seconds.
//
// The player must stay where it is and outlive the sounds and voices made from it. One voice reads
// it at a time; its methods may be called from another thread meanwhile.
#[Swag.NoCopy]
#[Swag.Opaque]
public struct SequencePlayer
{
    internal
    {
        synthesizer: Synthesizer
        events:      Array!{Event}
        sampleRate:  u32
        frameCount:  u64
        nextEvent:   u64              // First message not sent yet.
        position:    u64              // Frame the next read continues from.
        origin:      u64              // Frame the synthesizer started from, which its blocks count from.
        silenced:    Array!{bool}     // Whether each group is silenced; groups past the end are heard.
        lock:        Swag.Mutex       // Keeps a change of groups out of a read.
    }
}

public impl SequencePlayer
{
    // Takes `events`, in time order, and plays them over `durationSeconds`.
    //
    // Fails with [[Core.Errors.BadParameterError]] when a message is not a channel message, stands
    // before the one that precedes it, or when the duration is negative or over seven days. Messages
    // past the duration are sent only while the tail of the piece sounds.
    func create(events: #move Array!{Event}, durationSeconds: f64, sampleRate: u32 = 44_100)->SequencePlayer fail
    {
        if not Math.isFinite(durationSeconds) or durationSeconds < 0 or durationSeconds > MaxSeconds
        {
            fail BadParameterError{"a sequence needs a duration of at most seven days"}
        }

        var previous = 0.0_f64
        for event in events
        {
            if event.status < 0x80 or event.status >= 0xF0 or not (event.seconds >= previous)
            {
                fail BadParameterError{"a sequence needs channel messages in time order"}
            }

            previous = event.seconds
        }

        with var result: #returntype
        {
            .synthesizer = try Synthesizer.create(sampleRate)
            .sampleRate  = sampleRate
            .frameCount  = cast(u64, Math.ceil((durationSeconds + TailSeconds) * sampleRate))
            .events      = #move events
        }

        return result
    }

    // Returns the stereo sound a voice plays the piece from, its two seconds of tail included.
    //
    // The sound borrows the player.
    mtd sound()->SoundFile fail => try SoundFile.fromSource(me, .sampleRate, 2, .frameCount)

    // Chooses which groups are heard, one element per group from 0; the groups past its end are heard.
    //
    // The notes a group is sounding fade out when it is silenced. One that is heard again plays from
    // its next note.
    mtd setAudibleGroups(audible: [..] const bool)
        where ends .silenced
    {
        Sync.scopedLock(ref .lock)
        .silenced.resize(audible.count)
        for isHeard, group in audible
        {
            .silenced[group] = not isHeard
            if not isHeard
            {
                .synthesizer.silenceGroup(cast(u32, group))
            }
        }
    }
}

private impl SequencePlayer
{
    mtd isSilenced(group: u32)->bool => group < .silenced.count and .silenced[group]

    mtd eventFrame(event: *const Event)->u64 => cast(u64, Math.round(event.seconds * .sampleRate))

    // Sends a message, unless it starts a note of a silenced group.
    mtd send(event: *const Event)
        where never locks
    {
        if event.status >> 4 != 0x9 or not event.data2 or not .isSilenced(event.group)
        {
            .synthesizer.send(event.status, event.data1, event.data2, event.group)
        }
    }

    // Brings the synthesizer to the state the piece has reached at `frame`.
    mtd moveTo(frame: u64)
        where never locks
    {
        .synthesizer.reset()
        .nextEvent = 0
        .position  = frame
        .origin    = frame

        // Each channel and key keeps the message of the note it holds, counted from 1.
        var held: [16 * 128] u64
        while .nextEvent < .events.count
        {
            let event = ref .events[.nextEvent]
            if .eventFrame(event) >= frame
            {
                break
            }

            .nextEvent += 1
            let kind = event.status >> 4
            if kind != 0x8 and kind != 0x9
            {
                .send(event)
                continue
            }

            // The percussion sounds of the past are over.
            let channel = event.status & 0x0F
            if channel != 9
            {
                held[cast(u64, channel) * 128 + (event.data1 & 0x7F)] = kind == 0x9 and event.data2 ? .nextEvent : 0
            }
        }

        for index in held where index
        {
            .send(ref .events[index - 1])
        }
    }
}

public impl ISampleSource for SequencePlayer
{
    mtd impl readFrames(firstFrame: u64, samples: [..] f32)
    {
        Sync.scopedLock(ref .lock)
        if firstFrame != .position
        {
            .moveTo(firstFrame)
        }

        // The synthesizer reads its messages once per block, so each block is given the messages
        // nearest to its start.
        var written = 0_u64
        while written < samples.count
        {
            let inBlock = (.position - .origin) % BlockFrames
            if not inBlock
            {
                while .nextEvent < .events.count and
                      .eventFrame(ref .events[.nextEvent]) < .position + BlockFrames / 2
                {
                    .send(ref .events[.nextEvent])
                    .nextEvent += 1
                }
            }

            let count = Math.min((BlockFrames - inBlock) * 2, samples.count - written)
            .synthesizer.render(samples[written until written + count])
            written   += count
            .position += count / 2
        }
    }
}
