//! Format: Tracks of ISO Base Media files, MP4 and QuickTime.
//! Supported: Media headers, classic sample tables, 32- and 64-bit chunk offsets, composition offsets, single edits, and samples that come from movie fragments.
//! Not supported: Tracks with more than 33,554,432 samples in classic tables, and encrypted samples.
//! Role: This file reads the boxes of any track, and places its samples. The video module extends the track with pictures and text, so the type is public and left out of the documentation.
//
#global #[Swag.StrictSafety]
#global namespace Mp4
#global public

using Core, Core.Errors

// The most samples that the classic tables of one track can have, which bounds the memory of its index. It is more
// than 200 hours of AAC.
#[Swag.NoDoc]
const MaxClassicSampleCount = 32 * 1_048_576_u32

// A table of samples that all have one size takes no room in the file. Up to this many, a file that was
// cut short can state more than it holds.
private const MaxUnprovenSampleCount = 1_048_576_u32

// Media time of a sample that only serves as a reference and is not shown.
#[Swag.NoDoc]
const NoDisplayTime = Swag.S64.Min

// One compressed frame in the media-data boxes.
#[Swag.NoDoc]
struct FrameEntry
{
    public
    {
        offset:      u64
        size:        u64
        fieldOffset: u64     // Where the second field lives when the track stores it as its own sample.
        fieldSize:   u64     // Its size in bytes, or zero.
        description: u32     // Sample entry of the track that describes the frame, from zero.
    }
}

// One run of samples sharing a duration.
#[Swag.NoDoc]
struct TimeEntry
{
    public
    {
        sampleCount: u32
        sampleDelta: u32
    }
}

// One change in the mapping from samples to chunks.
#[Swag.NoDoc]
struct ChunkEntry
{
    public
    {
        firstChunk:       u32
        samplesPerChunk:  u32
        descriptionIndex: u32
    }
}

// One run of samples sharing a composition-time offset.
#[Swag.NoDoc]
struct CtsEntry
{
    public
    {
        sampleCount: u32
        offset:      s64
    }
}

// Shortens a table of runs to its first `count` samples.
private func trimRuns!{T}(runs: *Array!{T}, count: u64)
{
    var left = count
    for index in runs.count
    {
        let samples = cast(u64, runs[index].sampleCount)
        if samples >= left
        {
            runs[index].sampleCount = cast(u32, left)
            runs.resize(left ? index + 1 : index)
            return
        }

        left -= samples
    }
}

// One track, as its boxes describe it.
#[Swag.NoDoc]
struct Track
{
    public
    {
        id:                 u32
        isEnabled:          bool     // The track belongs to the default presentation.
        handler:            u32
        timescale:          u32
        codec:              u32     // Four-character name of the first sample entry.
        descriptionCount:   u32 = 1
        hasDescription:     bool
        times:              Array!{TimeEntry}
        chunks:             Array!{ChunkEntry}
        sizes:              Array!{u32}
        fixedSize:          u32     // Bytes of every sample when the table states one size, until the samples are placed.
        fixedCount:         u32     // Number of those samples.
        offsets:            Array!{u64}
        syncSamples:        Array!{u32}                // Zero-based sync sample indices; empty means every sample.
        ctsEntries:         Array!{CtsEntry}           // Composition offset runs, empty for decode-order streams.
        fragments:          Array!{FragmentSample}     // Samples read from movie fragments, in decoding order.
        isCut:              bool                       // The source ends before the samples the chunk table describes.
        hasTooManySamples:  bool                       // The sample tables exceed the limit and were left out.
        hasSignedOffsets:   bool                       // Composition offsets are signed in every version of their table.
        hasSyncSampleTable: bool                       // Whether the classic sample table explicitly records sync samples.
        hasEmptySamples:    bool                       // Samples without bytes are valid, as in text.
        hasPictures:        bool                       // Fragments start with a key frame and do not overlap.
        hidesUntimed:       bool                       // The smallest composition offset marks a sample that is not shown.

        editList:      Box
        editMediaTime: s64
        editDuration:  u64
        hasSingleEdit: bool

        encoding:     SoundFileEncoding     // What the samples of a sound track hold, or `Unknown`.
        soundConfig:  Array!{u8}            // Configuration that the decoder of the sound needs.
        channelCount: u32
        packetBytes:  u32     // Bytes that decode together, for sound indexed by chunk, or zero for any other.
        packetFrames: u32     // Sample frames that they decode to.
        sampleRate:   u32
        sampleBits:   u32
        speakerMask:  u32            // Positions that the layout or the first packet states, or zero.
        channelOrder: Array!{u8}     // The stored channel for each one in WAVE order, or empty.
        isUnmapped:   bool           // The layout has no equivalent in WAVE.
        isHeAac:      bool           // AAC that rebuilds its upper bands.
        preSkip:      u32            // Frames that an Opus stream starts with and does not play.
    }
}

