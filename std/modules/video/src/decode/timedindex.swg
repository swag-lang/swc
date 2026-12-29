//! Format: Pictures and sound of a container that states where every packet stands in time, whatever it carries.
//! Supported: Opening a long file from its beginning, and showing any time of it before the index of the rest is there.
//! Not supported: Containers whose clock is only known from the packets before.
//! Role: This file owns the index in use, the part read around a time, and how a picture of that part is found again.
//
#global internal

using Core, Core.Errors, Audio

// Where a picture lies in the file, and when it is shown.
struct PicturePlace
{
    offset: u64
    time:   s64     // In ticks of its track, or `NoDisplaySampleTime`.
}

// What an index holds whatever its container.
#[Swag.NoCopy]
struct TimedStream
{
    pictures:  TimedPictures
    places:    Array!{PicturePlace}     // In the order of the file.
    sounds:    Array!{SoundFile}
    container: ContainerInfo
    info:      StreamInfo
}

impl TimedStream
{
    mtd const syncRankAt(rank: u64)->u64     => .info.frameCount ? .pictures.video.syncRankAt(rank) : 0
    mtd const frameTimestamp(rank: u64)->f64 => .pictures.timeOf(rank)
    mtd const frameAtTime(seconds: f64)->u64 => .info.frameCount ? .pictures.rankAt(seconds) : 0

    // Returns when the pictures end, or the sound of a stream without any.
    mtd const endInSeconds()->f64
    {
        if .info.frameCount
        {
            return .pictures.timeOf(.info.frameCount)
        }

        var end = 0.0_f64
        for ref sound in .sounds
        {
            end = Math.max(end, sound.timelineStartSeconds() + cast(f64, sound.durationInSeconds()))
        }

        return end
    }

    // Returns the place of the picture of rank `rank`.
    mtd const placeOf(rank: u64)->PicturePlace
    {
        let time = .pictures.video.presentationTimeAtRank(rank)
        for place in .places where place.time == time
        {
            return place
        }

        return .places[0]
    }

    // Finds the picture stored at `offset`, and reports whether this index has it.
    mtd const findPicture(offset: u64)->struct { rank: u64, isFound: bool }
    {
        var low  = 0_u64
        var high = .places.count
        while low < high
        {
            let middle = low + (high - low) / 2
            if .places[middle].offset < offset
            {
                low = middle + 1
            }
            else
            {
                high = middle
            }
        }

        if low == .places.count or
           .places[low].offset != offset or
           .places[low].time == NoDisplaySampleTime
        {
            return {0, false}
        }

        // Ranks follow the times.
        let time  = .places[low].time
        var first = 0_u64
        var last  = .info.frameCount
        while first < last
        {
            let middle = first + (last - first) / 2
            if .pictures.video.presentationTimeAtRank(middle) < time
            {
                first = middle + 1
            }
            else
            {
                last = middle
            }
        }

        return {first, first < .info.frameCount}
    }
}

// Removes the last group of pictures of a stream that goes on, whose pictures are not all there.
//
// What is stored before a sync picture is shown before what is stored after it, so the others keep their
// rank. Fails when nothing is left.
func keepWholeGroups(frames: *Array!{SampleEntry}) fail
    where ends frames
{
    var count = frames.count
    while count
    {
        count -= 1
        if frames[count].startsDecodableGroup()
        {
            break
        }
    }

    if not count
    {
        fail InvalidFormatError{"video stream prefix holds no whole group of pictures"}
    }

    frames.resize(count)
}

// The index of a stream, and the part of it around the last time asked for that the index does not cover.
//
// `T` provides what [[ProgressiveIndex]] needs, a `TimedStream` named `stream`, and
// `readPart(source, window, first, last, cancel)`: it takes the pictures shown from `first` to `last`, in
// seconds, and more when needed to decode them. It keeps the timeline of `window`, an index of the
// beginning of the file, and returns false when nothing tells where these pictures are. `reachesEnd`
// then says that the part goes up to the end of the file.
#[Swag.NoCopy]
struct TimedIndex!{T}
{
    options: IndexOptions
    whole:   ProgressiveIndex!{T}
    #[Swag.Owns]
    part:   maybe *T
    inPart: bool     // The next picture comes from `part`, not from the index.
}

impl TimedIndex
{
    mtd opDrop() { .releasePart() }

    private mtd releasePart()
    {
        if .part
        {
            Memory.delete(.part)
            .part = null
        }

        .inPart = false
    }

    mtd open(source: *ByteSource)->StreamInfo fail
    {
        try .whole.open(source, .options)
        return .whole.streamInfo()
    }

