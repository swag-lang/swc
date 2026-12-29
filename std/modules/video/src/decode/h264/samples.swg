//! Format: H.264/AVC decoder component.
//! Role: This file picks the kernels of a picture by the type of its samples: bytes at eight bits, words above.
//
#global namespace H264
#global internal

using Core

// The `area` in which the intra prediction of a `width` by `height` block works: the block
// with the row above it and the column left of it.
#[Swag.Inline]
func intraArea!{T}(dst: [*] T, stride, width, height: u64)->[..] T => (dst - stride - 1)[0 until blockSpan(stride, width + 1, height + 1)]

// The 4x4 prediction of a plane given by address, for a picture of another format.
#[Swag.Inline]
func intraPredict4x4(mode: u32, dst: [*] u8, stride: u64, hasLeft, hasTop, hasTopLeft, hasTopRight: bool)
{
    intraPredict4x4(mode, intraArea(dst, stride, 4, 4), stride, hasLeft, hasTop, hasTopLeft, hasTopRight)
}

#[Swag.Inline]
func predict4x4!{T}(mode: u32, dst: [*] T, stride: u64, hasLeft, hasTop, hasTopLeft, hasTopRight: bool, bitDepth: u32)
{
    #static if T == u8
    {
        intraPredict4x4(mode, intraArea(dst, stride, 4, 4), stride, hasLeft, hasTop, hasTopLeft, hasTopRight)
    }
    else
    {
        predictDeep4x4(mode, intraArea(dst, stride, 4, 4), stride, hasLeft, hasTop, hasTopLeft, hasTopRight, bitDepth)
    }
}

#[Swag.Inline]
func predict8x8!{T}(mode: u32, dst: [*] T, stride: u64, hasLeft, hasTop, hasTopLeft, hasTopRight: bool, bitDepth: u32)
{
    #static if T == u8
    {
        intraPredict8x8(mode, intraArea(dst, stride, 8, 8), stride, hasLeft, hasTop, hasTopLeft, hasTopRight)
    }
    else
    {
        predictDeep8x8(mode, intraArea(dst, stride, 8, 8), stride, hasLeft, hasTop, hasTopLeft, hasTopRight, bitDepth)
    }
}

// Predicts an 8x8 block and adds the residual a CABAC slice coded for it.
#[Swag.Inline]
func reconstructIntra8x8!{T, C}(mode: u32, dst: [*] T, stride: u64, hasLeft, hasTop, hasTopLeft, hasTopRight: bool, count: u8, block: [*] C, bitDepth: u32)
{
    #static if T == u8
    {
        reconstructIntra8Cabac(mode, intraArea(dst, stride, 8, 8), stride, hasLeft, hasTop, hasTopLeft, hasTopRight, count, block[0 until 64])
    }
    else
    {
        predictDeep8x8(mode, intraArea(dst, stride, 8, 8), stride, hasLeft, hasTop, hasTopLeft, hasTopRight, bitDepth)
        addCountedBlock8x8!{T, C}(dst, stride, count, block, bitDepth)
    }
}

#[Swag.Inline]
func predict16x16!{T}(mode: u32, dst: [*] T, stride: u64, hasLeft, hasTop: bool, bitDepth: u32)
{
    #static if T == u8
    {
        intraPredict16x16(mode, intraArea(dst, stride, 16, 16), stride, hasLeft, hasTop)
    }
    else
    {
        predictDeep16x16(mode, intraArea(dst, stride, 16, 16), stride, hasLeft, hasTop, bitDepth)
    }
}

// Predicts one colour block of a subsampled picture, `Height` rows high.
#[Swag.Inline]
func predictChroma!{T, Height: u64}(mode: u32, dst: [*] T, stride: u64, hasLeft, hasTop: bool, bitDepth: u32)
{
    #static if T == u16
    {
        predictDeepChroma(mode, intraArea(dst, stride, 8, Height), stride, Height, hasLeft, hasTop, bitDepth)
    }
    else if Height == 16
    {
        intraPredictChroma422(mode, intraArea(dst, stride, 8, 16), stride, hasLeft, hasTop)
    }
    else
    {
        intraPredictChroma(mode, intraArea(dst, stride, 8, 8), stride, hasLeft, hasTop)
    }
}

// Adds a block whose only coefficient is its DC.
#[Swag.Inline]
func addFlat4x4!{T}(destination: [*] T, stride: u64, dc: s32, bitDepth: u32)
{
    #static if T == u8
    {
        addDc4x4(destination[0 until blockSpan(stride, 4, 4)], stride, dc)
    }
    else
    {
        addDeepDc(destination[0 until blockSpan(stride, 4, 4)], stride, 4, 4, dc, maximumSample!{T}(bitDepth))
    }
}