// Takes the boxes that describe a track. A reader keeps the ones it knows and hands the others to
// [[Audio.Mp4.Track.readBox]].
#[Swag.NoDoc]
interface ITrackReader
{
    // Reads `box`, a child of the track box or of the box named `parent` in it.
    mtd readChild(source: *ByteSource, parent: u32, box: Box) fail
        where ends me
        where ends source.window
}

// Hands every child of the box named `parent`, which ends at `end`, to `reader`.
#[Swag.NoDoc]
func readTrackBoxes(source: *ByteSource, parent: u32, end: u64, reader: ITrackReader) fail
    where ends reader
    where ends source.window
{
    while source.position() + BoxHeaderSize <= end
    {
        let box = try readBox(source, end)
        try reader.readChild(source, parent, box)
        try source.seek(box.end)
    }
}

#[Swag.NoDoc]
impl Track
{
    // Reads a box that every kind of track has, or that describes sound.
    //
    // Returns true for a container, whose children the caller gives to its reader with [[Audio.Mp4.readTrackBoxes]]. A container
    // counts only inside the parent that the format gives it.
    mtd readBox(source: *ByteSource, parent: u32, box: Box)->bool fail
        where ends me
        where ends source.window
    {
        switch parent
        {
        case TrackId:
            switch box.kind
            {
            case TrackHeaderId:         discard try .parseTrackId(source, box.end)
            case ParsedEditContainerId: try .parseEdits(source, box.end)
            case MediaId:               return true
            }

        case MediaId:
            switch box.kind
            {
            case MediaHeaderId: try .parseMediaHeader(source, box.end)
            case HandlerId:     try .parseHandler(source, box.end)
            case MediaInfoId:   return true
            }

        case MediaInfoId:
            return box.kind == SampleTableId

        case SampleTableId:
            switch box.kind
            {
            case SampleDescriptionId: try .parseSoundDescription(source, box.end)
            case TimeToSampleId:      try .parseTimeToSample(source, box.end)
            case SampleToChunkId:     try .parseSampleToChunk(source, box.end)
            case SampleSizeId:        try .parseSampleSizes(source, box.end)
            case ChunkOffsetId:       try .parseChunkOffsets(source, box.end, false)
            case ChunkOffset64Id:     try .parseChunkOffsets(source, box.end, true)
            case SyncSampleId:        try .parseSyncSamples(source, box.end)
            case CompositionId:       try .parseCompositionOffsets(source, box.end)
            }
        }

        return false
    }

    // Reads the identity of the track, and returns the version of the header that goes on after it.
    mtd parseTrackId(source: *ByteSource, end: u64)->u8 fail
        where ends source.window
    {
        const EnabledFlag = 1_u32
        if end - source.position() < 4
        {
            fail InvalidFormatError{"MP4 track header is truncated"}
        }

        let header  = try source.readBigEndian!{u32}()
        let version = cast(u8, header >> 24)
        if version > 1
        {
            fail UnsupportedFormatError{"MP4 track-header version is unsupported"}
        }

        let prefix = version == 1 ? 16_u64 : 8_u64
        if end - source.position() < prefix + 4
        {
            fail InvalidFormatError{"MP4 track header has no track identifier"}
        }

        try source.skip(prefix)
        .id        = try source.readBigEndian!{u32}()
        .isEnabled = (header & EnabledFlag) != 0
        return version
    }

