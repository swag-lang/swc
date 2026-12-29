//! Format: MPEG-1 and MPEG-2 video (ISO/IEC 11172-2 and 13818-2) decoder component.
//! Supported: 8-bit 4:2:0 and 4:2:2 frame and field pictures, intra, predicted and bidirectional, progressive and interlaced.
//! Not supported: 4:4:4 sampling, D pictures, scalable extensions, pictures with missing slices, and streams that begin without an intra picture.
//! Role: This file owns decoder state: access units, reference frames, and the distribution of slices.
//
#global namespace Mpeg2
#global internal

using Core, Core.Errors

// Below this many macroblocks a picture decodes faster on one thread than it is handed out.
private const MinParallelMacroblocks = 400_u32

private const NoFrame = Swag.U32.Max

// Where one slice of a picture lies in the payload, past its start code.
private struct SliceRange
{
    start: u64
    end:   u64
    row:   u32
}

// What the lanes that decode the rows of one picture share.
private struct SliceContext
{
    decoder: *const Decoder
    bytes:   [..] const u8
    first:   SliceDecoder     // The state every slice begins with.
    count:   u32     // Macroblocks decoded so far.
}

// Decodes MPEG-1 and MPEG-2 access units in decoding order.
//
// An access unit holds the headers, the slices and, for a frame coded as two fields, both field
// pictures. Whoever feeds the decoder owns display order; `Mpeg2Stream` does it for a track.
#[Swag.NoCopy]
struct Decoder
{
    sequence:     Sequence
    configured:   Sequence     // What the setup headers stated, restored by a reset.
    weights:      Weights
    setupWeights: Weights
    hasSequence:  bool
    picture:      PictureHeader
    frames:       [3] Frame     // Two references, and the bidirectional frame.
    older:        u32           // The reference shown first.
    newer:        u32 = 1
    current:      u32 = NoFrame     // Frame the last access unit produced.
    pendingField: u32     // Structure of a first field that waits for its second.
    slices:       Array!{SliceRange}
    rowSlices:    Array!{u32}     // First slice of each macroblock row, then the slice count.
    covered:      Array!{u8}

    skipsBidirectional: bool     // Passes over the bidirectional picture of the unit.
    hasSkipped:         bool     // Whether the unit held one.
}

impl Decoder
{
    // Reads the headers a container states apart from the pictures. Decoding then accepts access
    // units that repeat none of them.
    mtd configure(config: [..] const u8) fail
        where ends .rowSlices
        where ends .slices
    {
        .hasSequence = false
        var padded: Array!{u8}
        padded.reserve(config.count + PayloadPadding)
        padded.add(config)
        padPayload(ref padded)
        try .readUnit(padded.toSlice(), config.count, false)
        if not .hasSequence
        {
            fail InvalidFormatError{"MPEG-2 track has no sequence header"}
        }

        .configured   = .sequence
        .setupWeights = .weights
        .reset()
    }

    // Forgets every picture and returns to the setup headers.
    mtd reset()
    {
        .sequence     = .configured
        .weights      = .setupWeights
        .current      = NoFrame
        .pendingField = 0
        for index in 3_u64
        {
            .frames[index].isReady = false
            .frames[index].sample  = Swag.U64.Max
        }
    }

    // Decodes the access unit in `payload` into the frame `output` returns, naming it `sample`.
    // The payload gains the padding the bit reader needs. With `skipsBidirectional` a picture no
    // other one predicts from is passed over without being reconstructed.
    mtd decode(payload: *Array!{u8}, sample: u64, skipsBidirectional: bool) fail
        where ends .rowSlices
        where ends .slices
    {
        let size = payload.count
        padPayload(payload)
        .current            = NoFrame
        .pendingField       = 0
        .skipsBidirectional = skipsBidirectional
        .hasSkipped         = false
        try .readUnit(payload.toSlice(), size, true)
        if .hasSkipped
        {
            return
        }

        if .current == NoFrame
        {
            fail InvalidFormatError{"MPEG-2 access unit holds no picture"}
        }

        if .pendingField
        {
            fail InvalidFormatError{"MPEG-2 access unit holds one field of its frame"}
        }

        .frames[.current].isReady = true
        .frames[.current].sample  = sample
    }

    // Whether a decode that failed was predicting the second field of the first frame since the
    // last reset, which has no frame before it to read.
    mtd const lacksOlderFrame()->bool => .pendingField != 0 and
                                         .picture.kind == PicturePredicted and
                                         not .usableFrame(.older)

    // Returns the frame that holds the picture of `sample`, while a reference or the last
    // bidirectional frame still keeps it.
    mtd const find(sample: u64)->maybe *const Frame
    {
        for index in 3_u64 where .frames[index].isReady and .frames[index].sample == sample
        {
            return ref .frames[index]
        }

        return null
    }

