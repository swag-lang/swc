//! Format: H.264/AVC fields stored as container samples of their own.
//! Supported: Length-prefixed samples that each hold a frame, a pair of fields, or one field, with parameter sets that change in band.
//! Not supported: The fields of an elementary byte stream, which its own index joins.
//! Role: This file tells a container index which two samples code one frame, and in what order samples are shown.
//
#global namespace H264
#global internal

using Core, Core.Errors

// The most a slice header can take, its list modifications and marking operations included.
private const MaxStoredSliceHeader = 16 * 1024_u64

// What one stored sample adds to the frames of its track.
enum SampleContent
{
    Frame           // A whole frame, or anything only the decoder can judge.
    FirstField      // One field, whose frame may continue in the next sample.
    SecondField     // The field that completes the frame of the sample before it.
}

// Where the picture of a sample is shown among the others of its group.
struct SampleOrder
{
    value:       s64
    startsGroup: bool     // The order of this picture and the next ones starts over.
}

// Reads the slice headers of samples in decoding order and recognizes the two fields of a frame.
//
// A muxer that copies access units stores each field of a frame coded as two fields in a sample of
// its own, since every field is one. A frame is what gets decoded and displayed, so a container
// index has to join them again.
#[Swag.NoCopy]
struct FieldPairing
{
    private
    {
        probe:       Decoder
        first:       SliceHeader     // First slice of the field that waits for the other one.
        awaitsField: bool
        fieldResets: bool            // That field restarts the picture order and the frame numbers.
        order:       SampleOrder     // Of the last sample.
        scratch:     Array!{u8}      // A read that starts inside the stripped prefix.
    }
}

// A sample as the container stores it, less the bytes its track strips off every frame.
private struct StoredSample
{
    source: *ByteSource
    entry:  SampleEntry
    prefix: [..] const u8
}

impl FieldPairing
{
    // Reads the `avcC` record of the track. Until then, no sample is examined.
    mtd configure(record: [..] const u8) fail => try .probe.configure(record)

    // Whether a sequence of the track can code fields. A track that cannot needs no pairing.
    mtd const codesFields()->bool
    {
        for ref sps in .probe.spsSet where sps.valid and not sps.frameMbsOnly
        {
            return true
        }

        return false
    }

    // Whether a sequence of the track can show its pictures in another order than it stores them.
    mtd const canReorder()->bool
    {
        const BaselineProfile = 66_u8
        const StoredOrder     = 2_u32
        for ref sps in .probe.spsSet where sps.valid and sps.profile != BaselineProfile and sps.pocType != StoredOrder
        {
            return true
        }

        return false
    }

    // Forgets the last sample: the next one does not follow it.
    mtd restart() { .awaitsField = false }

    // Reads what the next sample in decoding order holds.
    //
    // A damaged sample counts as a frame, so that decoding it reports the damage in its place.
    mtd readSample(source: *ByteSource, entry: SampleEntry, prefix: [..] const u8 = [])->SampleContent
    {
        let content = catch .examine({source, entry, prefix}) orelse .Frame
        .awaitsField = content == .FirstField
        return content
    }

    // Reads where the picture of the next sample in decoding order is shown.
    //
    // A damaged sample is shown right after the one before it.
    mtd readOrder(source: *ByteSource, entry: SampleEntry)->SampleOrder
    {
        .order.startsGroup = false
        discard .readSample(source, entry)
        return .order
    }

    // Takes the picture that `slice` starts, clause 8.2.1.
    private mtd placePicture(slice: *Slice, isIdr, isReference: bool)
    {
        let resets = .probe.resetsOrder()
        .probe.isRefPicture = isReference
        .order = {0, isIdr or resets}
        if resets
        {
            .probe.resetOrderAfterMarking(slice.header.deltaPocBottom)
        }
        else
        {
            .order.value = .probe.computePoc(ref slice.header)
        }
    }

    private mtd examine(sample: StoredSample)->SampleContent fail
    {
        var isPlaced: bool
        let total    = sample.entry.size + sample.prefix.count
        var position = 0_u64
        var hasField: bool
        while position < total
        {
            var size = 0_u64
            for byte in try .readPart(sample, position, .probe.nalLengthSize)
            {
                size = (size << 8) | byte
            }

            position += .probe.nalLengthSize
            if not size or position > total or size > total - position
            {
                fail InvalidFormatError{"H.264 sample ends inside a NAL unit"}
            }

            let header = (try .readPart(sample, position, 1))[0]
            let kind   = header & 31
            switch kind
            {
            case 7, 8:
                discard try .probe.readParameterSet(try .readPart(sample, position, size))

            case 1, 5:
                let bytes = try .readPart(sample, position + 1, Math.min(size - 1, MaxStoredSliceHeader))
                unescapeRbsp(ref .probe.rbsp, bytes)
                .probe.markingParsed = false
                .probe.mmcoOps.clear()
                var slice: Slice
                if not try slice.parseHeader(ref .probe, cast(u32, header) >> 5, kind == 5)
                {
                    break
                }

                if not isPlaced
                {
                    .placePicture(ref slice, kind == 5, header & 0x60 != 0)
                    isPlaced = true
                }

                if hasField
                {
                    if slice.header.structure != .first.structure
                    {
                        return .Frame
                    }

                    break
                }

                if .awaitsField and completesFrame(.first, slice.header, .fieldResets)
                {
                    return .SecondField
                }

                if slice.header.structure == StructureFrame
                {
                    return .Frame
                }

                hasField     = true
                .first       = slice.header
                .fieldResets = .probe.resetsOrder()
            }

            position += size
        }

        return hasField ? .FirstField : .Frame
    }

    // Returns a part of a sample, which stays valid until the next call.
    private mtd readPart(sample: StoredSample, position, count: u64)->[..] const u8 fail
    {
        let stripped = sample.prefix.count
        if position >= stripped
        {
            try sample.source.seek(sample.entry.offset + position - stripped)
            return (try sample.source.peek(count))[until count]
        }

        let start = Math.min(count, stripped - position)
        .scratch.clear()
        .scratch.add(sample.prefix[position until position + start])
        try sample.source.seek(sample.entry.offset)
        .scratch.add((try sample.source.peek(count - start))[until count - start])
        return .scratch.toSlice()
    }
}