    mtd parseEdits(source: *ByteSource, end: u64) fail
        where ends source.window
    {
        while source.position() + BoxHeaderSize <= end
        {
            let box = try readBox(source, end)
            if box.kind == ParsedEditListId
            {
                .editList = box
                if box.end - source.position() < 8
                {
                    fail InvalidFormatError{"MP4 edit list is truncated"}
                }

                let version = try readFullBox(source)
                let count   = try source.readBigEndian!{u32}()
                if version == 0 and count == 1 and box.end - source.position() >= 12
                {
                    let duration  = try source.readBigEndian!{u32}()
                    let mediaTime = cast #bit(s32, (try source.readBigEndian!{u32}()))
                    let rate      = try source.readBigEndian!{u32}()
                    if mediaTime >= 0 and rate == 0x0001_0000 and duration
                    {
                        .editDuration  = duration
                        .editMediaTime = mediaTime
                        .hasSingleEdit = true
                    }
                }
                else if version == 1 and count == 1 and box.end - source.position() >= 20
                {
                    let duration  = try source.readBigEndian!{u64}()
                    let mediaTime = try source.readBigEndian!{u64}()
                    let rate      = try source.readBigEndian!{u32}()
                    if mediaTime <= cast(u64, Swag.S64.Max) and rate == 0x0001_0000 and duration
                    {
                        .editDuration  = duration
                        .editMediaTime = cast(s64, mediaTime)
                        .hasSingleEdit = true
                    }
                }
            }

            try source.seek(box.end)
        }
    }

    mtd parseMediaHeader(source: *ByteSource, end: u64) fail
        where ends source.window
    {
        if FullBoxSize > end - source.position()
        {
            fail InvalidFormatError{"MP4 media header is truncated"}
        }

        let version = try readFullBox(source)
        switch version
        {
        case 0:
            if 16 > end - source.position()
            {
                fail InvalidFormatError{"MP4 media header is truncated"}
            }

            try source.skip(8)
            .timescale = try source.readBigEndian!{u32}()
            try source.skip(4)

        case 1:
            if 28 > end - source.position()
            {
                fail InvalidFormatError{"MP4 media header is truncated"}
            }

            try source.skip(16)
            .timescale = try source.readBigEndian!{u32}()
            try source.skip(8)

        default:
            fail UnsupportedFormatError{"MP4 media-header version is unsupported"}
        }

        if not .timescale
        {
            fail InvalidFormatError{"MP4 track has a zero timescale"}
        }
    }

    #[Swag.Propagate]
    mtd parseHandler(source: *ByteSource, end: u64) fail
        where ends source.window
    {
        if 12 > end - source.position()
        {
            fail InvalidFormatError{"MP4 handler box is truncated"}
        }

        discard readFullBox(source)
        source.skip(4)
        .handler = source.readBigEndian!{u32}()
    }

    // Reads the sync sample table, converting indices to zero-based sample numbers.
    mtd parseSyncSamples(source: *ByteSource, end: u64) fail
        where ends .syncSamples
        where ends source.window
    {
        if 8 > end - source.position()
        {
            fail InvalidFormatError{"MP4 sync-sample box is truncated"}
        }

        discard try readFullBox(source)
        let count = try source.readBigEndian!{u32}()
        if cast(u64, count) * 4 > end - source.position()
        {
            fail InvalidFormatError{"MP4 sync-sample table is truncated"}
        }

        .hasSyncSampleTable = true
        .syncSamples.reserve(count)
        var previous = 0_u32
        for _ in count
        {
            let number = try source.readBigEndian!{u32}()
            if number <= previous
            {
                fail InvalidFormatError{"MP4 sync-sample numbers are not strictly increasing"}
            }

            .syncSamples.add(number - 1)
            previous = number
        }
    }

    // Reads the offsets of an unsigned table as signed when they reach far past the whole track.
    //
    // Some writers store negative offsets in such a table. Taken as stated, one of them would move
    // its picture two billion ticks ahead.
    mtd foldNegativeOffsets()
    {
        const Limit = 0x8000_0000_s64
        var duration = 0_u64
        for entry in .times
        {
            duration += #wrap cast(u64, entry.sampleCount) * entry.sampleDelta
        }

        if duration >= Limit
        {
            return
        }

        for ref entry in .ctsEntries where entry.offset >= Limit
        {
            entry.offset -= 2 * Limit
        }
    }