    // Walks the start codes of one unit. A picture is decoded once all its slices are known.
    private mtd readUnit(padded: [..] const u8, size: u64, decodesPictures: bool) fail
    {
        // The bit readers take the padding too; the start codes are in the unit alone.
        let bytes = padded[until size]
        var hasPicture: bool
        .slices.clear()
        var at = nextStartCode(bytes, 0)
        while at < bytes.count
        {
            let code   = bytes[at + 3]
            let start  = at + StartCodeSize
            let end    = nextStartCode(bytes, start)
            var reader = BitReader.create(padded, start, end)
            at = end
            if code >= CodeFirstSlice and code <= CodeLastSlice
            {
                if hasPicture
                {
                    .slices.add({start, end, try .sliceRow(reader, code)})
                }

                continue
            }

            // Any other code past the slices ends the picture they belong to.
            if hasPicture and not .slices.isEmpty()
            {
                try .decodePicture(padded)
                hasPicture = false
            }

            switch code
            {
            case CodeSequenceHeader:
                try .sequence.readHeader(ref reader)
                try .weights.readSequence(ref reader)
                .hasSequence = true

            case CodeExtension:
                try .readExtension(ref reader, hasPicture)

            case CodePicture:
                if not decodesPictures
                {
                    return
                }

                if not .hasSequence
                {
                    fail InvalidFormatError{"MPEG-2 picture comes before its sequence header"}
                }

                if hasPicture
                {
                    fail InvalidFormatError{"MPEG-2 picture has no slice"}
                }

                try .picture.readHeader(ref reader)
                hasPicture = true

            default:
                break
            }
        }

        if hasPicture
        {
            if .slices.isEmpty()
            {
                fail InvalidFormatError{"MPEG-2 picture has no slice"}
            }

            try .decodePicture(padded)
        }
    }

    private mtd readExtension(reader: *BitReader, hasPicture: bool) fail
    {
        switch reader.read(4)
        {
        case ExtensionSequence:
            if not .hasSequence
            {
                fail InvalidFormatError{"MPEG-2 sequence extension comes before its header"}
            }

            try .sequence.readExtension(reader)

        case ExtensionDisplay:
            try .sequence.readDisplay(reader)

        case ExtensionQuantMatrix:
            try .weights.readExtension(reader)

        case ExtensionPictureCoding:
            if hasPicture
            {
                try .picture.readExtension(reader)
            }

        case ExtensionScalable:
            fail UnsupportedFormatError{"MPEG-2 scalable streams are not supported"}

        default:
            break
        }
    }

    // The macroblock row a slice begins in, clause 6.3.16.
    private mtd const sliceRow(reader: BitReader, code: u8)->u32 fail
    {
        var row = cast(u32, code) - 1
        if not .sequence.isMpeg1 and .sequence.height > MaxPlainSliceHeight
        {
            row += reader.peek(3) << 7
        }

        let rows = .picture.structure == StructureFrame ? .sequence.mbHeight : .sequence.mbHeight / 2
        if row >= rows
        {
            fail InvalidFormatError{"MPEG-2 slice lies below its picture"}
        }

        return row
    }

    // Decodes the gathered slices as one frame, or as one field of it.
    private mtd decodePicture(padded: [..] const u8) fail
    {
        if .picture.kind == PictureBidirectional and .skipsBidirectional
        {
            .slices.clear()
            .hasSkipped = true
            return
        }

        if .sequence.isMpeg1 == .picture.hasCodingExtension
        {
            fail InvalidFormatError{"MPEG-2 picture and sequence disagree on their extensions"}
        }

        if not .picture.hasValidRanges()
        {
            fail InvalidFormatError{"MPEG-2 picture states an unusable motion range"}
        }

        let isSecond = try .selectFrame()
        let isFrame  = .picture.structure == StructureFrame
        let mbHeight = isFrame ? .sequence.mbHeight : .sequence.mbHeight / 2
        let mbCount  = .sequence.mbWidth * mbHeight
        .covered.resize(mbCount)
        .covered.fill(0)

        let slice = SliceDecoder{
            reader: BitReader.create(padded, 0, 0),
            picture: ref .picture,
            weights: ref .weights,
            scan: .picture.alternateScan ? cast([..] const u8, Mpeg4.ScanAlternateVerticalPaired) : cast([..] const u8, Mpeg4.ScanZigzagPaired),
            frame: ref .frames[.current],
            references: .selectReferences(isSecond),
            covered: .covered.storage(),
            mbWidth: cast(s32, .sequence.mbWidth),
            mbHeight: cast(s32, mbHeight),
            codedWidth: cast(s32, .sequence.mbWidth * 16),
            codedHeight: cast(s32, .sequence.mbHeight * 16),
            isMpeg1: .sequence.isMpeg1,
            isFrame: isFrame,
            is422: .sequence.chromaFormat == Chroma422}
        try .decodeSlices(padded, slice, mbCount)
        .slices.clear()
        .pendingField = isFrame or isSecond ? 0 : .picture.structure
    }