// Adds the four flat blocks of an 8x8 square.
#[Swag.Inline]
func addFlatQuad!{T}(destination: [*] T, stride: u64, dc0, dc1, dc2, dc3: s32, bitDepth: u32)
{
    #static if T == u8
    {
        addDc8x8Quad(destination[0 until blockSpan(stride, 8, 8)], stride, dc0, dc1, dc2, dc3)
    }
    else
    {
        let maximum = maximumSample!{T}(bitDepth)
        let square  = destination[0 until blockSpan(stride, 8, 8)]
        addDeepDc(square, stride, 4, 4, dc0, maximum)
        addDeepDc(square[4 until], stride, 4, 4, dc1, maximum)
        addDeepDc(square[4 * stride until], stride, 4, 4, dc2, maximum)
        addDeepDc(square[4 * stride + 4 until], stride, 4, 4, dc3, maximum)
    }
}

#[Swag.Inline]
func addBlock4x4!{T, C}(destination: [*] T, stride: u64, block: [*] C, bitDepth: u32)
{
    #static if T == u8
    {
        addIdct4x4(destination[0 until blockSpan(stride, 4, 4)], stride, block[0 until 16])
    }
    else
    {
        addDeepIdct4x4(destination[0 until blockSpan(stride, 4, 4)], stride, block[0 until 16], maximumSample!{T}(bitDepth))
    }
}

#[Swag.Inline]
func addBlock8x8!{T, C}(destination: [*] T, stride: u64, block: [*] C, bitDepth: u32)
{
    #static if T == u8
    {
        addIdct8x8(destination[0 until blockSpan(stride, 8, 8)], stride, block[0 until 64])
    }
    else
    {
        addDeepIdct8x8(destination[0 until blockSpan(stride, 8, 8)], stride, block[0 until 64], maximumSample!{T}(bitDepth))
    }
}

// Adds a block of a CABAC slice, whose nonzero count covers all of its transform.
#[Swag.Inline]
func addCountedBlock8x8!{T, C}(destination: [*] T, stride: u64, count: u8, block: [*] C, bitDepth: u32)
{
    #static if T == u8
    {
        addCabacResidual8x8(destination[0 until blockSpan(stride, 8, 8)], stride, count, block[0 until 64])
    }
    else
    {
        if count == 1 and block[0] != 0
        {
            addDeepDc(destination[0 until blockSpan(stride, 8, 8)], stride, 8, 8, block[0], maximumSample!{T}(bitDepth))
        }
        else if count != 0
        {
            addDeepIdct8x8(destination[0 until blockSpan(stride, 8, 8)], stride, block[0 until 64], maximumSample!{T}(bitDepth))
        }
    }
}

#[Swag.Inline]
func transformDc4x4!{C}(block: [*] C)
{
    #static if C == s16
    {
        hadamard4x4(block[0 until 16])
    }
    else
    {
        hadamardDeep4x4(block[0 until 16])
    }
}

#[Swag.Inline]
func predictLuma!{T}(dst: [*] T, dstStride: u64, reference: *Frame, plane: u32, x, y, fracX, fracY, width, height: s32)
{
    #static if T == u8
    {
        mcLuma(dst[0 until blockSpan(dstStride, cast(u64, width), cast(u64, height))], dstStride, reference, plane, x, y, fracX, fracY, width, height)
    }
    else
    {
        compensateDeepLuma(dst[0 until blockSpan(dstStride, cast(u64, width), cast(u64, height))], dstStride, reference, plane, x, y, fracX, fracY, width, height)
    }
}

#[Swag.Inline]
func predictChromaPlane!{T}(dst: [*] T, dstStride: u64, reference: *Frame, plane: u32, x, y, fracX, fracY, width, height: s32)
{
    #static if T == u8
    {
        mcChromaPlane(dst[0 until blockSpan(dstStride, cast(u64, width), cast(u64, height))], dstStride, reference, plane, x, y, fracX, fracY, width, height)
    }
    else
    {
        compensateDeepChroma(dst[0 until blockSpan(dstStride, cast(u64, width), cast(u64, height))], dstStride, reference, plane, x, y, fracX, fracY, width, height)
    }
}