    mtd parseCompositionOffsets(source: *ByteSource, end: u64) fail
        where ends .ctsEntries
        where ends source.window
    {
        if 8 > end - source.position()
        {
            fail InvalidFormatError{"MP4 composition-offset box is truncated"}
        }

        let version = try readFullBox(source)
        let count   = try source.readBigEndian!{u32}()
        if cast(u64, count) * 8 > end - source.position()
        {
            fail InvalidFormatError{"MP4 composition-offset table is truncated"}
        }

        if version > 1
        {
            fail UnsupportedFormatError{"MP4 composition-offset version is unsupported"}
        }

        .ctsEntries.reserve(count)
        for _ in count
        {
            let sampleCount = try source.readBigEndian!{u32}()

            let rawOffset = try source.readBigEndian!{u32}()
            let offset    = version or .hasSignedOffsets ? cast(s64, cast #bit(s32, rawOffset)) : cast(s64, rawOffset)
            .ctsEntries.add({sampleCount, offset})
        }
    }

    mtd parseTimeToSample(source: *ByteSource, end: u64) fail
        where ends .times
        where ends source.window
    {
        if 8 > end - source.position()
        {
            fail InvalidFormatError{"MP4 time-to-sample box is truncated"}
        }

        discard try readFullBox(source)
        let count = try source.readBigEndian!{u32}()
        if cast(u64, count) * 8 > end - source.position()
        {
            fail InvalidFormatError{"MP4 time-to-sample table is truncated"}
        }

        .times.reserve(count)
        for _ in count
        {
            .times.add(TimeEntry{try source.readBigEndian!{u32}(), try source.readBigEndian!{u32}()})
        }
    }

    mtd parseSampleToChunk(source: *ByteSource, end: u64) fail
        where ends .chunks
        where ends source.window
    {
        if 8 > end - source.position()
        {
            fail InvalidFormatError{"MP4 sample-to-chunk box is truncated"}
        }

        discard try readFullBox(source)
        let count = try source.readBigEndian!{u32}()
        if cast(u64, count) * 12 > end - source.position()
        {
            fail InvalidFormatError{"MP4 sample-to-chunk table is truncated"}
        }

        .chunks.reserve(count)
        var previous = 0_u32
        for _ in count
        {
            let entry = ChunkEntry{try source.readBigEndian!{u32}(), try source.readBigEndian!{u32}(), try source.readBigEndian!{u32}()}
            if entry.firstChunk <= previous
            {
                fail InvalidFormatError{"MP4 sample-to-chunk entries are not in ascending chunk order"}
            }

            previous = entry.firstChunk
            .chunks.add(entry)
        }
    }

    // Reads the sizes. [[completeTables]] gives samples that all have one size theirs.
    #[Swag.Propagate]
    mtd parseSampleSizes(source: *ByteSource, end: u64) fail
        where ends .sizes
        where ends source.window
    {
        if 12 > end - source.position()
        {
            fail InvalidFormatError{"MP4 sample-size box is truncated"}
        }

        discard readFullBox(source)
        let fixedSize = source.readBigEndian!{u32}()
        let count     = source.readBigEndian!{u32}()

        if fixedSize
        {
            .fixedSize  = fixedSize
            .fixedCount = count
            return
        }

        if cast(u64, count) * 4 > end - source.position()
        {
            fail InvalidFormatError{"MP4 sample-size table is truncated"}
        }

        if count > MaxClassicSampleCount
        {
            .hasTooManySamples = true
            return
        }

        .sizes.resize(count)
        for ref size in .sizes
        {
            deref size = source.readBigEndian!{u32}()
        }
    }

    // Finishes the tables once every box of the track is read.
    //
    // A sound track with too many samples is marked and stays empty, since that only matters when it is played.
    mtd completeTables(sourceSize: u64) fail
        where ends me
    {
        .foldNegativeOffsets()
        if .fixedCount
        {
            try .expandFixedSizes(sourceSize)
        }

        if .hasTooManySamples and .handler != AudioHandlerId
        {
            fail UnsupportedFormatError{"MP4 sample count exceeds the supported range"}
        }
    }

    // Gives samples that all have one size theirs, or cuts them in pieces of chunks when they are indexed that way.
    private mtd expandFixedSizes(sourceSize: u64) fail
    {
        let count = .fixedCount
        .fixedCount = 0
        if .packetBytes
        {
            try .cutChunks(count, sourceSize)
            return
        }

        if count > MaxClassicSampleCount or
           (count > MaxUnprovenSampleCount and count > sourceSize / .fixedSize)
        {
            .hasTooManySamples = true
            return
        }

        .sizes.reserve(count)
        for _ in count
        {
            .sizes.add(.fixedSize)
        }
    }

    mtd parseChunkOffsets(source: *ByteSource, end: u64, wide: bool) fail
        where ends .offsets
        where ends source.window
    {
        if 8 > end - source.position()
        {
            fail InvalidFormatError{"MP4 chunk-offset box is truncated"}
        }

        discard try readFullBox(source)
        let count     = try source.readBigEndian!{u32}()
        let entrySize = wide ? 8_u64 : 4_u64
        if cast(u64, count) * entrySize > end - source.position()
        {
            fail InvalidFormatError{"MP4 chunk-offset table is truncated"}
        }

        .offsets.reserve(count)
        for _ in count
        {
            .offsets.add(wide ? try source.readBigEndian!{u64}() : cast(u64, (try source.readBigEndian!{u32}())))
        }
    }

    // Adds one sample of a movie fragment, in decoding order, to the tables of the track.
    mtd addFragmentSample(sample: FragmentSample) fail
        where ends .fragments
        where ends .sizes
        where ends .syncSamples
        where ends .times
    {
        if .fragments.count >= Swag.U32.Max
        {
            fail UnsupportedFormatError{"MP4 fragments describe too many samples"}
        }

        // The time to the next sample replaces the stated duration, which leaves gaps out.
        if .fragments.count
        {
            let delta = sample.decodeTime - .fragments.back().decodeTime
            if delta > Swag.U32.Max
            {
                fail UnsupportedFormatError{"MP4 fragment decode-time gap exceeds 32 bits"}
            }

            .times[.times.count - 1].sampleDelta = cast(u32, delta)
        }

        if sample.isKeyFrame
        {
            .syncSamples.add(cast(u32, .fragments.count))
        }

        .times.add({1, sample.duration})
        .sizes.add(sample.size)
        .fragments.add(sample)
    }

    // Removes the fragment samples decoded at or after `decodeTime`, unless all of them are.
    mtd dropFragmentSamplesFrom(decodeTime: u64)
        where ends me
    {
        if .fragments.isEmpty() or decodeTime <= .fragments[0].decodeTime
        {
            return
        }

        while .fragments.back().decodeTime >= decodeTime
        {
            .fragments.removeBack()
            .times.removeBack()
            .sizes.removeBack()
        }

        while .syncSamples.count and .syncSamples.back() >= .fragments.count
        {
            .syncSamples.removeBack()
        }
    }

    // Turns the classic sample tables of the track into the samples of a first fragment.
    mtd moveSamplesToFragments(source: *ByteSource) fail
        where ends me
    {
        if .sizes.isEmpty()
        {
            return
        }

        let frames    = try .buildFrames(source.size())
        let times     = try .sampleTimes()
        let durations = #move .times
        let sync      = #move .syncSamples
        .sizes.clear()
        .times.clear()
        .syncSamples.clear()

        var index      = 0_u64
        var decodeTime = 0_u64
        for run in durations
        {
            for _ in run.sampleCount
            {
                if index >= frames.count
                {
                    fail InvalidFormatError{"MP4 timing and sample-size tables describe different frame counts"}
                }

                let frame = frames[index]
                let isKey = not .hasSyncSampleTable or Slice.containsSorted(sync.toSlice(), cast(u32, index))
                try .addFragmentSample({frame.offset, cast(u32, frame.size), decodeTime, times[index], run.sampleDelta, isKey})
                decodeTime += run.sampleDelta
                index      += 1
            }
        }

        if index != frames.count
        {
            fail InvalidFormatError{"MP4 timing and sample-size tables describe different frame counts"}
        }
    }

    // Expands the composition offsets into the display time of every sample.
    mtd const sampleTimes()->Array!{s64} fail
    {
        var result: #returntype
        result.reserve(.sizes.count)
        if .fragments.count
        {
            for sample in .fragments
            {
                result.add(sample.presentationTime)
            }

            return result
        }

        // Decode times first.
        var time = 0_s64
        for entry in .times
        {
            for _ in entry.sampleCount
            {
                if result.count >= .sizes.count
                {
                    break
                }

                result.add(time)
                time += cast(s64, entry.sampleDelta)
            }
        }

        while result.count < .sizes.count
        {
            result.add(time)
            time += cast(s64, (.times.count ? .times.back().sampleDelta : 1))
        }

        var index = 0_u64
        for entry in .ctsEntries
        {
            if not entry.sampleCount or entry.sampleCount > result.count - index
            {
                fail InvalidFormatError{"MP4 composition-offset and sample-size tables describe different frame counts"}
            }

            // The minimum signed composition offset marks a non-display sample in an HEVC
            // image track. Keep that access unit in decode order as a reference.
            let hidden = .hidesUntimed and entry.offset == Swag.S32.Min
            for _ in entry.sampleCount
            {
                result[index] = hidden ? NoDisplayTime : result[index] + entry.offset
                index         += 1
            }
        }

        if index and index != result.count
        {
            fail InvalidFormatError{"MP4 composition-offset and sample-size tables describe different frame counts"}
        }

        return result
    }

    // Shortens the sample tables to what comes before the first sample `sourceSize` cuts.
    mtd trimToSource(sourceSize: u64) fail
        where ends me
    {
        var kept       = 0_u64
        var tableIndex = 0_u64
        var isPast     = false
        for start, chunkIndex in .offsets
        {
            while tableIndex + 1 < .chunks.count and cast(u64, .chunks[tableIndex + 1].firstChunk) <= chunkIndex + 1
            {
                tableIndex += 1
            }

            var offset = start
            let count  = tableIndex < .chunks.count ? cast(u64, .chunks[tableIndex].samplesPerChunk) : 0
            for _ in Math.min(count, .sizes.count - kept)
            {
                let size = cast(u64, .sizes[kept])
                if offset > sourceSize or size > sourceSize - offset
                {
                    isPast = true
                    break
                }

                offset += size
                kept   += 1
            }

            if isPast
            {
                break
            }
        }

        if not isPast
        {
            return
        }

        .isCut = true

        .sizes.resize(kept)
        while .syncSamples.count and .syncSamples.back() >= kept
        {
            .syncSamples.removeBack()
        }

        trimRuns(ref .times, kept)
        trimRuns(ref .ctsEntries, kept)
    }

    // Expands the chunk tables into one direct frame table.
    mtd buildFrames(sourceSize: u64)->Array!{FrameEntry} fail
    {
        if .fragments.count
        {
            var stored: #returntype
            stored.reserve(.fragments.count)
            for sample in .fragments
            {
                stored.add({sample.offset, sample.size})
            }

            return stored
        }

        if .sizes.isEmpty()
        {
            fail InvalidFormatError{"MP4 track has no samples"}
        }

        for sample in .syncSamples where cast(u64, sample) >= .sizes.count
        {
            fail InvalidFormatError{"MP4 sync-sample table references a sample outside the track"}
        }

        if .offsets.isEmpty()
        {
            fail InvalidFormatError{"MP4 track has no chunk offsets"}
        }

        if .chunks.isEmpty() or .chunks[0].firstChunk != 1
        {
            fail InvalidFormatError{"MP4 sample-to-chunk table does not start at the first chunk"}
        }

        var result: #returntype
        result.reserve(.sizes.count)
        var tableIndex  = 0_u64
        var sampleIndex = 0_u64
        for chunkIndex in .offsets.count
        {
            let chunkNumber = cast(u64, chunkIndex) + 1
            while tableIndex + 1 < .chunks.count and cast(u64, .chunks[tableIndex + 1].firstChunk) <= chunkNumber
            {
                tableIndex += 1
            }

            let mapping = .chunks[tableIndex]
            if not mapping.samplesPerChunk or
               not mapping.descriptionIndex or
               mapping.descriptionIndex > .descriptionCount
            {
                fail UnsupportedFormatError{"MP4 sample-to-chunk mapping is unsupported"}
            }

            var offset = .offsets[chunkIndex]
            for _ in mapping.samplesPerChunk
            {
                if sampleIndex >= .sizes.count
                {
                    if .isCut
                    {
                        return result
                    }

                    fail InvalidFormatError{"MP4 chunk table describes more samples than the sample-size table"}
                }

                let size = cast(u64, .sizes[sampleIndex])
                if not size and not .hasEmptySamples
                {
                    fail InvalidFormatError{"MP4 sample has no payload"}
                }

                if offset > sourceSize or size > sourceSize - offset
                {
                    fail InvalidFormatError{"MP4 sample runs past the end of the stream"}
                }

                result.add(FrameEntry{offset: offset, size: size, description: mapping.descriptionIndex - 1})
                offset      += size
                sampleIndex += 1
            }
        }

        if sampleIndex != .sizes.count
        {
            fail InvalidFormatError{"MP4 chunk table does not describe every sample"}
        }

        return result
    }
}