    // Picks the frame the picture writes. Returns whether it completes the frame of a first field.
    private mtd selectFrame()->bool fail
    {
        if .pendingField
        {
            if .picture.structure != StructureFrame - .pendingField
            {
                fail InvalidFormatError{"MPEG-2 field picture does not complete its frame"}
            }

            return true
        }

        if .current != NoFrame
        {
            fail InvalidFormatError{"MPEG-2 access unit holds more than one picture"}
        }

        if .picture.structure != StructureFrame and .sequence.isProgressive
        {
            fail InvalidFormatError{"MPEG-2 progressive sequence holds a field picture"}
        }

        if .picture.kind == PictureBidirectional
        {
            .current = 2
        }
        else
        {
            Core.swap(ref .older, ref .newer)
            .current = .newer
        }

        // The first field stored is the first one shown, clause 6.3.10.
        let isTopFirst = .picture.structure == StructureFrame ? .picture.topFieldFirst : .picture.structure == StructureTop
        let isWhole    = .sequence.isProgressive or .picture.progressiveFrame
        .frames[.current].prepare(ref .sequence)
        .frames[.current].order = isWhole ? .Progressive : isTopFirst ? .TopFirst : .BottomFirst
        return false
    }

    // Returns a reference frame, or null when it is missing or comes from a sequence of another size.
    private mtd const usableFrame(index: u32)->maybe *const Frame
    {
        let frame = ref .frames[index]
        return frame.isReady and frame.sequence.sameGeometry(ref .sequence) ? frame : null
    }

    // The frames each direction reads, by the parity of the lines, clause 7.6.2.1.
    private mtd selectReferences(isSecond: bool)->[2, 2] maybe *const Frame
    {
        let forward  = .usableFrame(.older)
        let backward = .usableFrame(.newer)

        var result: #returntype
        for parity in 2_u64
        {
            result[0, parity] = forward
            result[1, parity] = backward
        }

        // The second field of a reference frame reads the first one, just decoded beside it.
        if isSecond and .picture.kind == PicturePredicted
        {
            let first = .pendingField == StructureTop ? 0_u64 : 1_u64
            result[0, first] = ref .frames[.current]
        }

        return result
    }

    // Decodes every slice, on several threads when the rows allow it, and checks that together
    // they cover the picture.
    private mtd decodeSlices(padded: [..] const u8, first: SliceDecoder, mbCount: u32) fail
    {
        let rows = cast(u64, first.mbHeight)

        // An MPEG-1 slice can cross rows, so only MPEG-2 rows are independent.
        if first.isMpeg1 or
           mbCount < MinParallelMacroblocks or
           Swag.workerCount() < 2 or
           not .groupRows(rows)
        {
            var lane  = first
            var count = 0_u32
            for slice in .slices
            {
                let reader = BitReader.create(padded, slice.start, slice.end)
                count += try lane.decode(reader, slice.row, .sequence.height)
            }

            try checkCoverage(count, mbCount)
            return
        }

        var context = SliceContext{me, padded, first, 0}
        try parallel for |ref context| row in rows
        {
            let decoder = context.decoder
            var lane    = context.first
            var count   = 0_u32
            for index in decoder.rowSlices[row] until decoder.rowSlices[row + 1]
            {
                let slice  = decoder.slices[index]
                let reader = BitReader.create(context.bytes, slice.start, slice.end)
                count += try lane.decode(reader, slice.row, decoder.sequence.height)
            }

            discard Atomic.add(ref context.count, count)
        }

        try checkCoverage(context.count, mbCount)
    }

    // Finds the slices of each row. Returns false when they do not follow the rows in order.
    private mtd groupRows(rows: u64)->bool
    {
        .rowSlices.clear()
        for index in .slices.count
        {
            let row = cast(u64, .slices[index].row)
            if row + 1 < .rowSlices.count
            {
                return false
            }

            while .rowSlices.count <= row
            {
                .rowSlices.add(cast(u32, index))
            }
        }

        while .rowSlices.count <= rows
        {
            .rowSlices.add(cast(u32, .slices.count))
        }

        return true
    }
}

private func checkCoverage(count, expected: u32) fail
{
    if count != expected
    {
        fail InvalidFormatError{"MPEG-2 picture misses slices"}
    }
}

private func padPayload(payload: *Array!{u8})
{
    let count = payload.count
    payload.resize(count + PayloadPadding)
    Memory.clear(payload.storage() + count, PayloadPadding)
}
