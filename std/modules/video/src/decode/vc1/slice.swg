//! Format: VC-1 (SMPTE ST 421) decoder component.
//! Supported: Slices of frames and of fields, and the quantizers and coded blocks of their macroblocks.
//! Not supported: This file does not know the modes of macroblocks.
//! Role: This file owns the state of one slice, and what the macroblocks of every coding mode share.
//
#global namespace Vc1
#global internal
#global #[Swag.StrictSafety]

using Core, Core.Errors

using Mpeg2

// What one macroblock leaves for the ones after it and for the filters.
struct Macroblock
{
    transforms:       [6] u8
    coded:            [6] u8     // Quarters of each block that have differences, the first one in the lowest bit.
    chroma:           Vector     // Of the first reference, once inside its range.
    intra:            u8         // One bit a block, the first one in the lowest.
    pattern:          u8         // Blocks that have coefficients, the first one in the highest of six bits.
    quantizer:        u8
    step:             u8       // Distance between two levels.
    isWhole:          bool     // One vector moves the four blocks.
    isFieldTransform: bool     // Each luma block holds the lines of one field.
    isSmoothed:       bool
}

// Decodes consecutive rows of macroblocks that predict only from each other.
struct SliceDecoder
{
    #[Swag.View]
    sequence:     *const Sequence
    #[Swag.View]
    header:       *const PictureHeader
    #[Swag.View]
    tables:       *const CodeTables
    #[Swag.View]
    frame:        *const Frame     // The picture that is being decoded.
    #[Swag.View]
    next:         *const Frame     // The reference picture shown after a bidirectional one.
    bits:         Mpeg2.BitReader
    columns:      s32     // Macroblocks of the picture or of the field.
    pictureRows:  s32
    row:          s32
    column:       s32
    firstRow:     s32
    #[Swag.View]
    targets:      [3] [..] u8     // From the first line of the picture or of the field.
    strides:      [3] u64
    references:   [2, 2, 3] Reference     // By direction, by parity of the field and by plane.
    #[Swag.View]
    vectors:      [2] [..] Vector         // By direction.
    vectorStride: u64
    fieldScales:  [2, 2] FieldScale
    #[Swag.View]
    macroblocks:  [..] Macroblock
    #[Swag.View]
    macro:        *Macroblock     // The one that is being decoded.
    #[Swag.View]
    states:       [..] BlockState
    #[Swag.View]
    differences:  [3] [..] s16
    smooths:      bool

    // Coefficients.
    #[Swag.Align(32)]
    block:           [64] s16
    levelSize:       u32     // Sizes that the first escaped coefficient of a slice states.
    runSize:         u32
    fixedLevelSize:  u32      // Bits of the level that still have to be read.
    transformChoice: u32      // TTMB.
    isFirstBlock:    bool     // No coded inter block of the macroblock has been read.
}

impl SliceDecoder
{
    func create(decoder: *PictureDecoder, bits: Mpeg2.BitReader)->SliceDecoder
        where result from decoder or bits
    {
        let header   = ref decoder.header
        let frame    = ref decoder.current
        let isField  = header.coding == .Field
        let isBottom = isField and header.isBottom
        let motion   = frame.vectors.toSlice()[frame.vectorBase(isBottom) to]
        let luma     = mutableSamplesOf(ref frame.planes[0])
        let blue     = mutableSamplesOf(ref frame.planes[1])
        let red      = mutableSamplesOf(ref frame.planes[2])
        let forward  = header.isBidirectional() ? decoder.grids[Forward].toSlice() : motion
        let backward = decoder.grids[Backward].toSlice()
        var result   = SliceDecoder{
            sequence: ref decoder.sequence,
            header: header,
            tables: ref decoder.tables,
            frame: frame,
            next: ref decoder.anchorNew,
            bits: bits,
            columns: cast(s32, frame.columns),
            pictureRows: cast(s32, isField ? frame.fieldRows() : frame.rows),
            targets: [luma, blue, red],
            vectors: [forward, backward],
            vectorStride: frame.columns * 2,
            macroblocks: decoder.macroblocks.toSlice(),
            macro: ref decoder.macroblocks[0],
            states: decoder.states.toSlice(),
            differences: [decoder.differences[0].toSlice(), decoder.differences[1].toSlice(), decoder.differences[2].toSlice()],
            smooths: header.isSmoothed()}
        for plane in 3_u64
        {
            let stride = frame.stride(plane)
            if isBottom
            {
                result.targets[plane] = mutableSamplesOf(ref frame.planes[plane])[stride to]
            }

            result.strides[plane] = isField ? stride * 2 : stride
        }

        if header.isIntra()
        {
            return result
        }

        for parity in 2_u64
        {
            let ahead = decoder.forwardFrame(parity)
            for plane in 3_u64
            {
                result.references[Forward, parity, plane]  = ahead.reference(plane)
                result.references[Backward, parity, plane] = decoder.anchorNew.reference(plane)
            }
        }

        if isField
        {
            result.prepareScales()
        }

        return result
    }