#[Swag.Inline]
func predictChromaPair!{T}(dstB, dstR: [*] T, dstStride: u64, reference: *Frame, x, y, fracX, fracY, width, height: s32)
{
    #static if T == u8
    {
        mcChromaPair(dstB[0 until blockSpan(dstStride, cast(u64, width), cast(u64, height))], dstR[0 until blockSpan(dstStride, cast(u64, width), cast(u64, height))], dstStride, reference, x, y, fracX, fracY, width, height)
    }
    else
    {
        compensateDeepChroma(dstB[0 until blockSpan(dstStride, cast(u64, width), cast(u64, height))], dstStride, reference, 0, x, y, fracX, fracY, width, height)
        compensateDeepChroma(dstR[0 until blockSpan(dstStride, cast(u64, width), cast(u64, height))], dstStride, reference, 1, x, y, fracX, fracY, width, height)
    }
}

// Applies one explicit weight, with the offset the slice states for eight bits.
#[Swag.Inline]
func weightOne!{T}(dst: [*] T, dstStride: u64, src: [*] T, srcStride: u64, width, height: s32, logDenom, weight, offset: s32, bitDepth: u32)
{
    #static if T == u8
    {
        weightUni(dst[0 until blockSpan(dstStride, cast(u64, width), cast(u64, height))], dstStride, src[0 until blockSpan(srcStride, 16, cast(u64, height))], srcStride, width, height, logDenom, weight, offset)
    }
    else
    {
        Swag.assert(srcStride == 16)
        weightDeepUni(dst[0 until blockSpan(dstStride, cast(u64, width), cast(u64, height))], dstStride, src[0 until blockSpan(16, 16, cast(u64, height))], width, height, logDenom, weight, offset, bitDepth)
    }
}

#[Swag.Inline]
func weightPair!{T}(dst: [*] T, dstStride: u64, src0, src1: [*] T, srcStride: u64, width, height: s32, logDenom, weight0, weight1, offset0, offset1: s32, bitDepth: u32)
{
    #static if T == u8
    {
        weightBi(dst[0 until blockSpan(dstStride, cast(u64, width), cast(u64, height))], dstStride, src0[0 until blockSpan(srcStride, 16, cast(u64, height))], src1[0 until blockSpan(srcStride, 16, cast(u64, height))], srcStride, width, height, logDenom, weight0, weight1, offset0, offset1)
    }
    else
    {
        Swag.assert(srcStride == 16)
        weightDeepBi(dst[0 until blockSpan(dstStride, cast(u64, width), cast(u64, height))], dstStride, src0[0 until blockSpan(16, 16, cast(u64, height))], src1[0 until blockSpan(16, 16, cast(u64, height))], width, height, logDenom, weight0, weight1, offset0, offset1, bitDepth)
    }
}

#[Swag.Inline]
func averagePair!{T}(dst: [*] T, dstStride: u64, a: [*] T, aStride: u64, b: [*] T, bStride: u64, width, height: s32)
{
    #static if T == u8
    {
        averagePlanes(dst[0 until blockSpan(dstStride, cast(u64, width), cast(u64, height))], dstStride, a[0 until blockSpan(aStride, cast(u64, width), cast(u64, height))], aStride, b[0 until blockSpan(bStride, cast(u64, width), cast(u64, height))], bStride, width, height)
    }
    else
    {
        averageDeep(dst[0 until blockSpan(dstStride, cast(u64, width), cast(u64, height))], dstStride, a[0 until blockSpan(aStride, cast(u64, width), cast(u64, height))], aStride, b[0 until blockSpan(bStride, cast(u64, width), cast(u64, height))], bStride, width, height)
    }
}

// The samples that the filter of a deep luma edge reads; `pix` is the first sample past the edge.
#[Swag.Inline]
func deepLumaEdge!{Vertical: bool}(pix: [*] u16, stride: u64)->[..] u16
{
    #static if Vertical
    {
        return (pix - 4)[0 until blockSpan(stride, 8, 16)]
    }
    else
    {
        return (pix - 4 * stride)[0 until blockSpan(stride, 16, 8)]
    }
}

// The same for a subsampled colour edge of `Lines` lines. A vertical one loads eight samples a line.
#[Swag.Inline]
func deepChromaEdge!{Vertical: bool, Lines: u64}(pix: [*] u16, stride: u64)->[..] u16
{
    #static if Vertical
    {
        return (pix - 2)[0 until blockSpan(stride, 8, Lines)]
    }
    else
    {
        return (pix - 2 * stride)[0 until blockSpan(stride, Lines, 4)]
    }
}
