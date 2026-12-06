#global if #command == Swag.CompilerCommand.Test
#global private

using Swag, Core, Pixel

#test
{
    Heif.registerImageDecoder()
    var y:    [16 * 10] u8
    var b, r: [16 * 10] u8
    for i in y.count
    {
        y[i] = cast(u8, (17 * i + 19) & 255)
        b[i] = cast(u8, 92 + ((13 * i) % 70))
        r[i] = cast(u8, 86 + ((11 * i) % 81))
    }

    const Layouts = [{shift: 0_s32, fullHeight: true, matrix: YuvMatrix.Bt601, studio: false},
                     {shift: 1_s32, fullHeight: true, matrix: YuvMatrix.Bt709, studio: true},
                     {shift: 1_s32, fullHeight: false, matrix: YuvMatrix.Bt2020, studio: true}]
    for layout in Layouts
    {
        let planes = YuvPlanarView{luma: y.buffer, chromaB: b.buffer, chromaR: r.buffer,
                                   width: 14, height: 10, chromaShift: layout.shift,
                                   lumaStride: 16, chromaStride: layout.shift ? 8 : 16,
                                   fullHeightChroma: layout.fullHeight, matrix: layout.matrix, studioRange: layout.studio}
        var expected: Image
        planes.convertToRgb(ref expected)
        const Modes = [Heif.UncompressedCompressionMode.None, .Deflate, .Zlib]
        for mode in Modes
        {
            let encoded = expect Heif.encodeUncompressedYuv(ref planes, {compression: mode})
            let data    = encoded.toArray()
            let decoded = expect Image.decode("encoded.heif", data.toSlice())
            Swag.require(decoded.width == 14 and decoded.height == 10 and decoded.pixelFormat == .RGB8)
            Swag.require(Memory.compare(decoded.pixels.storage(), expected.pixels.storage(), decoded.byteCount) == 0)
        }
    }
}
