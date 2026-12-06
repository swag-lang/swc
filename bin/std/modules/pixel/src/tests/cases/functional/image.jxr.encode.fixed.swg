#global if #command == Swag.CompilerCommand.Test

using Swag, Core

#test
{
    const Source: [12]f32 = [-190, 0.25, 4.5, 1, -3.25, 0.75, 0.125, 0.5, 3.125, -0.125, 63.2513, 0]
    var image = Image.create(19, 17, .RGBAF32)
    let input = cast([*]f32, image.pixels.storage())
    for i in image.byteCount / 4
    {
        input[i] = Source[i % Source.count]
    }

    for precision in [Jxr.FixedPoint.Fixed16, .Fixed32]
    {
        let word  = precision == .Fixed16
        let limit = word ? 32768_f64 : 2097152_f64
        let scale = word ? 8192_f64 : 16384_f64
        for joined in [false, true]
        {
            let file      = expect image.encodeToBytes("fixed.jxr", Jxr.EncodeOptions{fixedPoint: precision, overlap: 2, frequency: true, interleavedAlpha: joined})
            let container = expect Jxr.readContainer(file.toSlice())
            let stream    = expect Jxr.readStreamHeader(container.data)
            Swag.require(container.depth == (word ? Jxr.ComponentDepth.SignedWord : Jxr.ComponentDepth.SignedDword))
            Swag.require(stream.primary.sampleShift == (word ? 0_u8 : 10_u8))
            let decoded = expect Image.decode("fixed.jxr", file.toSlice())
            Swag.require(decoded.width == image.width and
                         decoded.height == image.height and
                         decoded.pixelFormat == .RGBAF32)
            let output = cast([*] const f32, decoded.pixels.storage())
            for i in image.byteCount / 4
            {
                let expected = Math.round(Math.clamp(cast(f64, input[i]) * scale, -limit, limit - 1)) / scale
                Swag.require(output[i] == cast(f32, expected))
            }
        }
    }
}
