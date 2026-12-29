//! Format: Matroska ordered editions.
//! Supported: Chapters of the first level played as listed, whatever their place in the file, with the pictures, sound, subtitles and chapters of the file laid on that timeline.
//! Not supported: Chapters that play another file, which take no time here, and a chapter list stored behind the media without a mention.
//! Role: This file owns the timeline of an edition and joins the sound of its parts. The decoder reads the media in stored order and converts at its interfaces.
//
#global #[Swag.StrictSafety]
#global namespace Matroska
#global internal

using Core, Core.Errors, Audio

// Containers round the times of chapters and blocks apart, to the millisecond.
const PartTolerance = 0.001

// Longest timeline an edition is given, in durations of its file. A small file cannot ask for more.
private const MaxEditionRepeat = 8.0

// Most packets one joined sound track holds.
private const MaxJoinedPackets = 8 * 1024 * 1024_u64

// Sound decoded before a join so that a codec with a memory starts right. None of it is heard.
private const JoinPrerollSeconds = 0.2

// One run of the stored media, and where it plays. Times are in seconds from the first picture of the file.
struct EditionPart
{
    stored:      f64     // Inclusive start in the stored media.
    storedEnd:   f64     // Exclusive end there.
    start:       f64     // Start on the timeline of the edition.
    firstStored: u64     // Stored rank of its first picture.
    firstRank:   u64     // Rank of that picture in the edition.
}

impl EditionPart
{
    // The whole media, in stored order.
    func whole()->EditionPart => {storedEnd: Swag.F64.Inf}

    mtd const duration()->f64 => .storedEnd - .stored
    mtd const end()->f64      => .start + .duration()

    // Cuts a stored time range to this part, and moves it to the timeline. Returns false when nothing is left.
    mtd const place(start, end: *f64)->bool
    {
        if deref end <= .stored or deref start >= .storedEnd
        {
            return false
        }

        deref start = Math.max(deref start, .stored) - .stored + .start
        deref end   = Math.min(deref end, .storedEnd) - .stored + .start
        return true
    }
}

// The timeline of an ordered edition. Without a part, the file plays in stored order.
struct Edition
{
    parts:      Array!{EditionPart}     // In playback order.
    duration:   f64
    frameCount: u64
}

impl Edition
{
    // Builds the timeline of the default edition when it is ordered, and moves `chapters` to it.
    //
    // `mediaEnd` is where the stored media ends, or zero when the file does not say. A chapter that plays nothing,
    // since it is disabled or in another file, keeps its place in the order and lasts no time.
    func create(chapters: *Array!{ChapterInfo}, mediaEnd: f64)->Edition
        where ends chapters
    {
        var result: #returntype
        if chapters.isEmpty() or chapters[0].edition or not chapters[0].isOrdered
        {
            return result
        }

        let limit = mediaEnd > 0 ? mediaEnd : Swag.F64.Inf
        for ref chapter in chapters where chapter.edition == 0 and chapter.depth == 0 and chapter.isPlayed()
        {
            let end = Math.min(chapter.endSeconds, limit)
            if end <= chapter.startSeconds
            {
                continue
            }

            // Chapters that follow each other in the file too are one part.
            if not result.parts.isEmpty()
            {
                let last = ref result.parts[result.parts.count - 1]
                if Math.abs(last.storedEnd - chapter.startSeconds) <= PartTolerance and end > last.stored
                {
                    last.storedEnd = end
                    continue
                }
            }

            let start = result.parts.isEmpty() ? 0.0 : result.parts.back().end()
            result.parts.add({stored: chapter.startSeconds, storedEnd: end, start: start})
        }

        if result.parts.isEmpty()
        {
            return result
        }

        result.duration = result.parts.back().end()
        if mediaEnd > 0 and result.duration > mediaEnd * MaxEditionRepeat
        {
            return {}
        }

        result.placeChapters(chapters, limit)

        // An edition that plays the file from one end to the other changes nothing else.
        let only = result.parts[0]
        if result.parts.count == 1 and
           mediaEnd > 0 and
           only.stored <= PartTolerance and
           only.storedEnd >= mediaEnd - PartTolerance
        {
            return {}
        }

        return result
    }

