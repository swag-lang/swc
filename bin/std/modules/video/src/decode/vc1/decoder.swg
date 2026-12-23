//! Format: VC-1 (SMPTE ST 421) decoder component.
//! Supported: The pictures of the simple, main and advanced profiles, whole or cut into slices, progressive or interlaced.
//! Not supported: Pictures coded at a smaller size than their sequence, and beta versions of the format.
//! Role: This file owns decoder state, the units of a coded picture, and the pictures that others refer to.
//
#global namespace Vc1
#global internal

using Core, Core.Errors

using Mpeg2

// One unit of a coded picture, whose bytes are in `payload`.
private struct Unit
{
    start: u64
    end:   u64
    code:  u8
}

// Appends the bytes of a unit to `target` without the ones that keep codes from appearing in it.
func removeEscapes(bytes: [..] const u8, target: *Array!{u8})
{
    var from = 0_u64
    var at   = 2_u64
    while at < bytes.count
    {
        if bytes[at] == 3 and
           bytes[at - 1] == 0 and
           bytes[at - 2] == 0 and
           (at + 1 == bytes.count or bytes[at + 1] <= 3)
        {
            target.add(bytes[from until at])
            from = at + 1
            at   += 3
            continue
        }

        at += 1
    }

    target.add(bytes[from until bytes.count])
}

alias Vc1Stream = ReorderedStream!{PictureDecoder}

// Decodes a VC-1 or WMV9 track, one access unit at a time.
#[Swag.NoCopy]
struct PictureDecoder
{
    sequence:        Sequence
    header:          PictureHeader
    tables:          CodeTables
    anchorOld:       Frame     // The older of the two pictures that a bidirectional one sits between.
    anchorNew:       Frame     // The last picture that others refer to.
    current:         Frame
    anchors:         u32      // Reference pictures decoded, at most two.
    decoded:         u64      // Pictures decoded.
    leadingB:        u64      // Pictures left out before the current decode point.
    pictureTime:     s64      // Orders the pictures as they are shown.
    showsCurrent:    bool     // The last picture is in `current` rather than in `anchorNew`.
    isPending:       bool     // The sample has not been read yet.
    readsAnchor:     bool     // The picture read last, decoded or not, is one that others refer to.
    containerWidth:  s32      // Size that the container states. WMV9 pictures state none.
    containerHeight: s32
    payload:         Array!{u8}
    units:           Array!{Unit}
    grids:           [2] Array!{Vector}     // Motion of a bidirectional picture, by direction.
    macroblocks:     Array!{Macroblock}
    states:          Array!{BlockState}     // Of the blocks of two rows of macroblocks.
    differences:     [3] Array!{s16}        // Intra blocks before smoothing.
}

impl PictureDecoder
{
    // Reads what a container states about the stream: the headers of the advanced profile, or the
    // structure without a start code of the other ones.
    mtd configure(config: [..] const u8) fail
    {
        if not .tables.tile.nodes.count
        {
            .tables.build()
        }

        if nextStartCode(config, 0) == config.count
        {
            try .sequence.readMetadata(config, .containerWidth, .containerHeight)
            return
        }

        .split(config[nextStartCode(config, 0) until config.count])
        for unit in .units
        {
            discard try .readSetup(unit)
        }

        if not .sequence.width
        {
            fail InvalidFormatError{"VC-1 track has no sequence header"}
        }
    }

    mtd const layout()->PictureLayout
    {
        let sequence = ref .sequence
        var across   = sequence.aspectWidth
        var down     = sequence.aspectHeight
        if not across and sequence.displayWidth
        {
            // A size to show alone states the shape of the samples.
            across = sequence.displayWidth * sequence.height
            down   = sequence.displayHeight * sequence.width
        }

        let geometry = PictureGeometry{cast(s32, sequence.width), cast(s32, sequence.height), Math.max(across, 1), Math.max(down, 1)}
        return {geometry, sequence.profile != .Advanced and not sequence.bidirectional}
    }

    mtd const codecName()->string => .sequence.profile == .Advanced ? "VC-1" : "Windows Media Video 9"

    private mtd readSetup(unit: Unit)->bool fail
    {
        var bits = BitReader.create(.payload.storage(), unit.start, unit.end)
        switch unit.code
        {
        case CodeSequence:
            try .sequence.readHeader(ref bits)
            return true

        case CodeEntryPoint:
            if .sequence.width
            {
                try .sequence.readEntryPoint(ref bits)
            }

            return true

        default:
            return false
        }
    }

