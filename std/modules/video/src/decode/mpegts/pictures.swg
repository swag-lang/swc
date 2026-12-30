//! Format: Coded pictures of an elementary stream inside an MPEG-2 transport stream.
//! Supported: Access units found by their content, PES presentation times, times derived from the picture order when the stream omits them, and random access points that are not the first picture of a closed group.
//! Not supported: Concealment. A damaged picture is left out with everything up to the next random access point.
//! Role: This file builds the picture index of a transport stream for every start-code-delimited codec.
//
#global namespace MpegTs
#global internal

using Core, Core.Errors

// What one coded unit does to the access unit being collected.
enum UnitRole
{
    Part        // It belongs to the access unit in progress, or to nothing.
    Prefix      // It belongs to the access unit whose picture is still to come.
    Picture     // It is the first unit of another picture, which the parser described.
    Unknown     // It codes a picture that needs a parameter set not yet received.
}

// What the index needs to know about one picture, in terms every codec shares.
struct PictureHeader
{
    order:           s64      // Display order within its group.
    startsGroup:     bool     // The order of this picture and the next ones starts over.
    isSync:          bool     // It decodes without any other picture, and so does what follows it on screen.
    isClosed:        bool     // No picture after this sync picture refers to one before it.
    startsSequence:  bool     // What precedes this sync picture belongs to another sequence.
    changesSequence: bool     // It has other parameters than the pictures of the index.
    isReference:     bool     // Other H.264 pictures can predict from it.
    crossesSync:     bool     // Its references can precede the last sync picture when it is shown before it.
    isHidden:        bool     // It is decoded and never shown.
    isWhole:         bool     // The unit that described it holds its first block.
    needsField:      bool     // One of its two fields has not been read.
    startsRefresh:   bool     // A gradual refresh starts here: a decode can too, and shows what follows its end.
    isExact:         bool     // That refresh gives what a decode from the start would.
    isDelayed:       bool     // It is shown just before the next picture with this mark, and `order` is its rank in the file.
    endsRefresh:     bool     // The refresh started by an earlier picture ends here.
}

// Recognizes the pictures of one codec in its coded units.
interface IPictureParser
{
    // Reads one unit. It can complete `current`, the picture in progress, and fills `next` when
    // it returns `UnitRole.Picture`. `sample` is the index the next picture will get.
    mtd readUnit(unit: *const CodedUnit, sample: u32, current, next: *PictureHeader)->UnitRole fail
        where ends me
        where me apart from unit

    // Adds the closed captions that a unit holds to `captions`.
    mtd readCaptions(unit: *const CodedUnit, captions: *Subtitle.CaptionData)
        where ends captions.pairs
        where captions.pairs apart from unit

    // Records that the picture described last enters the index.
    mtd acceptPicture()
        where ends me

    // Forgets the pictures read so far: the next one does not continue them.
    mtd restart()
        where ends me

    // Returns the cadence the stream declares, or an invalid rate.
    mtd const frameRate()->FrameRate

    // Returns how far the display order advances between two consecutive pictures.
    mtd const orderStep()->s64

    // Configures the decoder with the indexed pictures.
    mtd openStream(stream: *PictureStream, frames: #move Array!{SampleEntry}) fail
        where waits
}

// Added to the order of a delayed picture until the next one gives it a place, past any other order.
private const DelayedOrder = 1_s64 << 40

// The presentation time stated by the PES packet that starts at an elementary stream offset.
struct UnitTime
{
    offset: u64
    time:   ProgramTime
}

// Timing of one indexed picture until the whole stream is known.
private struct PictureTiming
{
    order:    s64
    group:    u32
    epoch:    u32
    hasTime:  bool
    isHidden: bool
}

// A picture left out because it is shown before the first sync picture, and stored after it.
private struct LostPicture
{
    before:  u64     // Rank of the next picture of the index.
    order:   s64
    group:   u32
    hasTime: bool
    ticks:   s64
}

#[Swag.NoCopy]
struct PictureIndex
{
    parser:   maybe IPictureParser
    frames:   Array!{SampleEntry}       // The presentation time counts on the clock of its epoch until the end.
    timings:  Array!{PictureTiming}     // One per frame.
    splitter: CodedUnitSplitter
    times:    Array!{UnitTime}     // Times that no picture has taken yet.

