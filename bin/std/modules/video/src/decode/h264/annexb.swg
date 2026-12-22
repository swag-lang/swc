//! Format: H.264/AVC Annex B elementary byte stream.
//! Supported: Frames, field pairs and lone fields, multiple slices, picture reordering, and IDR seeks.
//! Supported: Several parameter sets and their redefinition, new picture dimensions included, and MMCO 5 picture order resets.
//! Not supported: Container timestamps.
//! Role: This file indexes byte ranges and feeds the decoded-picture stream.
//
#global namespace H264
#global internal

using Core, Core.Errors, Pixel

// The decoder caps every slice-header reference list and marking-operation list.
private const MaxAnnexSliceHeader = 16 * 1024_u64

// Compares the elements that identify the primary coded picture, section 7.4.1.2.4.
// Separate colour-plane slices of the picture share this identity.
func samePicture(a, b: SliceHeader, aIsReference, bIsReference: bool)->bool
{
    return a.frameNum == b.frameNum and
           a.structure == b.structure and
           a.ppsId == b.ppsId and
           aIsReference == bIsReference and
           a.pocLsb == b.pocLsb and
           a.deltaPocBottom == b.deltaPocBottom and
           a.deltaPoc0 == b.deltaPoc0 and
           a.deltaPoc1 == b.deltaPoc1 and
           a.isIdr == b.isIdr and
           a.idrPicId == b.idrPicId
}

// Tells whether `second` is the other field of the frame that `first` starts.
//
// It has the other parity and the same frame number, which counts from zero again after a first
// field that resets the order.
func completesFrame(first, second: SliceHeader, firstResets: bool)->bool
{
    return second.structure == StructureFrame - first.structure and second.frameNum == (firstResets ? 0 : first.frameNum)
}

// One byte offset per frame, whose two fields are access units of their own, and just enough codec state to compute display order.
#[Swag.NoCopy]
private struct AnnexIndex
{
    frames:      Array!{SampleEntry}
    probe:       Decoder
    sets:        Array!{AvcAnnexPictureSet}     // Every definition of a parameter set, in stream order.
    sequence:    AvcAnnexPictureSet             // The sets the first picture uses.
    pictureSet:  AvcAnnexPictureSet
    frameRate:   FrameRate
    firstHeader: SliceHeader
    start:       u64
    group:       s64
    order:       s64
    hasPicture:  bool
    isReference: bool
    startsIdr:   bool
    awaitsField: bool     // The current frame has only one field so far.
    fieldResets: bool     // That field restarts the picture order and the frame numbers.
    leadStart:   u64      // Where the units found after that field begin, or zero.
}

// What `AnnexPictureSet.key` holds for the sequence and picture sets of each identifier.
private const SequenceSetKey = 1_u32
private const PictureSetKey  = 33_u32

impl AnnexIndex
{
    mtd read(source: *ByteSource) fail
    {
        var scanner: AnnexBScanner
        try scanner.open(source)

        var unit: AnnexBNal
        while try scanner.next(source, ref unit)
        {
            if unit.payload - .start > MaxAnnexAccessUnit or unit.size > MaxAnnexAccessUnit
            {
                fail UnsupportedFormatError{"H.264 Annex B access unit exceeds the size limit"}
            }

            try source.seek(unit.payload)
            let nal  = try source.readByte()
            let kind = nal & 31
            if nal & 0x80
            {
                fail InvalidFormatError{"H.264 NAL unit has a set forbidden bit"}
            }

            // These units lead the next picture even if it carries no access unit delimiter.
            if .hasPicture and (kind == 6 or kind == 7 or kind == 8 or kind == 9)
            {
                if not .awaitsField
                {
                    try .finishPicture(unit.start)
                }
                else if not .leadStart
                {
                    .leadStart = unit.start
                }
            }

            switch kind
            {
            case 1, 2, 5: try .readSlice(source, unit, nal)
            case 7, 8:    try .readParameterSet(source, unit)

            // Residual partitions follow their slice, and extensions their base picture.
            case 3, 4, 6, 9, 10, 11, 12, 13, 14, 15, 19, 20, 21: break
            case 0:  fail InvalidFormatError{"H.264 Annex B stream carries a reserved NAL header"}
            default: fail UnsupportedFormatError{"H.264 Annex B stream carries an unsupported NAL type"}
            }
        }

        if .hasPicture
        {
            try .finishPicture(source.size())
        }

        if not .frames.count
        {
            fail InvalidFormatError{"H.264 Annex B stream has no coded picture"}
        }
    }

    // Records a definition with the first picture that decodes after it.
    private mtd readParameterSet(source: *ByteSource, unit: AnnexBNal) fail
    {
        if unit.size > Swag.U16.Max
        {
            fail UnsupportedFormatError{"H.264 Annex B parameter set exceeds the configuration size limit"}
        }

        try source.seek(unit.payload)
        let nal    = (try source.peek(unit.size))[until unit.size]
        let stored = try .probe.readParameterSet(nal, readVuiTiming: true)
        if not stored.isNew
        {
            return
        }

        // A set between the two fields of a frame lies inside the sample of that frame, and is
        // only missing from what a decoder reads when it starts after it.
        let isSequence = (nal[0] & 31) == 7
        let sample     = .frames.count + (.hasPicture ? 1 : 0)
        .sets.add({
            offset: unit.payload,
            sample: cast(u32, sample),
            size: cast(u16, unit.size),
            key: cast(u16, (isSequence ? SequenceSetKey : PictureSetKey) + stored.id)})
    }