    // Cuts bytes at their start codes, and removes the bytes that keep codes from appearing within
    // a unit, annex E. Containers can leave out the first code when it is the one of a frame.
    private mtd split(bytes: [..] const u8)
    {
        .units.clear()
        .payload.clear()
        .payload.reserve(bytes.count + PayloadPadding)
        var at = nextStartCode(bytes, 0)
        if at
        {
            .addUnit(bytes[until at], CodeFrame)
        }

        while at + StartCodeSize <= bytes.count
        {
            let code = bytes[at + 3]
            let end  = nextStartCode(bytes, at + StartCodeSize)
            .addUnit(bytes[at + StartCodeSize until end], code)
            at = end
        }

        let length = .payload.count
        .payload.resize(length + PayloadPadding)
        Memory.clear(.payload.storage() + length, PayloadPadding)
    }

    private mtd addUnit(bytes: [..] const u8, code: u8)
    {
        let start = .payload.count
        removeEscapes(bytes, ref .payload)
        .units.add({start, .payload.count, code})
    }

    // Starts reading one access unit.
    mtd beginSample()
    {
        .isPending   = true
        .readsAnchor = false
    }

    // Decodes the picture of an access unit and says whether it holds one that can be shown.
    mtd nextPicture(bytes: [..] const u8)->bool fail
    {
        if not .isPending
        {
            return false
        }

        .isPending = false
        if .sequence.profile != .Advanced
        {
            return try .decodeMain(bytes)
        }

        .split(bytes)
        for unit, index in .units
        {
            if not try .readSetup(unit) and unit.code == CodeFrame
            {
                return try .decodeAdvanced(index)
            }
        }

        return false
    }

    // The picture the last call produced.
    mtd reference()->*Frame => .showsCurrent ? ref .current : ref .anchorNew

    // Forgets every reference, which a seek to a random access point needs.
    mtd reset()
    {
        .anchors     = 0
        .decoded     = 0
        .leadingB    = 0
        .isPending   = false
        .readsAnchor = false
    }

    private mtd decodeMain(bytes: [..] const u8)->bool fail
    {
        // Annex J counts a picture that the encoder left out as one of no more than a byte.
        if bytes.count <= 1
        {
            return .repeatAnchor()
        }

        .payload.clear()
        .payload.add(bytes)
        .payload.resize(bytes.count + PayloadPadding)
        Memory.clear(.payload.storage() + bytes.count, PayloadPadding)
        var bits     = BitReader.create(.payload.storage(), 0, bytes.count)
        let rounding = .header.rounding
        .readsAnchor = (try summarize(ref .sequence, bytes)).isReference
        try .header.readMain(ref bits, ref .sequence, ref .tables)
        if .header.isIntra()
        {
            .header.rounding = 1
        }
        else if .header.kind == .Predicted
        {
            .header.rounding = 1 - rounding
        }

        if .header.resolution
        {
            fail UnsupportedFormatError{"WMV9 picture is coded at a smaller size than its sequence, which is not supported"}
        }

        if not .beginFrame()
        {
            return false
        }

        .beginPicture()
        try .decodeRows(bits, 0, .rows())
        .finishFrame()
        return true
    }

    // Decodes the picture whose first unit is `first`.
    private mtd decodeAdvanced(first: u64)->bool fail
    {
        if not .sequence.hasEntry
        {
            fail InvalidFormatError{"VC-1 picture arrived before its entry point"}
        }

        let frameUnit = .units[first]
        var bits      = BitReader.create(.payload.storage(), frameUnit.start, frameUnit.end)
        .readsAnchor = (try summarize(ref .sequence, .payload.toSlice()[frameUnit.start until frameUnit.end])).isReference
        try .header.readAdvanced(ref bits, ref .sequence, ref .tables)
        if .header.isSkipped
        {
            return .repeatAnchor()
        }

        if not .beginFrame()
        {
            return false
        }

        .beginPicture()
        var row   = 0_s32
        var index = first
        while true
        {
            // A slice ends where the next one starts.
            var next       = index + 1
            var isFieldEnd = true
            var end        = .rows()
            while next < .units.count
            {
                let code = .units[next].code
                if code == CodeSlice
                {
                    let address = cast(s32, BitReader.create(.payload.storage(), .units[next].start, .units[next].end).peek(9))
                    end        = address - (.header.isSecond ? cast(s32, .current.fieldRows()) : 0)
                    isFieldEnd = false
                    if end <= row or end >= .rows()
                    {
                        fail InvalidFormatError{"VC-1 slice starts at an invalid row"}
                    }

                    break
                }

                if code == CodeField or code == CodeFrame
                {
                    break
                }

                next += 1
            }

            try .decodeRows(bits, row, end)
            let isSplit = .header.coding == .Field and not .header.isSecond
            if isFieldEnd and (not isSplit or next == .units.count or .units[next].code != CodeField)
            {
                if isSplit
                {
                    fail InvalidFormatError{"VC-1 frame has no second field"}
                }

                break
            }

            let unit = .units[next]
            bits  = BitReader.create(.payload.storage(), unit.start, unit.end)
            index = next
            if isFieldEnd
            {
                try .header.readField(ref bits, ref .sequence, ref .tables, isSecond: true)
                .beginPicture()
                row = 0
                continue
            }

            row         = end
            bits.bitPos += 9
            if bits.flag()
            {
                let isSecond = .header.isSecond
                try .header.readAdvanced(ref bits, ref .sequence, ref .tables)
                if isSecond
                {
                    try .header.readField(ref bits, ref .sequence, ref .tables, isSecond: true)
                }
            }
        }

        .finishFrame()
        return true
    }

