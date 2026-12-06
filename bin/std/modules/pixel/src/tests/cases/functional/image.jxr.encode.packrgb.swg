#global if #command == Swag.CompilerCommand.Test

using Swag, Core

#test
{
    const Pixels: [12]u8 = [255, 0, 0, 0, 255, 0, 0, 0, 255, 37, 162, 216]
    var rgb = Image.create(17, 7, .RGB8)
    var bgr = Image.create(17, 7, .BGR8)
    for i in rgb.byteCount / 3
    {
        let at  = (i % 4) * 3
        let dst = i * 3
        for component in 3
        {
            rgb.pixels[dst + component] = Pixels[at + component]
            bgr.pixels[dst + component] = Pixels[at + 2 - component]
        }
    }

    for packing in [Jxr.RgbPacking.Rgb555, .Rgb565, .Rgb101010]
    {
        let options  = Jxr.EncodeOptions{packing: packing, overlap: 2}
        let encoded  = expect rgb.encodeToBytes("packed.jxr", options)
        let mirrored = expect bgr.encodeToBytes("packed.jxr", options)
        Swag.require(Slice.equals(encoded.toSlice(), mirrored.toSlice()))
        let decoded = expect Image.decode("packed.jxr", encoded.toSlice())
        let word    = packing == .Rgb101010
        Swag.require(decoded.width == rgb.width and decoded.height == rgb.height)
        Swag.require(decoded.pixelFormat == (word ? PixelFormat.RGB16 : PixelFormat.RGB8))
        let output = cast([*] const u16, decoded.pixels.storage())
        for i in rgb.byteCount
        {
            let maximum = word ? 1023_u32 : packing == .Rgb565 and i % 3 == 1 ? 63_u32 : 31_u32
            let level   = (cast(u32, rgb.pixels[i]) * maximum + 127) / 255
            let span    = word ? 65535_u32 : 255_u32
            let sample  = (level * span + maximum / 2) / maximum
            Swag.require((word ? cast(u32, output[i]) : decoded.pixels[i]) == sample)
        }
    }
}
