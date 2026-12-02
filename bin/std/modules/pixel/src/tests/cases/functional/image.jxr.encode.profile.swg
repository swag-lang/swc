#global if #command == Swag.CompilerCommand.Test

using Swag, Core

#test
{
    for profileSize in [3_u64, 4, 5, 65]
    {
        var image = Image.create(9, 7, .RGBA8)
        var metadata: ImageMetadata
        metadata.tag = "ICC"
        metadata.value.resize(profileSize)
        for index in profileSize
        {
            metadata.value[index] = cast(u8, 151 + index)
        }

        image.metadata.add(metadata)
        let encoded = expect image.encodeToBytes("profile.jxr")
        let decoded = expect Image.decode("profile.jxr", encoded.toSlice())
        Swag.require(decoded.metadata.count == 1 and decoded.metadata[0].isTag("ICC"))
        Swag.require(Slice.equals(decoded.metadata[0].toSlice(), metadata.toSlice()))
        Swag.require(Memory.compare(decoded.pixels.storage(), image.pixels.storage(), image.byteCount) == 0)
    }
}
