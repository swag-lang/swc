#global if #command == Swag.CompilerCommand.Test

using Swag, Core

#test
{
    // The red tree lists 224 before 91 but uses the lower symbol for bit zero.
    const Data:     [34] u8 = [0x52, 0x49, 0x46, 0x46, 0x1A, 0x00, 0x00, 0x00, 0x57, 0x45, 0x42, 0x50, 0x56, 0x50, 0x38, 0x4C, 0x0D, 0x00, 0x00, 0x00, 0x2F, 0x01, 0x00, 0x00, 0x00, 0xE8, 0xC9, 0xC1, 0xB7, 0x0A, 0xD5, 0xFF, 0x10, 0x00]
    const Expected: [8] u8  = [91, 39, 80, 255, 224, 39, 80, 255]
    let decoded = expect Image.decode("unsorted-simple.webp", Data)
    Swag.require(decoded.width == 2 and decoded.height == 1 and decoded.pixelFormat == .RGBA8)
    Swag.require(Memory.compare(decoded.pixels.storage(), ref Expected[0], Expected.count) == 0)
}

#test
{
    // Test direct literals and a two-color indexed image. The blue palette deltas
    // arrive in descending order even though both receive one-bit codes.
    for size in [3, 33]
    {
        var image  = Image.create(size, size, .RGBA8)
        let pixels = cast([*] u32, image.pixels.storage())
        for index in size * size
        {
            pixels[index] = 0x79E02759
        }

        pixels[1] = 0x003BD311
        let encoded = expect image.encodeToBytes("descending-simple.webp")
        let decoded = expect Image.decode("descending-simple.webp", encoded.toSlice())
        Swag.require(decoded.width == size and decoded.height == size and decoded.pixelFormat == .RGBA8)
        Swag.require(decoded.byteCount == image.byteCount)
        Swag.require(Memory.compare(decoded.pixels.storage(), image.pixels.storage(), image.byteCount) == 0)
    }
}
