//! Format: Subtitles of an elementary stream inside an MPEG-2 transport stream.
//! Supported: DVB subtitles, with every service a stream declares, the presentation graphics of Blu-ray discs, and the subtitle pages of teletext.
//! Not supported: The text subtitles of Blu-ray discs.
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

    teletext:  Subtitle.TeletextDecoder     // Used instead of `tracks` for a stream of teletext.
    pageTimes: Array!{ProgramTime}          // Time of every packet of teletext.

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
        if track.codec == .Teletext
        {
            discard .teletext.open(services)
            return
        }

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
        where ends .layout.checkpoints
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
        if .isWhole and not .teletext.pages.isEmpty() and .pageTimes.count < Swag.U32.Max
        {
            .teletext.accept(.unit.toSlice(), cast(u32, .pageTimes.count))
            .pageTimes.add(.unitTime)
        }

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

    // Adds one text track to `result` for each page of teletext that shows something. The last text of a
    // page stays until `end`.
    mtd takePages(clock: *const ProgramClock, end: f64, result: *Array!{Subtitle.Track})
    {
        .teletext.finish()
        for ref page in .teletext.pages
        {
            let magazine = page.magazine ? page.magazine : 8
            var track    = Subtitle.Track.create(Format.toString("Teletext %{X}", magazine << 8 | page.number), page.language.toString(), .Teletext)
            for ref showing, index in page.showings where not showing.text.isEmpty()
            {
                let isLast = index + 1 == page.showings.count
                let start  = Math.max(.secondsOf(clock, showing.packet), 0)
                let finish = isLast ? end : .secondsOf(clock, page.showings[index + 1].packet)
                if finish > start
                {
                    track.addShownCue(start, finish, showing.text.toString())
                }
            }

            if track.cueCount()
            {
                track.sortCues()
                result.add(#move track)
            }
        }

        .teletext = {}
        .pageTimes.free()
    }

    private mtd const secondsOf(clock: *const ProgramClock, packet: u32)->f64 => cast(f64, clock.resolve(.pageTimes[packet])) / cast(f64, ClockRate)
}
