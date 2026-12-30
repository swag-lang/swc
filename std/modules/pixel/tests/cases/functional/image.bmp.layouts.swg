#global #[Swag.StrictSafety]

#global private

using Core

// Assembles a file whose declared pixel offset is `offset`, and whose declared size counts the headers only.
func bitmapFile(header: [..] const u8, offset: u32, data: [..] const u8)->ConcatBuffer
{
    var result: #returntype
    result.addBytes(cast([..] const u8, "BM"))
    result.addLittleEndian(14 + cast(u32, header.count))
    result.addLittleEndian(0_u32)
    result.addLittleEndian(offset)
    result.addBytes(header)
    result.addBytes(data)
    return result
}

func headerBytes(header: *const Bmp.Header)->[..] const u8 =>
    Slice.asBytes(Slice.ofValue(header))

func requireRow(image: Image, row: s32, expected: [..] const u8)
{
    for value, x in expected
    {
        Swag.require(image.pixelColor(cast(s32, x), row).b == value)
    }
}

// OS/2 headers can stop after the bits per pixel, and hold fewer colors than the depth can address.
#test
{
    const Core2:  [16] u8 = [16, 0, 0, 0, 2, 0, 0, 0, 1, 0, 0, 0, 1, 0, 8, 0]
    const Core1:  [12] u8 = [12, 0, 0, 0, 2, 0, 1, 0, 1, 0, 8, 0]
    const Colors: [12] u8 = [10, 0, 0, 0, 20, 0, 0, 0, 1, 0, 0, 0]
    const Packed: [10] u8 = [10, 0, 0, 20, 0, 0, 1, 0, 0, 0]

    let second = bitmapFile(Core2, 38, Colors)
    let first  = bitmapFile(Core1, 32, Packed)
    for bytes in [nnBytes(second.toSlice()), nnBytes(first.toSlice())]
    {
        let image = expect Image.decode("os2.bmp", bytes)
        assertImage(image, 2, 1, .BGR8)
        requireRow(image, 0, [20, 10])
    }

    // An index beyond the stored colors is still refused.
    let missing = bitmapFile(Core2, 34, [10, 0, 0, 0, 1, 0, 0, 0])
    requireError(try Image.decode("os2.bmp", nnBytes(missing.toSlice())), Errors.InvalidFormatError)
}

// The offset of the colors stands for the pixels in some files, whose last row can also lose its padding.
#test
{
    var header = Bmp.Header{biSize: 40, biWidth: 3, biHeight: 2, biPlanes: 1, biBitCount: 8, biClrUsed: 2}
    const Data: [15] u8 = [10, 0, 0, 0, 20, 0, 0, 0, 0, 1, 0, 0, 1, 1, 0]
    let bytes = bitmapFile(headerBytes(ref header), 54, Data)
    let image = expect Image.decode("offset.bmp", nnBytes(bytes.toSlice()))
    assertImage(image, 3, 2, .BGR8)
    requireRow(image, 0, [20, 20, 10])
    requireRow(image, 1, [10, 20, 10])

    let truncated = bitmapFile(headerBytes(ref header), 54, Data[until 14])
    requireError(try Image.decode("offset.bmp", nnBytes(truncated.toSlice())), Errors.InvalidFormatError)
}

// Runs that pass the end of a row stop there, and a negative height stores the top row first.
#test
{
    const Rle8 = [
        5_u8, 1, 0, 0, 2, 0, 0, 5, 1, 0, 1, 1, 1, 0, 0, 1]
    const Rle4 = [
        5_u8, 0x11, 0, 0, 2, 0x00, 0, 5, 0x10, 0x11, 0x10, 0, 0, 1]
    for depth in [4_u16, 8]
    {
        for height in [2, -2]
        {
            var header = Bmp.Header{biSize: 40, biWidth: 3, biHeight: height, biPlanes: 1, biBitCount: depth, biClrUsed: 2}
            header.biCompression = depth == 4 ? Bmp.BI_RLE4 : Bmp.BI_RLE8
            var data: ConcatBuffer
            data.addBytes([10_u8, 0, 0, 0, 20, 0, 0, 0])
            data.addBytes(depth == 4 ? cast([..] const u8, Rle4) : Rle8)
            let bytes = bitmapFile(headerBytes(ref header), 62, nnBytes(data.toSlice()))
            let image = expect Image.decode("overflow.bmp", nnBytes(bytes.toSlice()))
            assertImage(image, 3, 2, .BGR8)
            requireRow(image, height < 0 ? 0 : 1, [20, 20, 20])
            requireRow(image, height < 0 ? 1 : 0, [10, 10, 20])
        }
    }
}
