#global #[Swag.StrictSafety]
//! Format: ISO Base Media File Format (MP4) field samples.
//! Supported: H.264 and H.265 tracks, classic or fragmented, that store each field of a frame as a sample of its own.
//! Not supported: Joining fields in a track whose samples all last the same and whose first 32 hold whole frames.
//! Role: This file turns the samples of such a track into one entry per displayed frame.
//
#global namespace Mp4
#global internal

using Core, Audio, Audio.Mp4

// How many samples tell whether a track whose samples all last the same stores fields apart.
private const ProbedSampleCount = 32_u64

// Whether one of the first samples holds a single field.
//
// Telling fields apart reads the start of every sample. A field lasts half as long as a frame, so
// when all samples last the same, the first ones speak for the others and the rest is not read.
private func startsWithFields(source: *ByteSource, frames: [..] const FrameEntry, pairing: *H264.FieldPairing)->bool
{
    for frame in frames[until Math.min(frames.count, ProbedSampleCount)]
    {
        if pairing.readSample(source, {offset: frame.offset, size: frame.size}) == .FirstField
        {
            return true
        }
    }

    return false
}

impl Track
{
    // Returns the `pic_struct` of every sample of an H.265 track whose pictures are fields, and nothing
    // for any other. Unlike those of H.264, the two fields of a frame can lie apart in decoding order.
    mtd readFieldStructures(source: *ByteSource, frames: [..] const FrameEntry)->Array!{u8} fail
        where waits
        where ends source.window
        where ends .videoConfig
    {
        var result: #returntype
        if frames.count == 0
        {
            return result
        }

        var reader: Hevc.FieldReader
        try completeConfiguration(source, {offset: frames[0].offset, size: frames[0].size}, .Hevc, ref .videoConfig)
        reader.configure(.videoConfig.toSlice(), [])
        if not reader.codesFields
        {
            return result
        }

        result.reserve(frames.count)
        for frame in frames
        {
            result.add(reader.readSample(source, {offset: frame.offset, size: frame.size}))
        }

        return result
    }

    // Joins the samples that hold the two fields of one frame, in every table of the track.
    //
    // `frames` and `times` describe the samples in decoding order. A frame keeps the time and the
    // sync mark of its first field, and lasts as long as both.
    mtd joinFields(source: *ByteSource, frames: *Array!{FrameEntry}, times: *Array!{s64}) fail
        where ends .sizes
        where ends .syncSamples
        where ends .times
        where ends frames
        where ends times
        where waits
    {
        var pairing: H264.FieldPairing
        try pairing.configure(.videoConfig.toSlice())
        if not pairing.codesFields()
        {
            return
        }

        if .hasConstantDuration() and not startsWithFields(source, frames.toSlice(), ref pairing)
        {
            return
        }

        pairing.restart()
        var count = 0_u64
        var isSync:    Array!{u8}
        var durations: Array!{u32}
        isSync.resize(frames.count)
        for sample in .syncSamples where sample < frames.count
        {
            isSync[sample] = 1
        }

        durations.reserve(frames.count)
        for entry in .times
        {
            for _ in Math.min(cast(u64, entry.sampleCount), frames.count - durations.count)
            {
                durations.add(entry.sampleDelta)
            }
        }

        if durations.count != frames.count
        {
            fail Errors.InvalidFormatError{"MP4 timing and sample-size tables describe different frame counts"}
        }

        let marksSync = .syncSamples.count != 0
        .syncSamples.clear()
        for index in frames.count
        {
            let frame = frames[index]
            if pairing.readSample(source, {offset: frame.offset, size: frame.size}) == .SecondField
            {
                let joined = ref frames[count - 1]
                joined.fieldOffset   = frame.offset
                joined.fieldSize     = frame.size
                durations[count - 1] = cast(u32, Math.min(cast(u64, durations[count - 1]) + durations[index], Swag.U32.Max))
                continue
            }

            frames[count]    = frame
            times[count]     = times[index]
            durations[count] = durations[index]
            if marksSync and isSync[index]
            {
                .syncSamples.add(cast(u32, count))
            }

            count += 1
        }

        // An empty table would mark every frame.
        if marksSync and .syncSamples.isEmpty()
        {
            .syncSamples.add(0)
        }

        frames.resize(count)
        times.resize(count)
        .sizes.resize(count)
        .times.clear()
        for index in count
        {
            .times.add({1, durations[index]})
        }
    }

    private mtd const hasConstantDuration()->bool
    {
        for entry in .times where entry.sampleDelta != .times[0].sampleDelta
        {
            return false
        }

        return true
    }
}
