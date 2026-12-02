//! Format: Kodak Photo CD decoder.
//! Supported: The standard 768x512 Image Pac Base image, all rotations, and PhotoYCC color.
//! Role: Reconstructs interleaved luma and chroma directly into a packed RGB image.
//
#global namespace Pcd

using Swag, Core, Core.Errors

internal struct Decoder {}

private const SectorBytes  = 2048_u64
private const HeaderBytes  = 3 * SectorBytes
private const BaseOffset   = 96 * SectorBytes
private const BaseWidth    = 768_u64
private const BaseHeight   = 512_u64
private const BaseBytes    = BaseWidth * BaseHeight * 3 / 2
private const Attributes   = 0x0E02
private const Interleave   = 0x0E09

private struct TargetRow
{
    pixels: [*] u8
    step: s64
}

private const TransferBits = 19
private const TransferBias = 1400
private const TransferScale = 1 << TransferBits
private const TransferEntries = 4096
private const TransferMaximum = 1388

private func contribution(coefficient: f64, zero: s32, luma: bool)->[256] s32
{
    // PhotoYCC stores a wider signal range than nominal 709 white, with chroma offsets of 156 and 137.
    let scale = coefficient * (1024.0_f64 / 255.0) * TransferScale
    let bias  = luma ? TransferBias * TransferScale + TransferScale / 2 : 0
    var result: #returntype
    for i in 256
    {
        result[i] = cast(s32, Math.round(scale * (cast(s32, i) - zero))) + bias
    }

    return result
}

private func createTransfer()->[TransferEntries] u8
{
    var result: #returntype
    for i in TransferEntries
    {
        let signal = Math.clamp(cast(s32, i) - TransferBias, 0, TransferMaximum)
        result[i] = cast(u8, (signal * 255 + TransferMaximum / 2) / TransferMaximum)
    }

    return result
}

private const Luma    = #run contribution(1.3584000, 0, true)
private const RedCr   = #run contribution(1.8215000, 137, false)
private const GreenCb = #run contribution(-0.4302726, 156, false)
private const GreenCr = #run contribution(-0.9271435, 137, false)
private const BlueCb  = #run contribution(2.2179000, 156, false)
private const Transfer = #run createTransfer()

#[Swag.Inline]
private func writePixel(out: [*] u8, y, cb, cr: u32)
{
    let luma = Luma[y]
    out[0] = Transfer[(luma + RedCr[cr]) >> TransferBits]
    out[1] = Transfer[(luma + GreenCb[cb] + GreenCr[cr]) >> TransferBits]
    out[2] = Transfer[(luma + BlueCb[cb]) >> TransferBits]
}

private func targetRow(output: [*] u8, y, width, height: u64, rotation: u32)->TargetRow
{
    // Image storage starts at the bottom, so rotation writing can begin in any corner.
    switch rotation
    {
    case 1:  return {output + y * 3, cast(s64, height * 3)}
    case 2:  return {output + (y * width + width - 1) * 3, -3}
    case 3:  return {output + ((width - 1) * height + height - 1 - y) * 3, -cast(s64, height * 3)}
    default: return {output + (height - 1 - y) * width * 3, 3}
    }
}

private func decodeBase(source: const [*] u8, width, height: u64, output: [*] u8, rotation: u32)
{
    let chromaWidth  = width / 2
    let chromaHeight = height / 2
    let groupStride  = width * 3
    for group in chromaHeight
    {
        let current = source + group * groupStride
        let next    = current + (group + 1 < chromaHeight ? groupStride : 0)
        let y0      = current
        let y1      = current + width
        let cb0     = current + width * 2
        let cr0     = cb0 + chromaWidth
        let cb1     = next + width * 2
        let cr1     = cb1 + chromaWidth
        let top     = targetRow(output, group * 2, width, height, rotation)
        let bottom  = targetRow(output, group * 2 + 1, width, height, rotation)
        var dstTop  = top.pixels
        var dstBottom = bottom.pixels
        for x in chromaWidth
        {
            let right = Math.min(x + 1, chromaWidth - 1)
            let cb    = cast(u32, cb0[x])
            let cr    = cast(u32, cr0[x])
            let cbR   = cast(u32, cb0[right])
            let crR   = cast(u32, cr0[right])
            let cbD   = cast(u32, cb1[x])
            let crD   = cast(u32, cr1[x])
            let cbDR  = cast(u32, cb1[right])
            let crDR  = cast(u32, cr1[right])
            let px    = x * 2

            // Chroma samples coincide with even column/row pixels. The odd rows and columns
            // interpolate the available neighbors with one rounding, clamping at the far edges.
            writePixel(dstTop, y0[px], cb, cr)
            writePixel(dstTop + top.step, y0[px + 1], (cb + cbR + 1) >> 1, (cr + crR + 1) >> 1)
            writePixel(dstBottom, y1[px], (cb + cbD + 1) >> 1, (cr + crD + 1) >> 1)
            writePixel(dstBottom + bottom.step, y1[px + 1], (cb + cbR + cbD + cbDR + 2) >> 2, (cr + crR + crD + crDR + 2) >> 2)
            if right != x
            {
                dstTop    += top.step * 2
                dstBottom += bottom.step * 2
            }
        }
    }
}

internal impl IImageDecoder for Decoder
{
    mtd impl format()->ImageFormat => {"Kodak Photo CD", ".pcd"}

    mtd impl decode(buffer: const [..] u8, options: DecodeOptions)->Image fail
    {
        if buffer.count < HeaderBytes
        {
            fail InvalidFormatError{"Photo CD header is truncated"}
        }

        if cast(string, buffer[until 7]) == "PCD_OPA"
        {
            fail UnsupportedFormatError{"Photo CD overview albums are not Image Pac files"}
        }

        if cast(string, buffer[SectorBytes until SectorBytes + 7]) != "PCD_IPI"
        {
            fail InvalidFormatError{"Photo CD Image Pac signature is invalid"}
        }

        if buffer[Interleave] > 1
        {
            fail UnsupportedFormatError{"Photo CD contains interleaved audio"}
        }

        let rotation = cast(u32, buffer[Attributes] & 3)
        let width  = cast(s32, (rotation & 1 ? BaseHeight : BaseWidth))
        let height = cast(s32, (rotation & 1 ? BaseWidth : BaseHeight))
        try options.checkImage(width, height, .RGB8)
        if not options.decodePixels
        {
            return Image.describe(width, height, .RGB8)
        }

        if buffer.count < BaseOffset + BaseBytes
        {
            fail InvalidFormatError{"Photo CD Base image is truncated"}
        }

        var image = Image.create(width, height, .RGB8)
        decodeBase(buffer.buffer + BaseOffset, BaseWidth, BaseHeight, image.pixels.storage(), rotation)
        return #move image
    }
}
