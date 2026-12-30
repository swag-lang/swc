#global #[Swag.StrictSafety]

#global private

using Swag, Core, Core.Errors, Pixel

// Row order and chroma placement stay correct beyond a single two-by-two block.
#test
{
    // Bottom two rows are blue; top two rows are red. Alpha must not affect NV12.
    const Bgra: [32] u8 = [255, 0, 0, 0, 255, 0, 0, 255,
                           255, 0, 0, 128, 255, 0, 0, 1,
                           0, 0, 255, 0, 0, 0, 255, 255,
                           0, 0, 255, 128, 0, 0, 255, 1]
    let image = Image.create(2, 4, .BGRA8, Bgra[until])
    var frame: Nv12Frame
    expect frame.convertFrom(ref image)
    const Expected: [12] u8 = [63, 63, 63, 63, 32, 32, 32, 32, 102, 240, 240, 118]
    Swag.require(frame.width == 2 and frame.height == 4)
    Swag.require(frame.luma().count == 8 and frame.chroma().count == 4)
    Swag.require(Slice.equals(frame.bytes.toSlice(), Expected[until]))
}

// BT.709 studio-range reference values cover the primary colors and neutral white.
#test
{
    const Rgb: [24] u8 = [0, 255, 0, 0, 255, 0, 255, 255, 255, 255, 255, 255,
                          0, 255, 0, 0, 255, 0, 255, 255, 255, 255, 255, 255]
    let image = Image.create(4, 2, .RGB8, Rgb[until])
    var frame: Nv12Frame
    expect frame.convertFrom(ref image)
    const Expected: [12] u8 = [173, 173, 235, 235, 173, 173, 235, 235, 42, 26, 128, 128]
    Swag.require(Slice.equals(frame.bytes.toSlice(), Expected[until]))

    // The same colors with opaque and transparent alpha produce identical samples.
    const Rgba: [32] u8 = [0, 255, 0, 0, 0, 255, 0, 255, 255, 255, 255, 0, 255, 255, 255, 255,
                           0, 255, 0, 255, 0, 255, 0, 0, 255, 255, 255, 255, 255, 255, 255, 0]
    let rgba = Image.create(4, 2, .RGBA8, Rgba[until])
    expect frame.convertFrom(ref rgba)
    Swag.require(Slice.equals(frame.bytes.toSlice(), Expected[until]))

    const Bgr: [24] u8 = [0, 255, 0, 0, 255, 0, 255, 255, 255, 255, 255, 255,
                          0, 255, 0, 0, 255, 0, 255, 255, 255, 255, 255, 255]
    let bgr = Image.create(4, 2, .BGR8, Bgr[until])
    expect frame.convertFrom(ref bgr)
    Swag.require(Slice.equals(frame.bytes.toSlice(), Expected[until]))
}

// Rejected images preserve the prior dimensions, bytes, and plane boundaries.
#test
{
    const White: [16] u8 = [255, 255, 255, 255, 255, 255, 255, 255,
                            255, 255, 255, 255, 255, 255, 255, 255]
    let image = Image.create(2, 2, .BGRA8, White[until])
    var frame: Nv12Frame
    expect frame.convertFrom(ref image)
    const Expected: [6] u8 = [235, 235, 235, 235, 128, 128]

    var empty: Image
    requireError(try frame.convertFrom(ref empty), BadParameterError)
    let oddHeight = Image.create(2, 3, .BGRA8)
    requireError(try frame.convertFrom(ref oddHeight), BadParameterError)
    let oddWidth = Image.create(3, 2, .BGRA8)
    requireError(try frame.convertFrom(ref oddWidth), BadParameterError)
    let gray = Image.create(2, 2, .Gray8)
    requireError(try frame.convertFrom(ref gray), UnsupportedFormatError)
    Swag.require(frame.width == 2 and frame.height == 2)
    Swag.require(frame.luma().count == 4 and frame.chroma().count == 2)
    Swag.require(Slice.equals(frame.bytes.toSlice(), Expected[until]))
}

// The specialized BGRA8 path must match BGR8 across vector groups and the scalar tail.
func requireBgraBgrParity(width: s32)
{
    var bgr        = Image.create(width, 6, .BGR8)
    var bgra       = Image.create(width, 6, .BGRA8)
    let bgrPixels  = bgr.pixels.toSlice()
    let bgraPixels = bgra.pixels.toSlice()
    for pixel in cast(u64, width) * 6
    {
        let blue       = cast(u8, (pixel * 37 + 11) & 0xFF)
        let green      = cast(u8, (pixel * 53 + 97) & 0xFF)
        let red        = cast(u8, (pixel * 71 + 193) & 0xFF)
        let bgrOffset  = pixel * 3
        let bgraOffset = pixel * 4
        bgrPixels[bgrOffset]       = blue
        bgrPixels[bgrOffset + 1]   = green
        bgrPixels[bgrOffset + 2]   = red
        bgraPixels[bgraOffset]     = blue
        bgraPixels[bgraOffset + 1] = green
        bgraPixels[bgraOffset + 2] = red
        bgraPixels[bgraOffset + 3] = cast(u8, (pixel * 83 + 19) & 0xFF)
    }

    var bgrFrame:  Nv12Frame
    var bgraFrame: Nv12Frame
    expect bgrFrame.convertFrom(ref bgr)
    expect bgraFrame.convertFrom(ref bgra)
    Swag.require(bgrFrame.bytes.count == cast(u64, width) * 6 * 3 / 2)
    Swag.require(bgraFrame.bytes.count == bgrFrame.bytes.count)
    for byte in bgrFrame.bytes.count
    {
        Swag.require(bgraFrame.bytes[byte] == bgrFrame.bytes[byte])
    }
}

#test
{
    requireBgraBgrParity(8)
    requireBgraBgrParity(6)
}