    private mtd const placeChapters(chapters: *Array!{ChapterInfo}, limit: f64)
    {
        var position:    f64     // Where the next chapter of the first level plays.
        var storedStart: f64     // Stored start of the last one, and where it plays.
        var start, end:  f64
        var index:       u64
        while index < chapters.count
        {
            let chapter = ref chapters[index]
            if chapter.edition
            {
                // Another list keeps what this one plays.
                var from = chapter.startSeconds + PartTolerance
                let last = Math.max(chapter.endSeconds, from)
                var isPlayed: bool
                for ref part in .parts where from >= part.stored and from < part.storedEnd
                {
                    chapter.startSeconds = part.start + Math.max(from - PartTolerance - part.stored, 0)
                    chapter.endSeconds   = Math.max(part.start + Math.min(last, part.storedEnd) - part.stored, chapter.startSeconds)
                    isPlayed = true
                    break
                }

                if not isPlayed
                {
                    chapters.removeAtOrdered(index)
                    continue
                }
            }
            else if not chapter.depth
            {
                storedStart = chapter.startSeconds
                start       = position
                if chapter.isPlayed()
                {
                    position += Math.max(Math.min(chapter.endSeconds, limit) - chapter.startSeconds, 0)
                }

                end = position
                chapter.startSeconds = start
                chapter.endSeconds   = end
            }
            else
            {
                chapter.startSeconds = Math.clamp(chapter.startSeconds - storedStart + start, start, end)
                chapter.endSeconds   = Math.clamp(chapter.endSeconds - storedStart + start, chapter.startSeconds, end)
            }

            index += 1
        }
    }

    mtd const isEmpty()->bool => .parts.isEmpty()

    // Returns the last part that starts at `seconds` or before it.
    mtd const partAtTime(seconds: f64)->u64
    {
        var low  = 0_u64
        var high = .parts.count
        while low + 1 < high
        {
            let middle = (low + high) / 2
            if .parts[middle].start <= seconds
            {
                low = middle
            }
            else
            {
                high = middle
            }
        }

        return low
    }

    // Returns the part that shows picture `rank`. Parts too short for a picture show none.
    mtd const partAtRank(rank: u64)->u64
    {
        var low  = 0_u64
        var high = .parts.count
        while low + 1 < high
        {
            let middle = (low + high) / 2
            if .parts[middle].firstRank <= rank
            {
                low = middle
            }
            else
            {
                high = middle
            }
        }

        return low
    }

    // Returns the rank after the last picture of part `index`.
    mtd const endRank(index: u64)->u64 => index + 1 < .parts.count ? .parts[index + 1].firstRank : .frameCount

    // Returns the rank in the stored media of picture `rank`, which is less than `frameCount`.
    mtd const storedRank(rank: u64)->u64
    {
        let part = ref .parts[.partAtRank(rank)]
        return part.firstStored + (rank - part.firstRank)
    }
}

impl ChapterInfo
{
    // Whether an ordered edition plays media of this file for the chapter.
    mtd const isPlayed()->bool => .isEnabled and not .isElsewhere
}

// The packets of one stored sound track, as far as a layout has indexed them.
struct StoredSound
{
    #[Swag.View]
    track:     *const Audio.Matroska.Track
    starts:    Array!{u64}     // First sample frame of each packet, and the end of the last one.
    rate:      f64
    firstTime: f64     // Sample frame, or place for one, heard at the first picture.
}

impl StoredSound
{
    // `track` has at least one packet.
    func create(track: *const Audio.Matroska.Track, path: string, bytes: [..] const u8, origin: s64)->StoredSound fail
        where result from track
    {
        // The sound knows what the container leaves out at its start.
        let sound   = try track.openSound(path, bytes, origin)
        var result  = StoredSound{track: track, rate: Math.round(track.decodedSampleRate())}
        let scale   = cast(f64, sound.sampleRateHz()) / result.rate
        let trimmed = cast(f64, track.audioFrameCount) - Math.round(cast(f64, sound.sampleFrameCount()) / scale)
        result.firstTime = trimmed - sound.timelineStartSeconds() * result.rate
        result.starts.reserve(track.audioPackets.count + 1)
        var frames: u64
        for packet in track.audioPackets
        {
            result.starts.add(frames)
            frames += packet.sampleFrameCount
        }

        result.starts.add(frames)
        return result
    }

    mtd const inflatedSize(packet: u64)->u32 => .track.isZlib ? .track.inflatedSizes[packet] : 0

