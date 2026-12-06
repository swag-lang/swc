#global if #command == Swag.CompilerCommand.Test

using Swag, Core

#test
{
    const Profile: [9]u8 = [66, 75, 4, 17, 91, 22, 8, 77, 9]
    for packet in ["<x/>", "<x:xmpmeta xmlns:x='adobe:ns:meta/'/>"]
    {
        var image = Image.create(17, 13, .RGBA8)
        for i in image.byteCount
        {
            image.pixels[i] = cast(u8, (i * 13 + (i % 71) * 7) & 255)
        }

        let plain = expect image.encodeToBytes("metadata.jxr")
        var xmp, icc: ImageMetadata
        xmp.tag   = "XMP"
        xmp.value = packet
        icc.tag   = "ICC"
        icc.value.add(Profile)
        image.metadata.add(#move xmp)
        image.metadata.add(#move icc)
        let file     = expect image.encodeToBytes("metadata.jxr")
        let tagged   = expect Jxr.readContainer(file.toSlice())
        let untagged = expect Jxr.readContainer(plain.toSlice())
        Swag.require(Slice.equals(tagged.data, untagged.data) and Slice.equals(tagged.alpha, untagged.alpha))
        let decoded = expect Image.decode("metadata.jxr", file.toSlice())
        Swag.require(Slice.equals(decoded.pixels.toSlice(), image.pixels.toSlice()))
        Swag.require(decoded.metadata.count == 2)
        Swag.require(decoded.metadata[0].isTag("ICC") and Slice.equals(decoded.metadata[0].value.toSlice(), Profile))
        Swag.require(decoded.metadata[1].isTag("XMP") and Slice.equals(decoded.metadata[1].value.toSlice(), cast([..] const u8, packet)))
        let pixelsOnly = expect Image.decode("metadata.jxr", file.toSlice(), {decodeMetadata: false})
        Swag.require(not pixelsOnly.metadata.count)
    }
}
