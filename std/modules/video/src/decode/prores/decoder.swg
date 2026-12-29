//! Format: Apple ProRes (SMPTE RDD 36) decoder component.
//! Supported: Progressive and interlaced frames of every 422 and 4444 profile, with alpha.
//! Not supported: ProRes RAW, frames with missing slices, and frames that hold one field of two.
//! Role: This file owns the decoding of one frame and the distribution of its slices.
//
#global namespace ProRes
#global internal

using Core, Core.Errors, Core.Math

// Where the colour of a slice without chroma stands: the middle of the range.
private const NeutralChroma = 512_u16

// Decodes frames, each from its own bytes alone.
#[Swag.NoCopy]
struct Decoder
{
    header: FrameHeader
    scan:   ScanOrder
    slices: Array!{SliceRange}
    frame:  Frame
}

// What the lanes that decode the slices of one picture share.
private struct PictureContext
{
    #[Swag.View]
    decoder:  *Decoder
    bytes:    [..] const u8
    firstRow: u64     // Row of the frame the picture begins on.
    rowStep:  u64     // Rows of the frame between two rows of the picture.
}

impl Decoder
{
    // Decodes one stored frame into `frame`. `declaredMatrix` is the colour matrix the container
    // states. Alpha takes time of its own, and is decoded in the form that `alpha` asks for.
    mtd decode(stored: [..] const u8, declaredMatrix: u16, alpha: AlphaForm) fail
        where ends .frame.deepAlpha
        where ends .slices
    {
        let bytes = frameContent(stored)
        var at    = try .header.read(bytes)
        .scan.prepare(ref .header)

        // The slice table bounds the picture by the bytes there are, before it takes any storage.
        at = try readPicture(bytes, at, ref .header, ref .slices)
        .frame.prepare(ref .header, .header.yuvMatrix(declaredMatrix), alpha)
        if not .header.isInterlaced()
        {
            try .decodePicture(bytes, 0, 1)
            return
        }

        let first = .header.structure == .TopFieldFirst ? 0_u64 : 1_u64
        try .decodePicture(bytes, first, 2)
        discard try readPicture(bytes, at, ref .header, ref .slices)
        try .decodePicture(bytes, 1 - first, 2)
    }

    private mtd decodePicture(bytes: [..] const u8, firstRow, rowStep: u64) fail
    {
        let context = PictureContext{me, bytes, firstRow, rowStep}
        try parallel for |context| index in .slices.count
        {
            if context.decoder.header.is444
            {
                try context.decodeSlice!{true}(context.decoder.slices[index])
            }
            else
            {
                try context.decodeSlice!{false}(context.decoder.slices[index])
            }
        }
    }
}