    start:      u64     // First byte of the access unit in progress.
    code:       u64     // Start code of its first unit.
    hasUnits:   bool
    hasPicture: bool
    header:     PictureHeader

    needsSync:    bool = true     // Pictures cannot be decoded before the next sync picture.
    lastSync:     PictureHeader
    group:        u32
    dropped:      u64     // Pictures left out because they could not be decoded.
    captions:     maybe *Subtitle.CaptionData     // Takes the closed captions of the pictures, when they are wanted.
    firstCaption: u64     // Number of the first picture there.
    lost:         Array!{LostPicture}
    leftOut:      u32     // Reference pictures among them since the last one of the index, after its sync picture.

    delayed: u64 = Swag.U64.Max     // The last picture whose place on screen depends on one to come.
    stored:  s64     // Rank in the file of the last picture, for the codecs that have some.

    // The gradual refreshes a decode can start from. The last one can still be in progress, and the
    // stream has nothing right to show before its end when a decode has to start there.
    refreshes:    Array!{H264.RefreshPoint}
    isRefreshing: bool
    opensRefresh: bool
    hidesEarly:   bool     // Pictures shown before this one of the group are hidden.
    firstShown:   s64
    firstGroup:   u32
}

impl PictureIndex
{
    // Takes the next elementary stream bytes.
    mtd accept(bytes: [..] const u8) fail
    {
        var input = bytes
        for
        {
            let found = .splitter.next(input)
            if not found.isComplete
            {
                return
            }

            try .readUnit(ref found.unit)
            input = input[found.consumed to]
        }
    }

    // Takes the next elementary stream bytes, which `source` holds at `offset`.
    mtd acceptStored(source: *ByteSource, offset, size: u64) fail
    {
        try source.seek(offset)
        var left = size
        while left
        {
            let bytes = try source.peek(1)
            let count = Math.min(left, bytes.count)
            try .accept(bytes[until count])
            try source.skip(count)
            left -= count
        }
    }

    mtd addTime(time: ProgramTime)
        where ends .times
    {
        .times.add({.splitter.position, time})
    }

    // Ends the access unit in progress at the current position. When bytes were lost there, it is
    // incomplete, and the pictures after it miss a reference.
    mtd interrupt(isDamaged: bool) fail
    {
        let found = .splitter.finish()
        if found.isComplete and not isDamaged
        {
            try .readUnit(ref found.unit)
        }

        if .hasPicture
        {
            if isDamaged
            {
                .dropped += 1
            }
            else
            {
                try .finishPicture(.splitter.position)
            }
        }

        .placeDelayed(.stored)
        .hasUnits   = false
        .hasPicture = false
        .needsSync  = true
        .dropRefresh()
        discard .takeTimes(.splitter.position)
        .parser!.restart()
    }

    private mtd readUnit(unit: *const CodedUnit) fail
    {
        var next: PictureHeader
        let role = try .parser!.readUnit(unit, cast(u32, .frames.count), ref .header, ref next)
        if role != .Part and .hasPicture
        {
            // The zeros before the start code can end the last slice.
            try .finishPicture(unit.code())
        }

        if not .hasUnits
        {
            .hasUnits = true
            .start    = unit.start
            .code     = unit.code()
        }

        if let captions = .captions
        {
            captions.picture = cast(u32, (.firstCaption + .frames.count))
            .parser.readCaptions(unit, captions)
        }

        if unit.payload + unit.size - .start > MaxAnnexAccessUnit
        {
            fail UnsupportedFormatError{"video stream picture exceeds the size limit"}
        }

        switch role
        {
        case .Picture:
            .header     = next
            .hasPicture = true

        case .Unknown:
            if not .needsSync
            {
                fail InvalidFormatError{"video stream picture lacks its first slice or a parameter set"}
            }

            .dropped  += 1
            .hasUnits = false

        default:
            break
        }
    }

