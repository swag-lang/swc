//! Format: H.264/AVC Annex B elementary byte stream.
//! Supported: Frames and field pairs, stable SPS, PPS changes at IDR, multiple slices, picture reordering, and IDR seeks.
//! Supported: MMCO 5 picture order resets.
//! Not supported: SPS changes, frames with a single field, and container timestamps.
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

// One byte offset per frame, whose two fields are access units of their own, and just enough codec state to compute display order.
#[Swag.NoCopy]
private struct AnnexIndex
{
    frames:       Array!{SampleEntry}
    probe:        Decoder
    sequence:     Array!{u8}
    pictureSet:   Array!{u8}
    renewedPps:   Array!{u8}
    ppsChanges:   Array!{AvcAnnexPictureSet}
    ppsSources:   Array!{AvcAnnexPictureSet}     // Last observed definition of each PPS ID once definitions vary.
    firstPps:     AvcAnnexPictureSet
    pictureSetId: u32
    ppsPending:   bool
    firstHeader:  SliceHeader
    start:        u64
    group:        s64
    order:        s64
    hasPicture:   bool
    isReference:  bool
    startsIdr:    bool
    awaitsField:  bool     // The current frame has only one field so far.
    fieldResets:  bool     // That field restarts the picture order and the frame numbers.
    leadStart:    u64      // Where the units found after that field begin, or zero.
}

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
            case 1, 5: try .readSlice(source, unit, nal)
            case 7:    try .readParameterSet(source, unit, ref .sequence)
            case 8:    try .readParameterSet(source, unit, .ppsChanges.count ? ref .renewedPps : ref .pictureSet)
            case 6, 9, 10, 11, 12: break
            case 0:    fail InvalidFormatError{"H.264 Annex B stream carries a reserved NAL header"}
            default:   fail UnsupportedFormatError{"H.264 Annex B stream carries an unsupported NAL type"}
            }
        }

        if .hasPicture
        {
            try .finishPicture(source.size())
        }

        if .ppsPending
        {
            fail UnsupportedFormatError{"H.264 Annex B stream changes its parameter sets"}
        }

        if not .frames.count
        {
            fail InvalidFormatError{"H.264 Annex B stream has no coded picture"}
        }
    }

    private mtd readParameterSet(source: *ByteSource, unit: AnnexBNal, stored: *Array!{u8}) fail
    {
        if unit.size > Swag.U16.Max
        {
            fail UnsupportedFormatError{"H.264 Annex B parameter set exceeds the configuration size limit"}
        }

        try source.seek(unit.payload)
        let bytes    = try source.peek(unit.size)
        let nal      = bytes[until unit.size]
        let isPps    = (nal[0] & 31) == 8
        let replaces = stored.count != 0
        if replaces
        {
            if stored.count == nal.count and Memory.compare(stored.storage() + 1, nal.buffer + 1, nal.count - 1) == 0
            {
                return
            }

            if not isPps or not .frames.count or .ppsPending
            {
                fail UnsupportedFormatError{"H.264 Annex B stream changes its parameter sets"}
            }
        }

        try .probe.readParameterSet(nal, readVuiTiming: true)
        if isPps
        {
            var reader: BitReader
            reader.init(.probe.rbsp.toSlice())
            let id    = reader.ue()
            let entry = AvcAnnexPictureSet{unit.payload, cast(u32, .frames.count), cast(u16, unit.size)}
            if replaces
            {
                if not .ppsChanges.count
                {
                    .ppsChanges.add(.firstPps)
                    .ppsSources.resize(Math.max(id, .pictureSetId) + 1)
                    .ppsSources[.pictureSetId] = .firstPps
                }
                else if .ppsSources.count <= id
                {
                    .ppsSources.resize(id + 1)
                }

                .ppsSources[id] = entry
                .ppsChanges.add(entry)
                .renewedPps.clear()
                .renewedPps.add(nal)
                .pictureSetId = id
                .ppsPending   = true
                return
            }

            .pictureSetId = id
            .firstPps     = entry
        }

        stored.add(nal)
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

        if .ppsPending and not isIdr
        {
            fail UnsupportedFormatError{"H.264 Annex B stream changes its parameter sets"}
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

        // The second field of a frame has the other parity and the same frame number, which
        // counts from zero again after a first field that resets the order.
        let isSecondField = .hasPicture and
                            .awaitsField and
                            slice.header.structure == StructureFrame - .firstHeader.structure and
                            slice.header.frameNum == (.fieldResets ? 0 : .firstHeader.frameNum)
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

        var resetsOrder = false
        for operation in .probe.mmcoOps where operation.op == 5
        {
            resetsOrder = true
            break
        }

        if slice.header.ppsId != .pictureSetId
        {
            if not isIdr or .ppsPending
            {
                fail UnsupportedFormatError{"H.264 Annex B stream changes its parameter sets"}
            }

            try .selectEarlierPictureSet(source, slice.header.ppsId)
        }

        if (isSecondField ? resetsOrder : isIdr or resetsOrder) and .frames.count
        {
            .group += 1
        }

        .ppsPending         = false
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

    // A prior PPS can be used again without an in-band copy at this IDR. Record its
    // definition at the new sample so seeking installs it even on a fresh decode lane.
    private mtd selectEarlierPictureSet(source: *ByteSource, id: u32) fail
    {
        Swag.assert(id < .ppsSources.count and .ppsSources[id].size)
        var entry = .ppsSources[id]
        entry.sample = cast(u32, .frames.count)
        try source.seek(entry.offset)
        let bytes = try source.peek(entry.size)
        .renewedPps.clear()
        .renewedPps.add(bytes[until entry.size])
        .ppsChanges.add(entry)
        .pictureSetId = id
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

    mtd configuration()->Array!{u8} fail
    {
        var bytes:     Array!{u8}
        let delimiter: [3] u8 = [0, 0, 1]
        bytes.add(delimiter)
        bytes.add(.sequence.toSlice())
        bytes.add(delimiter)
        bytes.add(.pictureSet.toSlice())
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
        let config = try index.configuration()
        let sps    = unwrap index.probe.firstSps()
        let rate   = sps.frameRate.isValid() ? sps.frameRate : (try FrameRate.create(25, 1))

        .stream.readsAnnexB     = true
        .stream.annexPpsChanges = #move index.ppsChanges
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
