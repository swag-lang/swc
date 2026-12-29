#global #[Swag.StrictSafety]
#global private

using Core

// Assembles a little-endian file whose data starts at offset 8, before the directory.
// Each field is a tag, a type, a count and an inline value or offset.
func tiffFile(data: [..] const u8, fields: [..] const u32)->Array!{u8}
{
    var bytes: ConcatBuffer
    bytes.addBytes(cast([..] const u8, "II*"))
    bytes.addNative(0_u8)
    bytes.addLittleEndian(8 + cast(u32, data.count))
    bytes.addBytes(data)
    bytes.addLittleEndian(cast(u16, fields.count / 4))
    for value, index in fields
    {
        if index % 4 < 2
        {
            bytes.addLittleEndian(cast(u16, value))
        }
        else
        {
            bytes.addLittleEndian(value)
        }
    }

    bytes.addLittleEndian(0_u32)
    return bytes.toArray()
}

func requireBytes(image: Image, x: s32, r, g, b: u8)
{
    let color = image.pixelColor(x, 0)
    Swag.require(color.r == r and color.g == g and color.b == b)
}

// A lone depth covers every sample, the byte count can pass the end of the file, and a profile can hold bytes.
#test
{
    const Pixels: [10] u8 = [10, 20, 30, 40, 50, 60, 1, 2, 3, 4]
    let bytes = tiffFile(Pixels, [
        256_u32, 4, 1, 2, 257, 4, 1, 1, 258, 3, 1, 8, 259, 3, 1, 1, 262, 3, 1, 2, 273, 4, 1, 8,
        277, 3, 1, 3, 278, 4, 1, 1, 279, 4, 1, 0x1000000, 34675, 1, 4, 0x04030201])
    let image = expect Image.decode("lone-depth.tif", bytes.toSlice())
    requireBytes(image, 0, 10, 20, 30)
    requireBytes(image, 1, 40, 50, 60)
    let profile = ref image.metadata[0]
    Swag.require(profile.isTag("ICC") and profile.value.count == 4 and profile.value[3] == 4)
}

// The depths can outnumber the samples, or be the only field that counts them.
#test
{
    const Pixels: [14] u8 = [8, 0, 8, 0, 8, 0, 1, 0, 10, 20, 30, 40, 50, 60]
    let more = tiffFile(Pixels, [
        256_u32, 4, 1, 2, 257, 4, 1, 1, 258, 3, 4, 8, 259, 3, 1, 1, 262, 3, 1, 2, 273, 4, 1, 16,
        277, 3, 1, 3, 278, 4, 1, 1, 279, 4, 1, 6])
    let counted = tiffFile(Pixels, [
        256_u32, 4, 1, 2, 257, 4, 1, 1, 258, 3, 3, 8, 259, 3, 1, 1, 262, 3, 1, 2, 273, 4, 1, 16,
        278, 4, 1, 1, 279, 4, 1, 6])
    for bytes in [more.toSlice(), counted.toSlice()]
    {
        let image = expect Image.decode("depths.tif", bytes)
        assertImage(image, 2, 1, .RGB8)
        requireBytes(image, 0, 10, 20, 30)
        requireBytes(image, 1, 40, 50, 60)
    }

    let fewer = tiffFile(Pixels, [
        256_u32, 4, 1, 2, 257, 4, 1, 1, 258, 3, 2, 0x00080008, 259, 3, 1, 1, 262, 3, 1, 2, 273, 4, 1, 16,
        277, 3, 1, 3, 278, 4, 1, 1, 279, 4, 1, 6])
    requireError(try Image.decode("depths.tif", fewer.toSlice()), Errors.InvalidFormatError)
}

// The plane of an extra sample without a meaning can be missing.
#test
{
    const Stored: [18] u8 = [8, 0, 0, 0, 0, 0, 0, 0, 2, 0, 0, 0, 0, 0, 0, 0, 7, 9]
    let bytes = tiffFile(Stored, [
        256_u32, 4, 1, 2, 257, 4, 1, 1, 258, 3, 2, 0x00080008, 259, 3, 1, 1, 262, 3, 1, 1, 273, 4, 2, 8,
        277, 3, 1, 2, 278, 4, 1, 1, 279, 4, 2, 16, 284, 3, 1, 2, 338, 3, 1, 0])
    let image = expect Image.decode("plane.tif", bytes.toSlice())

    // The first strip starts at offset 8, where its own offset is stored.
    requireBytes(image, 0, 8, 8, 8)
    requireBytes(image, 1, 0, 0, 0)
}

// A complete LZW strip can lack its end code, and an incomplete one still fails.
#test
{
    // Nine-bit codes: clear, 65, 66.
    const Codes: [4] u8 = [0x80, 0x10, 0x48, 0x40]
    for width in [2_u32, 3]
    {
        let bytes = tiffFile(Codes, [
            256_u32, 4, 1, width, 257, 4, 1, 1, 258, 3, 1, 8, 259, 3, 1, 5, 262, 3, 1, 1, 273, 4, 1, 8,
            277, 3, 1, 1, 278, 4, 1, 1, 279, 4, 1, 4])
        if width == 3
        {
            requireError(try Image.decode("open.tif", bytes.toSlice()), Errors.InvalidFormatError)
            continue
        }

        let image = expect Image.decode("open.tif", bytes.toSlice())
        requireBytes(image, 0, 65, 65, 65)
        requireBytes(image, 1, 66, 66, 66)
    }
}
