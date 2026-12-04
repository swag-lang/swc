#global if #command == Swag.CompilerCommand.Test

using Swag, Core

#test
{
    const Width  = 17_u64
    const Height = 19_u64
    var image = Image.create(Width, Height, .RGB8)
    for y in Height
    {
        let row = (Height - 1 - y) * Width * 3
        for x in Width
        {
            let start = row + x * 3
            image.pixels[start + 0] = cast(u8, (x * 9 + y * 7) & 255)
            image.pixels[start + 1] = cast(u8, (x * 29 + y * 3) & 255)
            image.pixels[start + 2] = cast(u8, (x * 13 + y * 11) & 255)
        }
    }

    const Rows:     [8]u64    = [0, 1, 1, 9, 14, 15, 18, 18]
    const Cols:     [8]u64    = [0, 4, 7, 8, 16, 2, 15, 16]
    const Expected: [2][24]u8 = [[0, 7, 3, 39, 114, 63, 89, 183, 124, 89, 60, 154, 244, 237, 108, 126, 101, 183, 146, 152, 158, 14, 37, 106],
                                 [0, 10, 0, 44, 113, 60, 90, 184, 121, 96, 50, 168, 243, 240, 100, 112, 104, 194, 129, 158, 165, 0, 39, 118]]
    for sampling, index in [Jxr.ChromaSampling.Yuv420, .Yuv422]
    {
        let encoded = expect image.encodeToBytes("chroma.jxr", Jxr.EncodeOptions{quantizer: 44, overlap: 2, chroma: sampling})
        let decoded = expect Image.decode("chroma.jxr", encoded.toSlice())
        Swag.require(decoded.width == image.width and
                     decoded.height == image.height and
                     decoded.pixelFormat == image.pixelFormat)
        for y, point in Rows
        {
            let source = ((Height - 1 - y) * Width + Cols[point]) * 3
            for channel in 3
            {
                Swag.require(decoded.pixels[source + channel] == Expected[index][point * 3 + channel])
            }
        }
    }
}
