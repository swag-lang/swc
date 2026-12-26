//! Format: JPEG XL modular reversible palette writing.
//! Role: Packs exact indexed rasters for images with a small number of colors.

#global #[Swag.StrictSafety]
#global namespace Jxl
#global private

using Swag, Core

const MaximumPalette = 1024
const MapSize        = MaximumPalette * 2

internal struct PaletteImage
{
    indices: Image
    colors:  [MaximumPalette] u32
    count:   u32
}

struct PaletteMap
{
    slots: [MapSize] u16
}

#[Swag.Inline]
func colorKey(source: [..] const u8, channels, red, blue: u32)->u32
{
    let rgb = cast(u32, source[red]) | (cast(u32, source[1]) << 8) | (cast(u32, source[blue]) << 16)
    return rgb | (channels == 4 ? cast(u32, source[3]) << 24 : 0_u32)
}

#[Swag.Inline]
func paletteSlot(table: *const PaletteMap, palette: *const PaletteImage, key: u32)->u32
{
    var slot = cast(u32, ((cast(u64, key) * 0x9E37_79B9_u64) >> 21) & cast(u64, MapSize - 1))
    while table.slots[slot] and palette.colors[table.slots[slot] - 1] != key
    {
        slot = (slot + 1) & (MapSize - 1)
    }

    return slot
}

func writeIndices!{T}(result: *PaletteImage, table: *const PaletteMap, image: *const Image, width, height, channels, red, blue: u32)
    where ends result.indices
{
    let source       = image.pixels.toSlice()
    let sourceStride = cast(u64, image.rowStride)
    var target       = Image.create(cast(s32, width), cast(s32, height), #sizeof(T) == 2 ? .Gray16 : .Gray8)
    let targetStride = cast(u64, target.rowStride)
    var indices: Array!{T}
    indices.resizeUninitialized(width)
    for y in cast(u64, height)
    {
        let row = source[y * sourceStride to][until cast(u64, width) * channels]
        for x in indices.count
        {
            let key  = colorKey(row[x * channels to], channels, red, blue)
            let slot = paletteSlot(table, result, key)
            indices[x] = cast(T, table.slots[slot] - 1)
        }

        let bytes = Slice.asBytes(indices.toSlice())
        Slice.copy(target.pixels.toSlice()[y * targetStride to][until bytes.count], bytes)
    }

    result.indices = #move target
}

internal func makePalette(image: *const Image, width, height, channels: u32, swapped: bool)->PaletteImage
{
    var result: PaletteImage
    if channels < 3 or cast(u64, width) * height < 1024
    {
        return #move result
    }

    var table: PaletteMap
    let stride = cast(u64, image.rowStride)
    let source = image.pixels.toSlice()
    let red    = swapped ? 2_u32 : 0_u32
    let blue   = 2 - red
    for y in height
    {
        let row = source[y * stride to][until cast(u64, width) * channels]
        for x in width
        {
            let key  = colorKey(row[cast(u64, x) * channels to], channels, red, blue)
            let slot = paletteSlot(ref table, ref result, key)
            if not table.slots[slot]
            {
                if result.count == MaximumPalette
                {
                    result.count = 0
                    return #move result
                }

                result.colors[result.count] = key
                result.count      += 1
                table.slots[slot] = cast(u16, result.count)
            }
        }
    }

    let wide = result.count > 256
    if wide and cast(u64, width) * height < cast(u64, result.count) * 32
    {
        // A wide table pays for itself on images that reuse its colors frequently.
        result.count = 0
        return #move result
    }

    if wide
    {
        writeIndices!{u16}(ref result, ref table, image, width, height, channels, red, blue)
    }
    else
    {
        writeIndices!{u8}(ref result, ref table, image, width, height, channels, red, blue)
    }

    return #move result
}

func writePaletteSamples!{Sample, Runs: bool}(output: *BitOutput, model: *const EncodeModel, palette: *const PaletteImage, channels: u32)
{
    var colors: [4][MaximumPalette] u8
    for i in palette.count
    {
        let packed = palette.colors[i]
        for c in channels
        {
            colors[c][i] = cast(u8, (packed >> (8 * c)) & 255)
        }
    }

    var run: OutputRun
    writeRow!{u8, Sample, Runs, true}(output, model, ref run, colors[0][until palette.count], colors[0][until palette.count], 1)
    for c in 1 until channels
    {
        writeRow!{u8, Sample, Runs, false}(output, model, ref run, colors[c][until palette.count], colors[c - 1][until palette.count], 1)
    }

    if Runs
    {
        run.finish(output, model)
    }
}

internal func writePalette!{Sample}(output: *BitOutput, model: *const EncodeModel, palette: *const PaletteImage, channels: u32) fail
    where ends output.bytes
{
    output.put(2, 3)     // Shared prediction tree and default weighted settings.
    output.put(2, 1)     // One transform.
    output.put(2, 1)     // Explicit palette.
    output.put(5, 0)     // Begin on the first channel.
    output.put(2, channels - 2)
    try output.tier(palette.count, PaletteSizes)
    output.put(6, 0)     // No delta entries.
    if model.runs
    {
        writePaletteSamples!{Sample, true}(output, model, palette, channels)
    }
    else
    {
        writePaletteSamples!{Sample, false}(output, model, palette, channels)
    }
}
