#global if #command == Swag.CompilerCommand.Test

using Swag, Core

#test
{
    const Source:   [15]f32 = [0, 0, 0, 0.5, 1, 0.125, 1536, 256, 1, 0.0029296875, 0.001953125, 0.0009765625, -1, 0, 4]
    const Expected: [15]f32 = [0, 0, 0, 0.5, 1, 0.125, 1536, 256, 0, 0.0029296875, 0.001953125, 0.0009765625, 0, 0, 4]
    var image = Image.create(19, 17, .RGBF32)
    let input = cast([*]f32, image.pixels.storage())
    for i in image.byteCount / 4
    {
        input[i] = Source[i % Source.count]
    }

    let file      = expect image.encodeToBytes("shared-exponent.jxr", Jxr.EncodeOptions{packing: .Rgbe, overlap: 2, frequency: true})
    let container = expect Jxr.readContainer(file.toSlice())
    let stream    = expect Jxr.readStreamHeader(container.data)
    Swag.require(container.depth == .Rgbe and stream.outputModel == 8 and stream.depth == .Byte)
    let decoded = expect Image.decode("shared-exponent.jxr", file.toSlice())
    Swag.require(decoded.width == image.width and
                 decoded.height == image.height and
                 decoded.pixelFormat == .RGBF32)
    let output = cast([*] const f32, decoded.pixels.storage())
    for i in image.byteCount / 4
    {
        Swag.require(output[i] == Expected[i % Expected.count])
    }
}
