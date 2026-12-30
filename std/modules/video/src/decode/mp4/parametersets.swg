#global #[Swag.StrictSafety]
//! Format: ISO Base Media File Format (MP4) parameter sets of H.264 and H.265 tracks.
//! Supported: Configuration records without sets, whose stream repeats them, and tracks whose samples change between sample entries.
//! Not supported: Sample entries of one track that name different codecs or lengths of the unit size.
//! Role: This file gives the decoder every parameter set that a sample needs and does not hold.
//
#global namespace Mp4
#global internal

using Core, Core.Errors, Audio, Audio.Mp4

private const AvcRecordHeaderSize  = 6_u64
private const HevcRecordHeaderSize = 23_u64
private const HevcSequenceType     = 33_u8

// The decoder configuration that one sample entry of a picture track states.
struct SampleDescription
{
    kind:   PictureKind
    config: Array!{u8}
    isJpeg: bool     // The samples are still images, and `kind` says nothing.
    isRead: bool     // The entry names a codec this module decodes.
}

// Lists the parameter sets of an `avcC` or `hvcC` record in the order they are stored.
private func listParameterSets(kind: PictureKind, config: [..] const u8)->Array!{#type [..] const u8} fail
{
    var result: #returntype
    let isAvc  = kind == .Avc
    let header = isAvc ? AvcRecordHeaderSize : HevcRecordHeaderSize
    if config.count < header
    {
        fail InvalidFormatError{"MP4 decoder configuration is truncated"}
    }

    // H.264 has one list of sequence sets, then one of picture sets. H.265 states a type for each.
    var offset = header
    let lists  = isAvc ? 2_u32 : cast(u32, config[22])
    for list in lists
    {
        var count = isAvc ? cast(u32, config[5] & 0x1F) : 0_u32
        if not isAvc or list
        {
            let size = isAvc ? 1_u64 : 3_u64
            if size > config.count - offset
            {
                fail InvalidFormatError{"MP4 decoder configuration is truncated"}
            }

            count  = isAvc ? cast(u32, config[offset]) : Math.make16(config[offset + 1], config[offset + 2])
            offset += size
        }

        for _ in count
        {
            if 2 > config.count - offset
            {
                fail InvalidFormatError{"MP4 decoder configuration is truncated"}
            }

            let size = cast(u64, Math.make16(config[offset], config[offset + 1]))
            offset += 2
            if size > config.count - offset
            {
                fail InvalidFormatError{"MP4 decoder configuration is truncated"}
            }

            result.add(config[offset until offset + size])
            offset += size
        }
    }

    return result
}

private func setType(kind: PictureKind, header: u8)->u8 => kind == .Avc ? header & 0x1F : (header >> 1) & 0x3F

private func holdsSequence(kind: PictureKind, config: [..] const u8)->bool fail
{
    for set in try listParameterSets(kind, config) where set.count
    {
        if setType(kind, set[0]) == (kind == .Avc ? 7_u8 : HevcSequenceType)
        {
            return true
        }
    }

    return false
}

// Returns the size of the length that precedes each unit of a sample.
private func unitLengthSize(kind: PictureKind, config: [..] const u8)->u64
{
    let at = kind == .Avc ? 4_u64 : 21_u64
    return at < config.count ? cast(u64, config[at] & 3) + 1 : 0
}

// Adds the parameter sets of `sample` to a configuration record that names no sequence.
//
// The `avc3` and `hev1` sample entries allow a stream to hold its sets in the samples alone.
func completeConfiguration(source: *ByteSource, sample: SampleEntry, kind: PictureKind, config: *Array!{u8}) fail
    where ends config.buffer
    where ends source.window
{
    const MaxSetupSize = 64 * 1024_u64
    if try holdsSequence(kind, config.toSlice())
    {
        return
    }

    // The sets come before the picture, so the start of the sample holds them.
    var bytes: Array!{u8}
    bytes.resize(Math.min(sample.size, MaxSetupSize))
    try source.seek(sample.offset)
    try source.readExact(bytes.toSlice())

    let isAvc      = kind == .Avc
    let lengthSize = unitLengthSize(kind, config.toSlice())
    let types      = isAvc ? [7_u8, 8, 8] : [32_u8, 33, 34]
    var lists:  [3] Array!{u8}
    var counts: [3] u16
    var offset     = 0_u64
    while offset + lengthSize < bytes.count
    {
        var size = 0_u64
        for _ in lengthSize
        {
            size   = (size << 8) | bytes[offset]
            offset += 1
        }

        if not size or size > bytes.count - offset
        {
            break
        }

        let unit = bytes.toSlice()[offset until offset + size]
        for type, index in types where size <= Swag.U16.Max and setType(kind, unit[0]) == type
        {
            lists[index].addBigEndian(cast(u16, size))
            lists[index].add(unit)
            counts[index] += 1
            break
        }

        offset += size
    }

    if isAvc
    {
        // The record counts its sequence sets in five bits and its picture sets in eight.
        if counts[0] > 31 or counts[1] > 255
        {
            return
        }

        config.resize(AvcRecordHeaderSize)
        config[5] = 0xE0 | cast(u8, counts[0])
        config.add(lists[0].toSlice())
        config.add(cast(u8, counts[1]))
        config.add(lists[1].toSlice())
        return
    }

    config.resize(HevcRecordHeaderSize)
    config[22] = 3
    for type, index in types
    {
        config.add(type)
        config.addBigEndian(counts[index])
        config.add(lists[index].toSlice())
    }
}

// Returns the sets of a configuration record as units of a sample.
func framedParameterSets(kind: PictureKind, config: [..] const u8)->Array!{u8} fail
{
    var result: #returntype
    let lengthSize = unitLengthSize(kind, config)
    for set in try listParameterSets(kind, config)
    {
        if lengthSize == 1 and set.count > Swag.U8.Max
        {
            fail UnsupportedFormatError{"MP4 parameter set is longer than the unit size of its track can state"}
        }

        for index in lengthSize
        {
            let shift = (lengthSize - 1 - index) * 8
            result.add(shift < 64 ? cast(u8, (set.count >> shift) & 0xFF) : 0_u8)
        }

        result.add(set)
    }

    return result
}

impl SampleDescription
{
    // Tells whether one decoder can go from the pictures of this entry to those of `other`.
    mtd const continues(other: *const SampleDescription)->bool
    {
        if not .isRead or not other.isRead or .isJpeg != other.isJpeg or .kind != other.kind
        {
            return false
        }

        if .kind == .Avc or .kind == .Hevc
        {
            let size = unitLengthSize(.kind, .config.toSlice())
            return size and size == unitLengthSize(other.kind, other.config.toSlice())
        }

        return Slice.equals(.config.toSlice(), other.config.toSlice())
    }
}

impl Track
{
    // Reads the sample entries that follow the first one of a picture track.
    //
    // An entry that cannot be read only matters when a sample uses it.
    mtd parseLaterDescriptions(source: *ByteSource, count: u32, end: u64) fail
        where ends .laterDescriptions
        where ends source.window
    {
        for _ in count
        {
            var description: SampleDescription
            if source.position() + BoxHeaderSize <= end
            {
                let entry = try readBox(source, end)
                var other: Track
                other.handler      = .handler
                description.isRead = catch other.readsPictureEntry(source, entry) orelse false
                description.isJpeg = other.isJpeg
                description.kind   = other.pictureKind()
                description.config = #move other.videoConfig
                try source.seek(entry.end)
            }

            .laterDescriptions.add(#move description)
        }
    }

    // Selects the configuration of the first sample, and checks that the others can follow it.
    mtd selectDescriptions(frames: [..] const FrameEntry) fail
        where ends .laterDescriptions
        where ends .sampleSets
        where ends .videoConfig
    {
        if .laterDescriptions.isEmpty()
        {
            return
        }

        var descriptions: Array!{SampleDescription}
        descriptions.add(SampleDescription{kind: .pictureKind(), config: #move .videoConfig, isJpeg: .isJpeg, isRead: true})
        for ref later in .laterDescriptions
        {
            descriptions.add(#move deref later)
        }

        .laterDescriptions.clear()

        let selected = frames[0].description
        var changes  = false
        for frame in frames where frame.description != selected
        {
            changes = true
            if not descriptions[selected].continues(ref descriptions[frame.description])
            {
                fail UnsupportedFormatError{"MP4 video track changes its codec between samples"}
            }
        }

        let isCodedUnits = .isAvc or .isHevc
        for ref description in descriptions where changes and isCodedUnits
        {
            let isUsable = description.isRead and description.kind == .pictureKind() and not description.isJpeg
            .sampleSets.add(isUsable ? try framedParameterSets(description.kind, description.config.toSlice()) : {})
        }

        .videoConfig = #move descriptions[selected].config
    }

    private mtd readsPictureEntry(source: *ByteSource, entry: Box)->bool fail
    {
        try .parsePictureEntry(source, entry)
        return .isJpeg or .isCodedVideo()
    }
}