    mtd decode(first, end: s32) fail
        where .macro keeps .macroblocks
    {
        .firstRow = first
        for row in first until end
        {
            .row = row
            for column in .columns
            {
                .column      = column
                .macro       = ref .macroblocks[cast(u64, row * .columns + column)]
                deref .macro = {}
                .setEdgeQuantizer()
                if .header.isIntra()
                {
                    try .decodeIntraMacroblock()
                }
                else
                {
                    switch .header.coding
                    {
                    case .Progressive:
                        if .header.isBidirectional()
                        {
                            try .decodeBidirectional()
                        }
                        else
                        {
                            try .decodePredicted()
                        }

                    case .Field:
                        try .decodeFieldMacroblock()

                    case .Frame:
                        try .decodeFrameMacroblock()
                    }
                }
            }

            if .bits.overran()
            {
                fail InvalidFormatError{"VC-1 picture is truncated"}
            }

            if .sequence.syncMarkers and row + 1 < end and .header.isReference()
            {
                try .skipSyncMarker()
            }
        }

        .finishRows(first, end)
    }

    // Section 8.8.
    private mtd skipSyncMarker() fail
    {
        const ShortMarker = 0xAA_u32
        const LongMarker  = 0xAB_u32
        if .bits.flag()
        {
            return
        }

        .bits.bitPos = (.bits.bitPos + 7) & ~7_u64
        let marker = .bits.read(24)
        if marker != ShortMarker and marker != LongMarker
        {
            fail InvalidFormatError{"WMV9 picture has an invalid synchronization marker"}
        }

        .bits.bitPos += marker == ShortMarker ? 40_u64 : 88_u64
        if .bits.overran()
        {
            fail InvalidFormatError{"WMV9 picture is truncated"}
        }
    }

    // Gives a macroblock the quantizer it has when it states none, section 7.1.1.31.
    private mtd setEdgeQuantizer()
    {
        var edges = 0_u8
        edges |= .column ? 0_u8 : EdgeLeft
        edges |= .row ? 0_u8 : EdgeTop
        edges |= .column + 1 < .columns ? 0_u8 : EdgeRight
        edges |= .row + 1 < .pictureRows ? 0_u8 : EdgeBottom
        let isOther = edges & .header.altEdges != 0
        .setQuantizer(isOther ? .header.altQuantizer : .header.quantizer, not isOther)
    }

    // Half a step more only goes with a quantizer that is not stated by itself, section 8.1.3.8.
    private mtd setQuantizer(quantizer: s32, isPictures: bool)
    {
        .macro.quantizer = cast(u8, quantizer)
        .macro.step      = cast(u8, quantizer * 2 + (isPictures ? .header.halfStep : 0))
    }

    // Reads MQDIFF when macroblocks state their quantizer, section 7.1.3.5.
    mtd readQuantizer() fail
    {
        if not .header.eachQuantizer
        {
            return
        }

        if .header.twoQuantizers
        {
            let isOther = .bits.flag()
            .setQuantizer(isOther ? .header.altQuantizer : .header.quantizer, not isOther)
            return
        }

        let difference = cast(s32, .bits.read(3))
        let quantizer  = difference == 7 ? cast(s32, .bits.read(5)) : .header.quantizer + difference
        if not quantizer or quantizer > MaxQuantizer
        {
            fail InvalidFormatError{"VC-1 macroblock has an invalid quantizer"}
        }

        .setQuantizer(quantizer, false)
    }

    // Reads CBPCY of a macroblock that is not in an intra picture.
    mtd readPattern() fail
    {
        let table = .header.coding == .Progressive ? ref .tables.interPattern[.header.patternTable] : ref .tables.interlacedPattern[.header.patternTable]
        let entry = table.read(ref .bits)
        if entry < 0
        {
            fail InvalidFormatError{"VC-1 macroblock has an invalid set of coded blocks"}
        }

        .macro.pattern = cast(u8, entry)
    }

    #[Swag.Inline]
    mtd const isCoded(block: u32)->bool => .macro.pattern & (0x20_u8 >> block) != 0

    #[Swag.Inline]
    mtd const place()->u64 => cast(u64, .row * .columns + .column)
}