    private mtd readSlice(source: *ByteSource, unit: AnnexBNal, nal: u8) fail
    {
        let refIdc      = cast(u32, nal) >> 5
        let isIdr       = (nal & 31) == 5
        let isReference = refIdc != 0
        if isIdr and not isReference
        {
            fail InvalidFormatError{"H.264 IDR picture has a non-reference NAL header"}
        }

        let size  = Math.min(unit.size - 1, MaxAnnexSliceHeader)
        let bytes = try source.peek(size)
        unescapeRbsp(ref .probe.rbsp, bytes[until size])

        .probe.markingParsed = false
        .probe.mmcoOps.clear()
        var slice: Slice
        if not (try slice.parseHeader(ref .probe, refIdc, isIdr))
        {
            return
        }

        if .hasPicture and samePicture(.firstHeader, slice.header, .isReference, isReference)
        {
            return
        }

        let isSecondField = .hasPicture and .awaitsField and completesFrame(.firstHeader, slice.header, .fieldResets)
        if .hasPicture and not isSecondField
        {
            try .finishPicture(.leadStart ? .leadStart : unit.start)
        }

        if not .frames.count and not isSecondField and not isIdr
        {
            fail UnsupportedFormatError{"H.264 Annex B stream must start with an IDR picture"}
        }

        if .frames.count and slice.header.noPriorOutput
        {
            fail UnsupportedFormatError{"H.264 Annex B stream suppresses earlier pictures at an IDR"}
        }

        let resetsOrder = .probe.resetsOrder()

        if not .frames.count and not .hasPicture
        {
            .sequence   = .definition(SequenceSetKey + slice.pps!.spsId)
            .pictureSet = .definition(PictureSetKey + slice.header.ppsId)
            .frameRate  = .probe.sps!.frameRate
        }

        if (isSecondField ? resetsOrder : isIdr or resetsOrder) and .frames.count
        {
            .group += 1
        }

        .probe.isRefPicture = isReference
        var poc = 0_s32
        if resetsOrder
        {
            .probe.resetOrderAfterMarking(slice.header.deltaPocBottom)
        }
        else
        {
            poc = .probe.computePoc(ref slice.header)
        }

        // Each picture order group covers the complete signed POC range.
        let order = .group * (1_s64 << 32) + cast(s64, poc)
        if not isSecondField
        {
            .order     = order
            .startsIdr = isIdr
        }

        // A frame displays from the earlier of its two fields.
        .order       = Math.min(.order, order)
        .firstHeader = slice.header
        .isReference = isReference
        .hasPicture  = true
        .awaitsField = slice.header.structure != StructureFrame and not isSecondField
        .fieldResets = resetsOrder
        .leadStart   = 0
    }

    // Returns the latest definition of one set.
    private mtd const definition(key: u32)->AvcAnnexPictureSet
    {
        var index = .sets.count
        while index
        {
            index -= 1
            if .sets[index].key == key
            {
                break
            }
        }

        return .sets[index]
    }

    private mtd finishPicture(end: u64) fail
    {
        let size = end - .start
        if size > MaxAnnexAccessUnit
        {
            fail UnsupportedFormatError{"H.264 Annex B access unit exceeds the size limit"}
        }

        if .frames.count == MaxAnnexFrames
        {
            fail UnsupportedFormatError{"H.264 Annex B stream exceeds 1048576 pictures"}
        }

        .frames.add({.start, size, .order, .startsIdr})
        .start      = end
        .hasPicture = false
    }

    // Builds the configuration record of the first picture.
    mtd configuration(source: *ByteSource)->Array!{u8} fail
    {
        var bytes:     Array!{u8}
        let delimiter: [3] u8 = [0, 0, 1]
        for set in [.sequence, .pictureSet]
        {
            bytes.add(delimiter)
            try source.seek(set.offset)
            bytes.add((try source.peek(set.size))[until set.size])
        }

        var initial = try AnnexBAccessUnit.parse(bytes.toSlice())
        return #move initial.decoderConfig
    }
}

#[Swag.NoCopy, Swag.ReflectPublic]
struct AnnexBReader
{
    stream: AvcStream
}

impl IDecoder for AnnexBReader
{
    mtd impl format()->StreamFormat => {"H.264 Annex B elementary stream", ".h264;.264"}

    mtd impl open(source: *ByteSource)->StreamInfo fail
    {
        var index: AnnexIndex
        try index.read(source)
        let config = try index.configuration(source)
        let rate   = index.frameRate.isValid() ? index.frameRate : (try FrameRate.create(25, 1))

        // The configuration carries one set of each kind, which is all that most streams have.
        .stream.readsAnnexB = true
        if index.sets.count > 2
        {
            .stream.annexSets = #move index.sets
        }

        try .stream.open(config.toSlice(), #move index.frames)
        let display = pictureDisplaySize(.stream.width, .stream.height, .stream.sampleAspectWidth, .stream.sampleAspectHeight)
        return {
            width: .stream.width,
            height: .stream.height,
            displayWidth: display.width,
            displayHeight: display.height,
            codecName: "H.264 / AVC",
            frameRate: rate,
            frameCount: .stream.frames.count}
    }

    mtd impl seekFrame(_: *ByteSource, index: u64) fail
    {
        if index >= .stream.frames.count
        {
            fail BadParameterError{"H.264 Annex B frame index exceeds the frame count"}
        }

        .stream.seekTo(index)
    }

    mtd impl decodeFrame(source: *ByteSource, target: *Image) fail => try .stream.decodeNext(source, target)
    mtd impl syncFrameAt(index: u64)->u64 => .stream.syncRankAt(index)
}

impl IPlanarDecoder for AnnexBReader
{
    mtd impl hasPlanarFrames()->bool => true
    mtd impl decodeFramePlanes(source: *ByteSource, target: *PlanarFrame) fail => try .stream.decodeNextPlanes(source, target)
}