private impl PictureContext
{
    mtd const decodeSlice!{Is444: bool}(slice: SliceRange) fail
    {
        const LumaBlocks   = 4_u32
        const ChromaBlocks = Is444 ? 4_u32 : 2_u32

        let bytes      = .bytes[slice.start until slice.end]
        let headerSize = cast(u64, bytes[0] >> 3)
        let quantiser  = cast(u32, bytes[1])
        if headerSize < 6 or headerSize > bytes.count
        {
            fail InvalidFormatError{"ProRes slice header has an invalid size"}
        }

        if not quantiser or quantiser > 224
        {
            fail InvalidFormatError{"ProRes slice states a reserved quantiser"}
        }

        // A header that leaves the last size out gives the rest of the slice to that component.
        let scale     = quantiser > 128 ? (quantiser - 96) * 4 : quantiser
        let lumaEnd   = headerSize + Math.make16(bytes[2], bytes[3])
        let chromaEnd = lumaEnd + Math.make16(bytes[4], bytes[5])
        let colourEnd = headerSize >= 8 ? chromaEnd + Math.make16(bytes[6], bytes[7]) : bytes.count
        if chromaEnd > bytes.count or colourEnd > bytes.count
        {
            fail InvalidFormatError{"ProRes slice states more bytes than it holds"}
        }

        let scan  = ref .decoder.scan
        let frame = ref .decoder.frame
        try .decodePlane!{Is444, LumaBlocks, true}(slice, 0, bytes[headerSize until lumaEnd], scan.lumaWeights, scale)
        if lumaEnd == colourEnd
        {
            // Monochrome material may leave both chroma components out.
            .fillPlane(slice, 1, ChromaBlocks * 4, NeutralChroma << (frame.depth() - ShallowDepth))
            .fillPlane(slice, 2, ChromaBlocks * 4, NeutralChroma << (frame.depth() - ShallowDepth))
        }
        else
        {
            try .decodePlane!{Is444, ChromaBlocks, false}(slice, 1, bytes[lumaEnd until chromaEnd], scan.chromaWeights, scale)
            try .decodePlane!{Is444, ChromaBlocks, false}(slice, 2, bytes[chromaEnd until colourEnd], scan.chromaWeights, scale)
        }

        let stride = frame.strides[0]
        let start  = (.firstRow + cast(u64, slice.mbY) * 16 * .rowStep) * stride + cast(u64, slice.mbX) * 16
        let coded  = bytes[colourEnd until bytes.count]
        if not frame.alpha.isEmpty()
        {
            try readAlpha(coded, .decoder.header.alpha, frame.alpha.toSlice()[start until frame.alpha.count], stride * .rowStep, cast(u64, slice.mbCount) * 16)
        }
        else if not frame.deepAlpha.isEmpty()
        {
            try readAlpha(coded, .decoder.header.alpha, frame.deepAlpha.toSlice()[start until frame.deepAlpha.count], stride * .rowStep, cast(u64, slice.mbCount) * 16)
        }
    }

    // Returns the first sample of a slice whose macroblocks are `mbWidth` samples wide.
    mtd const planeAt(slice: SliceRange, plane: u64, mbWidth: u32)->[..] u16
    {
        let frame = ref .decoder.frame
        let row   = .firstRow + cast(u64, slice.mbY) * 16 * .rowStep
        let start = row * frame.strides[plane] + cast(u64, slice.mbX) * mbWidth
        return frame.planes[plane].toSlice()[start until frame.planes[plane].count]
    }

    // Decodes one colour component. `IsLuma` tells the order of the four blocks of a macroblock:
    // luma goes along the rows, chroma down the columns.
    mtd const decodePlane!{IsDeep: bool, BlocksPerMb: u32, IsLuma: bool}(slice: SliceRange, plane: u64, bytes: [..] const u8, weights: [..] const u32, scale: u32) fail
    {
        var blocks: [MaxSliceBlocks * 64] s16
        let blockCount = slice.mbCount * BlocksPerMb
        try readBlocks(bytes, blocks, blockCount, .decoder.scan.targets, weights, scale)

        let stride = .decoder.frame.strides[plane] * .rowStep
        let origin = .planeAt(slice, plane, BlocksPerMb * 4)
        for index in cast(u64, blockCount)
        {
            #static if IsLuma
            {
                let column = (index >> 2) * 2 + (index & 1)
                let row    = (index >> 1) & 1
            }
            else
            {
                let column = index >> 1
                let row    = index & 1
            }

            let at = row * 8 * stride + column * 8
            writeBlock!{IsDeep}(blocks[index * 64 until index * 64 + 64], origin[at until origin.count], stride)
        }
    }

    mtd const fillPlane(slice: SliceRange, plane: u64, mbWidth: u32, value: u16)
    {
        let stride = .decoder.frame.strides[plane] * .rowStep
        let origin = .planeAt(slice, plane, mbWidth)
        let level  = Simd.splat(value)
        for row in 16_u64
        {
            for column in cast(u64, slice.mbCount * mbWidth / 8)
            {
                Slice.storeAt(origin, row * stride + column * 8, level)
            }
        }
    }
}