    // Returns the last packet that starts at `frame` or before it.
    private mtd const packetAt(frame: u64)->u64
    {
        var low  = 0_u64
        var high = .track.audioPackets.count
        while low + 1 < high
        {
            let middle = (low + high) / 2
            if .starts[middle] <= frame
            {
                low = middle
            }
            else
            {
                high = middle
            }
        }

        return low
    }
}

// The sound of the parts of an edition, one after the other, cut and filled to the sample.
struct JoinedSound
{
    packets:  Array!{SoundPacket}
    inflated: Array!{u32}     // Size of each packet once inflated, for a compressed track.
    first:    s64             // Place of the first sample frame on the timeline.
    frames:   u64
    hasStart: bool
}

impl JoinedSound
{
    private mtd addPacket(packet: SoundPacket, inflatedSize = 0_u32) fail
    {
        if .packets.count >= MaxJoinedPackets
        {
            fail UnsupportedFormatError{"Matroska ordered edition has too many sound packets"}
        }

        .packets.add(packet)
        .inflated.add(inflatedSize)
        .frames += packet.sampleFrameCount
    }

    private mtd addSilence(frames: u64) fail
    {
        const PacketFrames = 4096_u64

        // Silence at the start is only a later start, and a decoder needs a packet first.
        if .packets.isEmpty()
        {
            .first += cast(s64, frames)
            return
        }

        var left = frames
        while left
        {
            let count = Math.min(left, PacketFrames)
            try .addPacket({sampleFrameCount: cast(u32, count)})
            left -= count
        }
    }

    // Adds what `sound` plays during `part`. A place without sound is silent.
    mtd append(sound: *const StoredSound, part: EditionPart) fail
        where ends .inflated
        where ends .packets
        where .inflated apart from sound
        where .packets apart from sound
    {
        let begin = cast(s64, Math.round(part.start * sound.rate))
        var left  = cast(u64, Math.max(cast(s64, Math.round(part.end() * sound.rate)) - begin, 0))
        if not .hasStart
        {
            .first    = begin
            .hasStart = true
        }

        var at = cast(s64, Math.round(part.stored * sound.rate + sound.firstTime))
        if at < 0
        {
            let missing = Math.min(cast(u64, -at), left)
            try .addSilence(missing)
            left -= missing
            at   += cast(s64, missing)
        }

        let packets = sound.track.audioPackets.toSlice()
        if left and cast(u64, at) < sound.starts.back()
        {
            var index = sound.packetAt(cast(u64, at))
            var skip  = cast(u64, at) - sound.starts[index]

            // The packets before this one are decoded and not heard.
            var first = index
            while first and
                  packets[first - 1].byteSize and
                  cast(f64, sound.starts[index] - sound.starts[first]) < JoinPrerollSeconds * sound.rate
            {
                first -= 1
            }

            for place in first until index
            {
                let packet = packets[place]
                let whole  = cast(u64, packet.omittedBefore) + packet.sampleFrameCount + packet.omittedAfter
                try .addPacket({packet.sourceOffset, packet.byteSize, 0, cast(u32, whole), 0}, sound.inflatedSize(place))
            }

            while left and index < packets.count
            {
                var packet  = packets[index]
                let content = cast(u64, packet.sampleFrameCount) - skip
                let count   = Math.min(content, left)
                packet.sampleFrameCount = cast(u32, count)
                if packet.byteSize
                {
                    packet.omittedBefore += cast(u32, skip)
                    packet.omittedAfter  += cast(u32, content - count)
                }

                if packet.byteSize or count
                {
                    try .addPacket(packet, sound.inflatedSize(index))
                }

                left  -= count
                skip  = 0
                index += 1
            }
        }

        try .addSilence(left)
    }

    // Opens the joined sound. `track` states the codec, and its packets are replaced.
    mtd open(track: *Audio.Matroska.Track, path: string, bytes: [..] const u8)->SoundFile fail
        where track.audioPackets keeps me
        where track.inflatedSizes keeps me
        where ends .inflated
        where ends .packets
        where ends track.audioPackets
        where ends track.inflatedSizes
    {
        if track.isZlib
        {
            track.inflatedSizes = #move .inflated
        }

        track.audioPackets    = #move .packets
        track.audioFrameCount = .frames
        track.audioStart      = cast(s64, Math.round(cast(f64, .first) * 1_000_000_000.0 / Math.round(track.decodedSampleRate())))
        track.codecDelay      = 0
        return try track.openSound(path, bytes, 0)
    }
}
