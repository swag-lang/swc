//! Format: Avid DNxHD and DNxHR (VC-3, SMPTE ST 2019-1) decoder component.
//! Supported: Progressive frames, frames of two fields, and macroblocks that choose between both, in 4:2:0, 4:2:2, 4:4:4 and RGB.
//! Not supported: The alpha channel, which the picture is shown without.
//! Role: This file owns the decoding of one frame and the distribution of its macroblock rows.
//
#global namespace Dnxhd
#global internal

using Core, Core.Errors, Core.Math, Pixel

// Decodes frames, each from its own bytes alone.
#[Swag.NoCopy]
struct Decoder
{
    header: FrameHeader
    blocks: BlockReader
    frame:  Frame
}

// What the lanes that decode the macroblock rows of one coding unit share.
private struct UnitContext
{
    decoder:  *Decoder
    bytes:    [..] const u8
    firstRow: u64     // Row of the frame the unit begins on.
    rowStep:  u64     // Rows of the frame between two rows of the unit.
}

impl Decoder
{
    // Decodes one stored frame into `frame`. `declaredMatrix` is the colour matrix the container
    // states, for a stream that leaves it out.
    mtd decode(bytes: [..] const u8, declared: u16) fail
    {
        try .header.read(bytes)
        .blocks.prepare(ref .header)
        let header = ref .header
        let matrix = header.statesMatrix or header.isRgb ? header.matrix : declaredMatrix(declared, cast(s32, header.width), cast(s32, header.height), false)

        // The last bit of a macroblock header tells that it holds luma. Pictures use one form.
        let row      = try header.rowBytes(bytes, 0)
        let usesLuma = header.isRgb and row.count > 1 and row[1] & 0x10 != 0
        .frame.prepare(header, matrix, usesLuma)
        if not header.profile.isField
        {
            try .decodeUnit(bytes, 0, 1)
            return
        }

        // Both fields have the same size, and stand one after the other.
        let half  = bytes.count / 2
        let first = header.isSecond ? 1_u64 : 0_u64
        try .decodeUnit(bytes[until half], first, 2)
        if not startsUnit(bytes[half to])
        {
            fail InvalidFormatError{"DNxHD frame does not hold its second field"}
        }

        var second: FrameHeader
        try second.read(bytes[half to])
        if second.identity != header.identity or
           second.width != header.width or
           second.height != header.height or
           second.headerSize != header.headerSize or
           second.shiftY != header.shiftY
        {
            fail InvalidFormatError{"DNxHD fields of a frame differ in format"}
        }

        try .decodeUnit(bytes[half to], 1 - first, 2)
    }

    private mtd decodeUnit(bytes: [..] const u8, firstRow, rowStep: u64) fail
    {
        if bytes.count <= .header.headerSize
        {
            fail InvalidFormatError{"DNxHD frame is truncated"}
        }

        let context = UnitContext{me, bytes, firstRow, rowStep}
        try parallel for |context| row in cast(u64, .header.mbRows)
        {
            try context.decodeRow(row)
        }
    }
}

private impl UnitContext
{
    mtd const decodeRow(row: u64) fail
    {
        const HeaderBits = 12_u32
        const MaxBlocks  = 12_u64
        let decoder = .decoder
        let header  = ref decoder.header
        var bits    = ProRes.BitReader.create(try header.rowBytes(.bytes, row))

        // Each component codes the first coefficient of its blocks as a difference along the row.
        var previous: [3] s32
        let is444   = not header.shiftX
        let groups  = is444 ? 2_u64 : 1_u64
        let chromas = header.shiftY ? 1_u64 : 2_u64
        for column in cast(u64, header.mbWidth)
        {
            // The scale is the middle of the header. One bit before or after it is a choice of the
            // macroblock, which other identifiers leave at zero.
            let head     = bits.read(HeaderBits)
            let isField  = header.isAdaptive and (head >> (HeaderBits - 1)) != 0
            let scale    = header.isAdaptive ? (head >> 1) & 0x3FF : head >> 1
            let isMatrix = header.isRgb and (head & 1) != 0
            if not scale
            {
                fail InvalidFormatError{"DNxHD macroblock has no quantization scale"}
            }

            let step = isField ? 2_u64 : 1_u64

            // Blocks go in two halves of a macroblock, each one luma then chroma.
            for half in 2_u64
            {
                for index in 2_u64
                {
                    let line = isField ? half : half * 8
                    try .decodeBlock(ref bits, 0, row * 16 + line, column * 16 + index * 8, step, scale, ref previous[0])
                }

                if half >= chromas
                {
                    continue
                }

                for plane in 1_u64 to 2
                {
                    for index in groups
                    {
                        let line = isField ? half : half * 8
                        let top  = row * (16 >> header.shiftY) + line
                        try .decodeBlock(ref bits, plane, top, column * (is444 ? 16 : 8) + index * 8, step, scale, ref previous[plane])
                    }
                }
            }

            if isMatrix
            {
                .convertColour(row, column)
            }
        }

        if bits.overran()
        {
            fail InvalidFormatError{"DNxHD macroblock row is truncated"}
        }
    }

    // Decodes the block whose first sample is on the line `top` of the coding unit. `step` counts
    // the lines of the unit between two rows of the block.
    #[Swag.Inline]
    mtd const decodeBlock(bits: *ProRes.BitReader, plane, top, left, step: u64, scale: u32, previous: *s32) fail
    {
        var block: [64] s16
        let frame   = ref .decoder.frame
        let header  = ref .decoder.header
        let weights = plane and not header.isRgb ? 1_u64 : 0_u64
        try .decoder.blocks.read(bits, block.buffer, weights, scale, previous)
        let stride = frame.strides[plane]
        let origin = frame.planes[plane].storage() + (.firstRow + top * .rowStep) * stride + left
        writeBlock(block.buffer, origin, stride * step * .rowStep, header.profile.isDeep, frame.depth)
    }

    // Turns a macroblock coded as luma and colour differences into red, green and blue, formula 9.2
    // of ST 2019-1.
    mtd const convertColour(row, column: u64)
    {
        const RedOfCr   = 1.5748
        const GreenOfCb = -0.187324
        const GreenOfCr = -0.468124
        const BlueOfCb  = 1.8556
        let frame  = ref .decoder.frame
        let stride = frame.strides[0]
        let center = cast(f32, 1_u32 << (frame.depth - 1))
        let limit  = cast(f32, (1_u32 << frame.depth) - 1)
        let start  = row * 16 * stride + column * 16
        for line in 16_u64
        {
            let red   = frame.planes[0].storage() + start + line * stride
            let green = frame.planes[1].storage() + start + line * stride
            let blue  = frame.planes[2].storage() + start + line * stride
            for x in 16_u64
            {
                let y  = cast(f32, red[x]) + 0.5
                let cb = cast(f32, green[x]) - center
                let cr = cast(f32, blue[x]) - center
                red[x]   = cast(u16, Math.clamp(y + RedOfCr * cr, 0, limit))
                green[x] = cast(u16, Math.clamp(y + GreenOfCb * cb + GreenOfCr * cr, 0, limit))
                blue[x]  = cast(u16, Math.clamp(y + BlueOfCb * cb, 0, limit))
            }
        }
    }
}