    // Shows the last reference picture once more, as a new reference.
    private mtd repeatAnchor()->bool
    {
        if not .anchors
        {
            return false
        }

        .current.prepare(ref .sequence)
        .current.copyFrom(ref .anchorNew)
        .header.kinds[0]    = .Predicted
        .header.refDistance = 0
        .finishFrame()
        return true
    }

    // Rows of macroblocks in the picture or in each of its fields.
    private mtd const rows()->s32 => cast(s32, .header.coding == .Field ? .current.fieldRows() : .current.rows)

    // Prepares the picture, unless it refers to one that has not been decoded.
    private mtd beginFrame()->bool
    {
        let needed = .header.kinds[0] == .Bidirectional ? 2_u32 : (.header.kinds[0] == .Predicted ? 1_u32 : 0_u32)
        if .anchors < needed
        {
            if .anchors and not .header.isReference()
            {
                .leadingB += 1
            }

            return false
        }

        // A sequence that changes its size starts with a picture that refers to no other one.
        .current.prepare(ref .sequence)
        for anchor in [ref .anchorOld, ref .anchorNew] where anchor.width != .current.width or anchor.height != .current.height
        {
            anchor.prepare(ref .sequence)
            anchor.fill()
        }

        .current.coding      = .header.coding
        .current.order       = .header.coding == .Progressive ? .Progressive : .header.topFirst ? .TopFirst : .BottomFirst
        .current.kinds       = .header.kinds
        .current.refDistance = .header.refDistance
        .current.isReduced   = .header.isReduced
        if .header.kinds[0] == .Predicted
        {
            .anchorNew.changeRange(.header.isReduced)
        }

        return true
    }

    private mtd finishFrame()
    {
        // A reference picture is shown after the ones that follow it and refer to it.
        const ReferenceTime = 1_s64 << 40
        let isReference = .header.isReference()
        .showsCurrent = not isReference
        .pictureTime  = cast(s64, .decoded) + (isReference ? ReferenceTime : 0)
        .decoded      += 1
        if isReference
        {
            var other: Frame = #move .anchorOld
            .anchorOld = #move .anchorNew
            .anchorNew = #move .current
            .current   = #move other
            .anchors   = Math.min(.anchors + 1, 2_u32)
        }
    }

    // Returns the last field of a parity that a picture refers to ahead of it, or the whole frame.
    mtd forwardFrame(parity: u64)->*Frame
    {
        // The first field of a frame stands in for the one of the same parity before it.
        if .header.coding == .Field and
           .header.isSecond and
           parity == (.header.isBottom ? 0_u64 : 1_u64)
        {
            return ref .current
        }

        return .header.isBidirectional() ? ref .anchorOld : ref .anchorNew
    }

    // Prepares the picture or the field that the header describes.
    private mtd beginPicture()
    {
        let isField = .header.coding == .Field
        let count   = .current.columns * (isField ? .current.fieldRows() : .current.rows)
        .macroblocks.resize(count)
        .states.resize(.current.columns * 12)
        .current.isHalf[isField and .header.isBottom ? 1 : 0] = isField and .header.isHalf()
        for ref grid in .grids
        {
            grid.resize(count * 4)
        }

        for ref plane, index in .differences
        {
            plane.resize(.header.isSmoothed() ? .current.planes[index].count : 0)
        }

        for parity in 2_u64 where .header.changes[parity].isUsed
        {
            .forwardFrame(parity).changeLevels(.header.changes[parity], parity)
        }
    }

    // Decodes rows of macroblocks that predict only from each other.
    private mtd decodeRows(bits: BitReader, first, end: s32) fail
    {
        var slice = SliceDecoder.create(me, bits)
        try slice.decode(first, end)
    }
}
