#global if #command == Swag.CompilerCommand.Test

using Swag, Core

#test
{
    for format in [PixelFormat.RGBA8, .RGBA16, .RGBAF32]
    {
        var image = Image.create(19, 17, format)
        for pixel in image.byteCount / image.bytesPerPixel
        {
            let at = pixel * 4
            switch format
            {
            case .RGBA8:
                image.pixels[at + 0] = cast(u8, pixel & 63)
                image.pixels[at + 1] = 27
                image.pixels[at + 2] = 47
                image.pixels[at + 3] = 127

            case .RGBA16:
                let pixels = cast([*]u16, image.pixels.storage())
                pixels[at + 0] = cast(u16, (pixel * 173) & 8191)
                pixels[at + 1] = 147
                pixels[at + 2] = 347
                pixels[at + 3] = 32768

            default:
                let pixels = cast([*]f32, image.pixels.storage())
                pixels[at + 0] = cast(f32, pixel & 63) / 256
                pixels[at + 1] = 0.125
                pixels[at + 2] = 0.0625
                pixels[at + 3] = 0.5
            }
        }

        let associated = image.convertedAlphaTo(.Premultiplied)
        for interleaved in [false, true]
        {
            let bytes     = expect image.encodeToBytes("associated.jxr", Jxr.EncodeOptions{interleavedAlpha: interleaved, associatedAlpha: true})
            let container = expect Jxr.readContainer(bytes.toSlice())
            let stream    = expect Jxr.readStreamHeader(container.data)
            Swag.require(container.premultiplied and stream.premultiplied == interleaved)
            if not interleaved
            {
                let alpha = expect Jxr.readStreamHeader(container.alpha)
                Swag.require(alpha.premultiplied)
            }

            let decoded = expect Image.decode("associated.jxr", bytes.toSlice())
            Swag.require(decoded.alphaMode == .Premultiplied and decoded.pixelFormat == image.pixelFormat)
            Swag.require(Slice.equals(decoded.pixels.toSlice(), associated.pixels.toSlice()))
        }
    }

    var half   = Image.create(17, 7, .RGBAF16, alphaMode: .Premultiplied)
    let target = cast([*]u16, half.pixels.storage())
    const Samples: [4]u16 = [0x3400, 0x3000, 0x2C00, 0x3800]
    for i in half.byteCount / 2
    {
        target[i] = Samples[i & 3]
    }

    let straight    = half.convertedAlphaTo(.Straight)
    let packed      = expect half.encodeToBytes("half-opacity.jxr")
    let decodedHalf = expect Image.decode("half-opacity.jxr", packed.toSlice())
    Swag.require(decodedHalf.alphaMode == .Straight and decodedHalf.pixelFormat == half.pixelFormat)
    Swag.require(Slice.equals(decodedHalf.pixels.toSlice(), straight.pixels.toSlice()))
}
