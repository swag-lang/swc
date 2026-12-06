#global namespace Avif
#global internal

using Core, Core.Errors

impl TileReader
{
    mtd readChromaPalette!{Adaptive: bool}(x, y, slot, sizeContext: u32)->ChromaPalette fail
    {
        if (try .reader.readModel!{Adaptive}(PaletteChromaModeCdf, ref .models.chromaPaletteMode)) != 1
        {
            fail UnsupportedFormatError{"AVIF High palette block does not use a chroma palette"}
        }

        let count = (try .reader.readModel!{Adaptive}(PaletteChromaSizeCdf[sizeContext], ref .models.chromaSize[sizeContext])) + 2
        var above, left: Palette
        if y % 64
        {
            above = .chroma[slot - .blocksPerRow()]
        }

        if x
        {
            left = .chroma[slot - 1]
        }

        var result: ChromaPalette
        result.u = try .reader.readPalette!{u8, true}(count, ref above, ref left)
        if try .reader.readLiteral(1)
        {
            let bits  = 4 + (try .reader.readLiteral(2))
            var value = try .reader.readLiteral(8)
            result.v[0] = cast(u8, value)
            for i in 1 until count
            {
                let delta = try .reader.readLiteral(bits)
                if delta and (try .reader.readLiteral(1))
                {
                    value = (value + 256 - delta) & 255
                }
                else
                {
                    value = (value + delta) & 255
                }

                result.v[i] = cast(u8, value)
            }
        }
        else
        {
            for i in count
            {
                result.v[i] = cast(u8, (try .reader.readLiteral(8)))
            }
        }

        return result
    }
}