    // Returns the last time stated up to the start code of a picture, and forgets those before.
    private mtd takeTimes(limit: u64)->struct { isStated: bool, time: ProgramTime }
    {
        var count = 0_u64
        while count < .times.count and .times[count].offset <= limit
        {
            count += 1
        }

        if not count
        {
            return {false, {}}
        }

        let last = .times[count - 1]
        .times.removeAtOrdered(0, count)
        return {true, last.time}
    }

    private mtd finishPicture(end: u64) fail
    {
        let size    = end - .start
        let timing  = .takeTimes(.code)
        var picture = .header
        let start   = .start
        .hasPicture = false
        .hasUnits   = false

        // The captions of a picture that is left out go with it.
        defer
        {
            if let captions = .captions
            {
                captions.keepPictures(.firstCaption + .frames.count)
            }
        }

        // A picture shown at once takes the place before its own in the file.
        .stored = picture.isDelayed ? picture.order : picture.order + 1

        // Nothing indexed so far is a reference for it.
        if picture.changesSequence and not .needsSync
        {
            .needsSync = true
            .dropRefresh()
        }

        if .needsSync and not ((picture.isSync or picture.startsRefresh) and picture.isWhole)
        {
            .dropped += 1
            return
        }

        if picture.needsField
        {
            // The pictures that refer to it cannot be decoded either.
            .dropped   += 1
            .needsSync = true
            return
        }

        if .frames.count == MaxAnnexFrames
        {
            fail UnsupportedFormatError{"video stream exceeds 1048576 pictures"}
        }

        if picture.isDelayed
        {
            .placeDelayed(picture.order - 1)
            picture.order += DelayedOrder
        }

        let startsSequence = .needsSync or picture.startsSequence
        let opensRefresh   = .needsSync and not picture.isSync
        if picture.startsGroup or (.needsSync and .frames.count)
        {
            .group += 1
        }

        var crosses = false
        if picture.isSync
        {
            .lastSync = picture
            .lastSync.startsSequence = startsSequence
        }
        else if opensRefresh
        {
            // What precedes its end is hidden, so nothing shown can cross it.
            .lastSync = picture
            .lastSync.isClosed = true
        }
        else if picture.crossesSync and not .lastSync.isClosed and picture.order < .lastSync.order
        {
            // Its references went with whatever preceded the sync picture.
            if .lastSync.startsSequence
            {
                .leftOut += picture.isReference ? 1 : 0
                .dropped += 1
                .lost.add({.frames.count, picture.order, .group, timing.isStated, timing.time.ticks})
                return
            }

            crosses = true
        }

        if picture.isDelayed
        {
            .delayed = .timings.count
        }

        .parser!.acceptPicture()
        .followRefresh(ref picture, opensRefresh)
        .needsSync = false
        .frames.add({
            offset: start,
            size: size,
            presentationTime: timing.time.ticks,
            isSync: picture.isSync or (opensRefresh and .frames.isEmpty()),
            startsSequence: (picture.isSync or opensRefresh) and startsSequence and .frames.count != 0,
            needsBeforeSync: crosses,
            leftOutBefore: picture.isSync or opensRefresh ? 0 : .leftOut})
        .leftOut = 0
        .timings.add({picture.order, .group, timing.time.epoch, timing.isStated, picture.isHidden or .isHiddenEarly(ref picture)})
    }

    // Gives the last delayed picture its place on screen.
    private mtd placeDelayed(order: s64)
    {
        if .delayed == Swag.U64.Max
        {
            return
        }

        let timing = ref .timings[.delayed]
        if .lastSync.order == timing.order
        {
            .lastSync.order = order
        }

        timing.order = order
        .delayed     = Swag.U64.Max
    }

