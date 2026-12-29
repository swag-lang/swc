#global #[Swag.StrictSafety]
//! Format: H.264/AVC decoder component.
//! Role: This file picks the kernels of a picture by the type of its samples: bytes at eight bits, words above.
//
// A prediction from neighbors takes its block as an `area`, which `intra.swg` describes; every other
// kernel takes slices that start at the first sample of their block.
//
#global namespace H264
#global internal

using Core

#[Swag.Inline]
func predict4x4!{T}(mode: u32, area: [..] T, stride: u64, hasLeft, hasTop, hasTopLeft, hasTopRight: bool, bitDepth: u32)
{
    #static if T == u8
    {
        intraPredict4x4(mode, area, stride, hasLeft, hasTop, hasTopLeft, hasTopRight)
    }
    else
    {
        predictDeep4x4(mode, area, stride, hasLeft, hasTop, hasTopLeft, hasTopRight, bitDepth)
    }
}

#[Swag.Inline]
func predict8x8!{T}(mode: u32, area: [..] T, stride: u64, hasLeft, hasTop, hasTopLeft, hasTopRight: bool, bitDepth: u32)
{
    #static if T == u8
    {
        intraPredict8x8(mode, area, stride, hasLeft, hasTop, hasTopLeft, hasTopRight)
    }
    else
    {
        predictDeep8x8(mode, area, stride, hasLeft, hasTop, hasTopLeft, hasTopRight, bitDepth)
    }
}

// Predicts an 8x8 block and adds the residual a CABAC slice coded for it.
#[Swag.Inline]
func reconstructIntra8x8!{T, C}(mode: u32, area: [..] T, stride: u64, hasLeft, hasTop, hasTopLeft, hasTopRight: bool, count: u8, block: [..] C, bitDepth: u32)
{
    #static if T == u8
    {
        reconstructIntra8Cabac(mode, area, stride, hasLeft, hasTop, hasTopLeft, hasTopRight, count, block)
    }
    else
    {
        predictDeep8x8(mode, area, stride, hasLeft, hasTop, hasTopLeft, hasTopRight, bitDepth)
        addCountedBlock8x8!{T, C}(area[stride + 1 until], stride, count, block, bitDepth)
    }
}

#[Swag.Inline]
func predict16x16!{T}(mode: u32, area: [..] T, stride: u64, hasLeft, hasTop: bool, bitDepth: u32)
{
    #static if T == u8
    {
        intraPredict16x16(mode, area, stride, hasLeft, hasTop)
    }
    else
    {
        predictDeep16x16(mode, area, stride, hasLeft, hasTop, bitDepth)
    }
}

// Predicts one colour block of a subsampled picture, `Height` rows high.
#[Swag.Inline]
func predictChroma!{T, Height: u64}(mode: u32, area: [..] T, stride: u64, hasLeft, hasTop: bool, bitDepth: u32)
{
    #static if T == u16
    {
        predictDeepChroma(mode, area, stride, Height, hasLeft, hasTop, bitDepth)
    }
    else if Height == 16
    {
        intraPredictChroma422(mode, area, stride, hasLeft, hasTop)
    }
    else
    {
        intraPredictChroma(mode, area, stride, hasLeft, hasTop)
    }
}

// Adds a block whose only coefficient is its DC.
#[Swag.Inline]
func addFlat4x4!{T}(destination: [..] T, stride: u64, dc: s32, bitDepth: u32)
{
    #static if T == u8
    {
        addDc4x4(destination, stride, dc)
    }
    else
    {
        addDeepDc(destination, stride, 4, 4, dc, maximumSample!{T}(bitDepth))
    }
}

// Adds the four flat blocks of an 8x8 square.
#[Swag.Inline]
func addFlatQuad!{T}(destination: [..] T, stride: u64, dc0, dc1, dc2, dc3: s32, bitDepth: u32)
{
    #static if T == u8
    {
        addDc8x8Quad(destination, stride, dc0, dc1, dc2, dc3)
    }
    else
    {
        let maximum = maximumSample!{T}(bitDepth)
        addDeepDc(destination, stride, 4, 4, dc0, maximum)
        addDeepDc(destination[4 until], stride, 4, 4, dc1, maximum)
        addDeepDc(destination[4 * stride until], stride, 4, 4, dc2, maximum)
        addDeepDc(destination[4 * stride + 4 until], stride, 4, 4, dc3, maximum)
    }
}

