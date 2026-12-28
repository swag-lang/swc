#global internal

using Core

private struct HdrDisplayCase
{
    width, height: s32
    depth, chromaDepth, alphaDepth: u32
    shift: s32
    tallChroma, studio: bool
    matrix: YuvMatrix
    cicp: u32
}

private func hdrDisplayTestSamples(values: *Array!{u16}, count: u64, depth, seed: u32)
    where ends values
{
    values.resize(count)
    var state = seed
    for at in count
    {
        state = (state * #wrap 1664525) + #wrap 1013904223
        let peak = (1_u32 << depth) - 1
        let code = at % 23 == 0 ? 0_u32 : at % 19 == 0 ? peak : at % 17 == 0 ? 65535_u32 : (state >> 16) & peak
        values[at] = cast(u16, code)
    }
}

internal func assertHdrDisplayImage(reference, actual: *const Image)
{
    Swag.require(actual.width == reference.width and actual.height == reference.height)
    Swag.require(actual.pixelFormat == reference.pixelFormat and actual.alphaMode == reference.alphaMode)
    Swag.require(actual.byteCount == reference.byteCount)
    for at in reference.byteCount
    {
        let alpha = reference.pixelFormat == .RGBA8 and at % 4 == 3
        let actualByte = cast(s32, actual.pixels[at])
        let nativeByte = cast(s32, reference.pixels[at])
        Swag.require(Math.abs(actualByte - nativeByte) <= (alpha ? 0 : 1),
                     Format.toString("HDR display byte % differs: % vs %", at, actualByte, nativeByte))
    }
}

func verifyHdrDisplayDevice(gpu: Gpu.IDevice, hardware: maybe *Gpu.VulkanDevice = null) fail
{
    let cases: [7] HdrDisplayCase = [
        {1, 1, 8, 8, 0, 0, false, false, .Identity, 1},
        {2, 1, 16, 16, 0, 0, false, true, .Identity, 9},
        {3, 1, 10, 12, 0, 1, false, true, .Bt2020, 9},
        {3, 5, 12, 10, 10, 1, true, false, .Bt709, 11},
        {5, 19, 8, 16, 8, 1, false, true, .Bt601, 6},
        {11, 35, 16, 12, 16, 0, false, true, .Identity, 12},
        {129, 129, 10, 10, 0, 1, false, true, .Bt2020, 9},
    ]
    var native, display: HdrDisplay
    for sample in cases
    {
        let chromaWidth = sample.shift == 0 ? sample.width : (sample.width + 1) / 2
        let chromaHeight = sample.shift == 0 or sample.tallChroma ? sample.height : (sample.height + 1) / 2
        let lumaStride = cast(u64, sample.width) + 5
        let chromaStride = cast(u64, chromaWidth) + 3
        let alphaStride = cast(u64, sample.width) + 7
        var luma, cb, cr, alpha: Array!{u16}
        hdrDisplayTestSamples(ref luma, lumaStride * cast(u64, sample.height), sample.depth, 31)
        hdrDisplayTestSamples(ref cb, chromaStride * cast(u64, chromaHeight), sample.chromaDepth, 65)
        hdrDisplayTestSamples(ref cr, chromaStride * cast(u64, chromaHeight), sample.chromaDepth, 255)
        if sample.alphaDepth
        {
            hdrDisplayTestSamples(ref alpha, alphaStride * cast(u64, sample.height), sample.alphaDepth, 1237)
        }
        let primaries = try ColorPrimaries.fromCicp(sample.cicp)
        for transfer in [HdrTransfer.Pq, .Hlg]
        {
            let frame = HdrPlanarView{luma: luma.toSlice(), chromaB: cb.toSlice(), chromaR: cr.toSlice(),
                                      lumaStride: lumaStride, chromaStride: chromaStride, width: sample.width, height: sample.height,
                                      bitDepth: sample.depth, chromaBitDepth: sample.chromaDepth, chromaShift: sample.shift,
                                      fullHeightChroma: sample.tallChroma, matrix: sample.matrix, studioRange: sample.studio,
                                      transfer: transfer, primaries: primaries, alpha: sample.alphaDepth != 0 ? alpha.toSlice() : null,
                                      alphaStride: alphaStride, alphaBitDepth: sample.alphaDepth}
            var reference: Image
            try native.convertToImage(ref frame, ref reference)
            var image = Image.create(frame.width, frame.height, reference.pixelFormat)
            image.setColorEncoding(.Srgb)
            image.metadata.add({tag: "HDR display", signature: 37})
            let previousStorage = cast(u64, image.pixels.storage())
            var replacement: Image
            if let device = hardware
            {
                let placed = try display.convertToImage(ref frame, ref image, .Gpu, device)
                let replaced = try display.convertToImage(ref frame, ref replacement, .Gpu, device)
                Swag.require(placed == .Gpu and replaced == .Gpu)
            }
            else
            {
                try display.convertDisplayImageGpu(ref frame, ref image, gpu)
                try display.convertDisplayImageGpu(ref frame, ref replacement, gpu)
            }
            Swag.require(cast(u64, image.pixels.storage()) == previousStorage)
            Swag.require(image.metadata[0].signature == 37 and image.colorEncoding == .Srgb)
            Swag.require(replacement.colorEncoding == reference.colorEncoding)
            assertHdrDisplayImage(ref reference, ref image)
            assertHdrDisplayImage(ref reference, ref replacement)
            if frame.width == 129 and transfer == .Hlg
            {
                // In a contracting release build this previously differed by one byte.
                Swag.require(image.pixels[29225] == 33 and reference.pixels[29225] >= 32 and reference.pixels[29225] <= 33)
            }
        }
    }
}

func hdrDisplayTestFrame(samples: [..] const u16)->HdrPlanarView fail
    where result from samples
{
    return {luma: samples, chromaB: samples, chromaR: samples, lumaStride: 3, chromaStride: 3,
            width: 3, height: 3, chromaShift: 0, matrix: .Identity, transfer: .Hlg, primaries: try ColorPrimaries.fromCicp(9)}
}