    // Follows the gradual refreshes up to `picture`, the next one of the index. `opensRefresh` says
    // that a decode has to start at it.
    private mtd followRefresh(picture: *const PictureHeader, opensRefresh: bool)
    {
        let sample = cast(u32, .frames.count)
        if .isRefreshing and (picture.isSync or picture.endsRefresh or opensRefresh)
        {
            .completeRefresh(sample, picture.order, isShown: not opensRefresh)
        }

        if picture.isSync or not picture.startsRefresh or .isRefreshing
        {
            return
        }

        // A refresh that only comes close to the original is no use to a seek, which has better
        // places to start from.
        if opensRefresh or picture.isExact
        {
            .refreshes.add({sample: sample, ready: sample})
            .isRefreshing = true
            .opensRefresh = opensRefresh
        }
    }

    // Ends the refresh in progress with picture `sample`, and hides what is shown before when it was
    // the place where a decode had to start. `isShown` tells that this picture is right itself.
    private mtd completeRefresh(sample: u32, order: s64, isShown: bool)
    {
        let refresh = ref .refreshes[.refreshes.count - 1]
        refresh.ready = sample
        .isRefreshing = false
        if not .opensRefresh
        {
            return
        }

        .opensRefresh = false
        for index in refresh.sample until sample where .timings[index].group != .group or .timings[index].order < order or not isShown
        {
            .timings[index].isHidden = true
        }

        .hidesEarly = isShown
        .firstShown = order
        .firstGroup = .group
    }

    private mtd const isHiddenEarly(picture: *const PictureHeader)->bool => .hidesEarly and .group == .firstGroup and picture.order < .firstShown

    // Forgets the refresh that lost bytes interrupt. The pictures of one that a decode had to start
    // with stay hidden up to the next place it can start from.
    private mtd dropRefresh()
    {
        if .isRefreshing and not .opensRefresh
        {
            discard .refreshes.popBack()
            .isRefreshing = false
        }
    }

    // Ends the index: the last refresh can lack its end. Returns false when no picture is left.
    mtd finish()->bool
        where ends .frames
        where ends .timings
    {
        .placeDelayed(.stored)
        if .isRefreshing
        {
            let refresh = .refreshes.popBack()
            .isRefreshing = false
            if .opensRefresh
            {
                .dropped += .frames.count - refresh.sample
                .frames.resize(refresh.sample)
                .timings.resize(refresh.sample)
            }
        }

        return not .frames.isEmpty()
    }