#[Swag.Inline]
func addBlock4x4!{T, C}(destination: [..] T, stride: u64, block: [..] C, bitDepth: u32)
{
    #static if T == u8
    {
        addIdct4x4(destination, stride, block)
    }
    else
    {
        addDeepIdct4x4(destination, stride, block, maximumSample!{T}(bitDepth))
    }
}

#[Swag.Inline]
func addBlock8x8!{T, C}(destination: [..] T, stride: u64, block: [..] C, bitDepth: u32)
{
    #static if T == u8
    {
        addIdct8x8(destination, stride, block)
    }
    else
    {
        addDeepIdct8x8(destination, stride, block, maximumSample!{T}(bitDepth))
    }
}

// Adds a block of a CABAC slice, whose nonzero count covers all of its transform.
#[Swag.Inline]
func addCountedBlock8x8!{T, C}(destination: [..] T, stride: u64, count: u8, block: [..] C, bitDepth: u32)
{
    #static if T == u8
    {
        addCabacResidual8x8(destination, stride, count, block)
    }
    else
    {
        if count == 1 and block[0] != 0
        {
            addDeepDc(destination, stride, 8, 8, block[0], maximumSample!{T}(bitDepth))
        }
        else if count != 0
        {
            addDeepIdct8x8(destination, stride, block, maximumSample!{T}(bitDepth))
        }
    }
}

#[Swag.Inline]
func transformDc4x4!{C}(block: [..] C)
{
    #static if C == s16
    {
        hadamard4x4(block)
    }
    else
    {
        hadamardDeep4x4(block)
    }
}

#[Swag.Inline]
func predictLuma!{T}(dst: [..] T, dstStride: u64, reference: *Frame, plane: u32, x, y, fracX, fracY, width, height: s32)
{
    #static if T == u8
    {
        mcLuma(dst, dstStride, reference, plane, x, y, fracX, fracY, width, height)
    }
    else
    {
        compensateDeepLuma(dst, dstStride, reference, plane, x, y, fracX, fracY, width, height)
    }
}

#[Swag.Inline]
func predictChromaPlane!{T}(dst: [..] T, dstStride: u64, reference: *Frame, plane: u32, x, y, fracX, fracY, width, height: s32)
{
    #static if T == u8
    {
        mcChromaPlane(dst, dstStride, reference, plane, x, y, fracX, fracY, width, height)
    }
    else
    {
        compensateDeepChroma(dst, dstStride, reference, plane, x, y, fracX, fracY, width, height)
    }
}

#[Swag.Inline]
func predictChromaPair!{T}(dstB, dstR: [..] T, dstStride: u64, reference: *Frame, x, y, fracX, fracY, width, height: s32)
{
    #static if T == u8
    {
        mcChromaPair(dstB, dstR, dstStride, reference, x, y, fracX, fracY, width, height)
    }
    else
    {
        compensateDeepChroma(dstB, dstStride, reference, 0, x, y, fracX, fracY, width, height)
        compensateDeepChroma(dstR, dstStride, reference, 1, x, y, fracX, fracY, width, height)
    }
}

// Applies one explicit weight, with the offset the slice states for eight bits.
#[Swag.Inline]
func weightOne!{T}(dst: [..] T, dstStride: u64, src: [..] const T, srcStride: u64, width, height: s32, logDenom, weight, offset: s32, bitDepth: u32)
{
    #static if T == u8
    {
        weightUni(dst, dstStride, src, srcStride, width, height, logDenom, weight, offset)
    }
    else
    {
        Swag.assert(srcStride == 16)
        weightDeepUni(dst, dstStride, src, width, height, logDenom, weight, offset, bitDepth)
    }
}

#[Swag.Inline]
func weightPair!{T}(dst: [..] T, dstStride: u64, src0, src1: [..] const T, srcStride: u64, width, height: s32, logDenom, weight0, weight1, offset0, offset1: s32, bitDepth: u32)
{
    #static if T == u8
    {
        weightBi(dst, dstStride, src0, src1, srcStride, width, height, logDenom, weight0, weight1, offset0, offset1)
    }
    else
    {
        Swag.assert(srcStride == 16)
        weightDeepBi(dst, dstStride, src0, src1, width, height, logDenom, weight0, weight1, offset0, offset1, bitDepth)
    }
}

#[Swag.Inline]
func averagePair!{T}(dst: [..] T, dstStride: u64, a: [..] const T, aStride: u64, b: [..] const T, bStride: u64, width, height: s32)
{
    #static if T == u8
    {
        averagePlanes(dst, dstStride, a, aStride, b, bStride, width, height)
    }
    else
    {
        averageDeep(dst, dstStride, a, aStride, b, bStride, width, height)
    }
}
