//! Format: Subtitle pictures of an elementary stream inside an MPEG-2 transport stream.
//! Supported: DVB subtitles, with every service a stream declares, and the presentation graphics of Blu-ray discs.
//! Not supported: Teletext and the text subtitles of Blu-ray discs.
//! Role: This file gathers the packets of one stream and their times while the stream is read once.
//
#global namespace MpegTs
#global internal

using Core, Core.Errors

// Bytes of a subtitling descriptor for one service: language, kind, and two page numbers.
private const ServiceBytes = 8_u64

#[Swag.NoCopy]
struct SubtitleIndex
{
    tracks:  Array!{Subtitle.PictureTrack}     // One for each service of the stream.
    times:   Array!{Array!{ProgramTime}}       // Time of every set of each track.
    payload: PayloadReader
    layout:  ElementaryLayout

    unit:     Array!{u8}     // Bytes of the packet in progress.
    unitAt:   u64            // Their elementary stream offset.
    unitTime: ProgramTime
    isWhole:  bool     // Nothing is missing from the packet in progress so far.
}

impl SubtitleIndex
{
    mtd open(track: *const Track, path: string)
    {
        let services = track.services.toSlice()
        for index in Math.max(services.count / ServiceBytes, 1)
        {
            var result: Subtitle.PictureTrack
            result.format   = track.subtitleFormat
            result.language = track.language
            result.path     = path
            if services.count >= ServiceBytes
            {
                let service = services[index * ServiceBytes until (index + 1) * ServiceBytes]
                result.language = Text.decode(service[until 3], .Windows1252)
                result.setup.add(service[4 until ServiceBytes])
            }

            .tracks.add(#move result)
            .times.add({})
        }
    }

    // Takes bytes the payload reader delivered.
    mtd accept(span: PayloadSpan, clock: *ProgramClock)
    {
        if span.startsUnit
        {
            .finish()
            .unitAt  = .layout.count
            .isWhole = span.hasTime
            if span.hasTime
            {
                .unitTime = clock.place(span.time, drives: false)
            }
        }
        else if not span.follows
        {
            .isWhole = false
        }

        .layout.append(span)
        if .isWhole and .unit.count + span.bytes.count <= Subtitle.MaxPacketBytes
        {
            .unit.add(span.bytes)
        }
        else
        {
            .isWhole = false
        }
    }

    // Hands the packet in progress to the tracks. A packet that lost bytes is left out.
    mtd finish()
    {
        if .isWhole
        {
            for ref track, index in .tracks where track.addPacket(.unit.toSlice(), .unitAt, .unit.count, 0, 0)
            {
                .times[index].add(.unitTime)
            }
        }

        .unit.clear()
        .isWhole = false
    }

    // Places the cues on the closed clock. The layout is borrowed: this index must stay where it is.
    mtd placeCues(clock: *const ProgramClock)
    {
        for ref track, index in .tracks
        {
            track.layout = ref .layout
            for ref set, rank in track.sets
            {
                set.startSeconds = cast(f64, clock.resolve(.times[index][rank])) / cast(f64, ClockRate)
            }

            track.closeCues()
        }

        .unit.free()
        .times.free()
    }
}