    // Configures the decoder with the pictures of the index.
    mtd openStream(stream: *PictureStream) fail
        where stream.avc keeps me
    {
        stream.avc.refreshes = #move .refreshes
        try .parser!.openStream(stream, #move .frames)
    }

    // Ends the index of a part of a stream, whose last picture can be cut.
    mtd leaveOutLast()
        where ends .frames
        where ends .timings
    {
        if not .finish()
        {
            return
        }

        discard .frames.popBack()
        discard .timings.popBack()
        while not .refreshes.isEmpty() and .refreshes.back().ready >= .frames.count
        {
            discard .refreshes.popBack()
        }
    }

    // Leaves out the last group of a stream that goes on, whose pictures are not all there.
    //
    // The pictures stored before a sync picture are shown before the ones stored after it, so what
    // is left keeps its rank. Returns false when nothing is left.
    mtd keepWholeGroups()->bool
        where ends .frames
        where ends .timings
    {
        var count = .frames.count
        while count
        {
            count -= 1
            if .frames[count].isSync
            {
                break
            }
        }

        // A stream refreshed little by little can have no other sync picture.
        if not .refreshes.isEmpty() and .isCut(.refreshes.back().ready)
        {
            count = Math.max(count, cast(u64, .refreshes.back().ready))
        }

        .frames.resize(count)
        .timings.resize(count)
        while not .refreshes.isEmpty() and .refreshes.back().ready >= count
        {
            discard .refreshes.popBack()
        }

        return count != 0
    }

    // Reports whether every picture stored before `sample` is shown before the ones stored after it.
    private mtd const isCut(sample: u32)->bool
    {
        let group = .timings[sample].group
        var last  = Swag.S64.Min
        for ref timing in .timings[until sample] where timing.group == group
        {
            last = Math.max(last, timing.order)
        }

        for ref timing in .timings[sample until .timings.count] where timing.group == group and timing.order < last
        {
            return false
        }

        return true
    }

    // Completes the times on their own clocks and tells the program clock what they cover.
    mtd settleTimes(clock: *ProgramClock) fail
        where ends clock.epochs
    {
        try .deriveTimes()

        // The last picture of a part lasts as long as the pictures before it do on average.
        var first = 0_u64
        while first < .frames.count
        {
            let epoch = .timings[first].epoch
            var end   = first
            var low   = Swag.S64.Max
            var high  = Swag.S64.Min
            var shown = 0_s64
            while end < .frames.count and .timings[end].epoch == epoch
            {
                if not .timings[end].isHidden
                {
                    low   = Math.min(low, .frames[end].presentationTime)
                    high  = Math.max(high, .frames[end].presentationTime)
                    shown += 1
                }

                end += 1
            }

            if shown
            {
                let duration = shown > 1 ? (high - low) / (shown - 1) : .nominalDuration()
                clock.coverPictures({epoch, low}, 0)
                clock.coverPictures({epoch, high}, duration)
            }

            first = end
        }
    }

    private mtd const nominalDuration()->s64
    {
        let rate = .parser!.frameRate()
        return rate.isValid() ? cast(s64, ClockRate) * rate.denominator() / rate.numerator() : cast(s64, ClockRate) / 25
    }

    // Returns when each picture is shown, in seconds, or a negative time for one that is not. The
    // pictures must have their final times.
    mtd const displaySeconds()->Array!{f64}
    {
        var result: #returntype
        result.reserve(.frames.count)
        for ref frame in .frames
        {
            result.add(frame.presentationTime == NoDisplaySampleTime ? -1 : cast(f64, frame.presentationTime) / cast(f64, ClockRate))
        }

        return result
    }

    // Moves every picture to the timeline all tracks share.
    //
    // `marks` receives the clock of one picture out of `interval`, and of the first one of each clock.
    mtd resolveTimes(clock: *const ProgramClock, marks: *Array!{ClockMark}, interval: u64)
        where ends .timings
        where ends marks
    {
        var count = interval
        var epoch = 0_u32
        for ref frame, index in .frames
        {
            let timing = .timings[index]
            if timing.isHidden
            {
                frame.presentationTime = NoDisplaySampleTime
                continue
            }

            let time = clock.resolve({timing.epoch, frame.presentationTime})
            if count >= interval or timing.epoch != epoch
            {
                marks.add({frame.offset, time, time - frame.presentationTime})
                count = 0
                epoch = timing.epoch
            }

            count += 1
            frame.presentationTime = time
        }

        .timings.free()
    }

    // Turns the time stated for each picture, the slot it is stored in, into the slot it is shown
    // in. The pictures of a group share their slots out in display order, those left out included.
    //
    // A picture without a time follows the one before it. This replaces `settleTimes` and
    // `resolveTimes` for a container that numbers its pictures.
    mtd placeInSlots()
        where ends .timings
    {
        const Nobody = Swag.U64.Max
        var next  = 0_s64
        var taken = 0_u64
        for ref frame, index in .frames
        {
            while taken < .lost.count and .lost[taken].before == index
            {
                let lost = ref .lost[taken]
                lost.ticks = Math.max(lost.hasTime ? lost.ticks : next, next)
                next       = lost.ticks + 1
                taken      += 1
            }

            frame.presentationTime = Math.max(.timings[index].hasTime ? frame.presentationTime : next, next)
            next = frame.presentationTime + 1
        }

        var first  = 0_u64
        var placed = 0_u64
        while first < .frames.count
        {
            var shown: Array!{struct { order: s64, picture: u64 }}
            var slots: Array!{s64}
            var end = first
            while end < .frames.count and .timings[end].group == .timings[first].group
            {
                if .timings[end].isHidden
                {
                    .frames[end].presentationTime = NoDisplaySampleTime
                }
                else
                {
                    shown.add({.timings[end].order, end})
                    slots.add(.frames[end].presentationTime)
                }

                end += 1
            }

            while placed < taken and .lost[placed].group <= .timings[first].group
            {
                if .lost[placed].group == .timings[first].group
                {
                    shown.add({.lost[placed].order, Nobody})
                    slots.add(.lost[placed].ticks)
                }

                placed += 1
            }

            slots.sort()
            shown.sort(func(a, b) => a.order <=> b.order)
            for slot, rank in slots where shown[rank].picture != Nobody
            {
                .frames[shown[rank].picture].presentationTime = slot
            }

            first = end
        }

        .timings.free()
    }

    // Gives a time to the pictures whose PES packets state none.
    //
    // Within a group, the distance between two pictures on screen is proportional to the
    // distance between their orders. The scale is the one the stated times show.
    private mtd deriveTimes() fail
    {
        var isComplete = true
        for ref timing in .timings where not timing.hasTime
        {
            isComplete = false
            break
        }

        if isComplete
        {
            return
        }

        let scale = try .orderScale()
        var first = 0_u64
        while first < .timings.count
        {
            var end    = first + 1
            var lowest = .timings[first].order
            while end < .timings.count and .timings[end].group == .timings[first].group
            {
                lowest = Math.min(lowest, .timings[end].order)
                end    += 1
            }

            var anchor = first
            while anchor < end and not .timings[anchor].hasTime
            {
                anchor += 1
            }

            var origin = ProgramTime{}
            var order  = lowest
            if anchor < end
            {
                origin = {.timings[anchor].epoch, .frames[anchor].presentationTime}
                order  = .timings[anchor].order
            }
            else if first
            {
                // Nothing in this group has a time: it follows the last picture shown before it.
                let last = .latestBefore(first)
                origin = {last.epoch, last.ticks + cast(s64, Math.round(scale * cast(f64, .parser!.orderStep())))}
            }
            else
            {
                fail UnsupportedFormatError{"MPEG transport stream starts with pictures without a presentation time"}
            }

            for index in first until end
            {
                let timing = ref .timings[index]
                if timing.hasTime
                {
                    origin = {timing.epoch, .frames[index].presentationTime}
                    order  = timing.order
                    continue
                }

                timing.epoch   = origin.epoch
                timing.hasTime = true
                .frames[index].presentationTime = origin.ticks + cast(s64, Math.round(scale * cast(f64, timing.order - order)))
            }

            first = end
        }
    }

    // Returns the latest time of the group that ends before picture `end`.
    private mtd const latestBefore(end: u64)->ProgramTime
    {
        var index  = end - 1
        var result = ProgramTime{.timings[index].epoch, .frames[index].presentationTime}
        let group  = .timings[index].group
        while index and .timings[index - 1].group == group
        {
            index -= 1
            if .timings[index].epoch == result.epoch
            {
                result.ticks = Math.max(result.ticks, .frames[index].presentationTime)
            }
        }

        return result
    }

    // Returns the clock ticks one step of the display order stands for.
    private mtd const orderScale()->f64 fail
    {
        var ticks, orders = 0_s64
        var previous      = Swag.U64.Max
        for ref timing, index in .timings where timing.hasTime
        {
            if previous != Swag.U64.Max
            {
                let before = ref .timings[previous]
                if before.group == timing.group and
                   before.epoch == timing.epoch and
                   timing.order != before.order
                {
                    let isLater = timing.order > before.order
                    let step    = .frames[index].presentationTime - .frames[previous].presentationTime
                    ticks  += isLater ? step : -step
                    orders += Math.abs(timing.order - before.order)
                }
            }

            previous = index
        }

        if ticks > 0 and orders
        {
            return cast(f64, ticks) / cast(f64, orders)
        }

        let rate = .parser!.frameRate()
        if not rate.isValid()
        {
            fail UnsupportedFormatError{"MPEG transport stream omits presentation times and declares no frame rate"}
        }

        return cast(f64, ClockRate) / rate.framesPerSecond() / cast(f64, .parser.orderStep())
    }
}