    mtd const latest()->*const TimedStream => ref .whole.latest().stream

    // Returns the index that decodes the next picture.
    mtd decoding()->*T => .inPart ? unwrap .part : .whole.decoding()

    // Positions the decoder on the picture of rank `rank`.
    mtd seekFrame(rank: u64) fail
    {
        .inPart = false
        let window = try .whole.select(rank)
        window.stream.pictures.video.seekTo(rank)
    }

    // Whether the part has the pictures around `seconds`, with those shown after it that are needed to
    // know which one is on screen.
    private mtd const covers(seconds: f64)->bool
    {
        const Margin = 1.0_f64
        let part = .part
        return part != null and
               part.stream.info.frameCount and
               seconds >= part.stream.frameTimestamp(0) and
               (part.reachesEnd or seconds + Margin < part.stream.endInSeconds())
    }

    // Reads the part around `seconds`, which the index does not cover. Returns false when nothing tells
    // where it is.
    private mtd readAround(source: *ByteSource, seconds: f64)->bool fail
    {
        // Pictures that a time needs can be stored long before it. Each part goes back farther.
        const Ahead       = 2.0_f64
        const FirstBefore = 2.0_f64
        const Growth      = 4.0_f64
        const MaxAround   = 600.0_f64
        if .covers(seconds)
        {
            return true
        }

        var before = 0.0_f64
        var after  = Ahead
        while Math.max(before, after) <= MaxAround
        {
            try checkCancelled(ref .whole.cancel)
            .releasePart()
            let part     = Memory.new!{T}()
            var problem: Swag.Error
            let isPlaced = catch part.readPart(source, .whole.latest(), seconds - before, seconds + after, ref .whole.cancel) into problem orelse true
            if not isPlaced
            {
                Memory.delete(part)
                return false
            }

            .part = part
            if problem.isEmpty() and .covers(seconds)
            {
                return true
            }

            if problem.isEmpty() and
               part.stream.info.frameCount and
               seconds >= part.stream.frameTimestamp(0)
            {
                after *= Growth
            }
            else
            {
                before = Math.max(before * Growth, FirstBefore)
            }
        }

        .releasePart()
        return false
    }

    // Finds the rank in the part of the picture shown at `seconds`. Returns false when the index has it or
    // has to be waited for.
    private mtd findInPart(source: *ByteSource, seconds: f64, rank: *u64)->bool fail
    {
        let window = .latest()
        if .whole.frameCount() or not window.info.frameCount or seconds < window.endInSeconds()
        {
            return false
        }

        let duration = .whole.durationInSeconds()
        let wanted   = Math.min(seconds, duration)
        if not try .readAround(source, wanted)
        {
            return false
        }

        let part = ref .part!.stream
        deref rank = Math.min(part.frameAtTime(wanted), part.info.frameCount - 1)
        return true
    }

    // Does what [[ITimeSeekDecoder.seekTime]] states.
    mtd seekTime(source: *ByteSource, seconds: f64, position: *FramePosition)->bool fail
    {
        var rank: u64
        if not try .findInPart(source, seconds, ref rank)
        {
            return false
        }

        let part = ref .part!.stream
        let time = part.frameTimestamp(rank)
        part.pictures.video.seekTo(rank)
        .inPart        = true
        deref position = {.whole.frameAtTime(time), time, true, part.placeOf(rank).offset, 0}
        return true
    }

    // Does what [[ITimeSeekDecoder.resolvePosition]] states.
    mtd const resolvePosition(position: FramePosition)->FramePosition fail
    {
        var window = .latest()
        var found  = window.findPicture(position.storedAt)
        if not found.isFound
        {
            if not try .whole.checkComplete()
            {
                return position
            }

            // The last index can have come since.
            window = .latest()
            found  = window.findPicture(position.storedAt)
        }

        // The picture can be missing from the index of the whole file. The one at its time stands for it.
        let rank = found.isFound ? found.rank : Math.min(window.frameAtTime(position.seconds), window.info.frameCount - 1)
        return {rank, window.frameTimestamp(rank), false}
    }

    // Does what [[IKeyPictureDecoder.seekKeyPicture]] states.
    mtd seekKeyPicture(source: *ByteSource, seconds: f64)->bool fail
    {
        var wanted: u64
        if not try .findInPart(source, seconds, ref wanted)
        {
            return false
        }

        let part = ref .part!.stream
        var rank = wanted
        while rank and part.syncRankAt(rank) != rank
        {
            rank -= 1
        }

        part.pictures.video.seekTo(part.syncRankAt(rank) == rank ? rank : wanted)
        .inPart = true
        return true
    }
}
