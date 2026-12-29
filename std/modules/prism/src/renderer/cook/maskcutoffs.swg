// The first passing RGBA8 alpha codes of all materials that share a mask image.
// Code zero always passes, so it is never part of a coverage adjustment.
struct MaskCutoffs
{
    private words: [4] u64
    pointMipBlend: bool     // The mask blends mip levels with nearest texels.
}

impl MaskCutoffs
{
    func all()->MaskCutoffs => {words: [~1_u64, Swag.U64.Max, Swag.U64.Max, Swag.U64.Max]}

    mtd add(code: u32)
    {
        .words[code / 64] |= 1_u64 << (code % 64)
    }

    mtd const contains(code: u32)->bool => (.words[code / 64] & (1_u64 << (code % 64))) != 0

    mtd const isEmpty()->bool => (.words[0] | .words[1] | .words[2] | .words[3]) == 0

    mtd const addToRecipe(recipe: *Cook.Recipe)
    {
        var codes: [255] u8
        var count = 0_u32
        for code in 1 until 256_u32 where .contains(code)
        {
            codes[count] = cast(u8, code)
            count += 1
        }

        // Keep the existing recipe parameter for the original single-cutoff cook.
        if count == 1
        {
            recipe.addNumber("maskCutoff", codes[0])
        }
        else if count > 1
        {
            recipe.addParameter("maskCutoffs", Swag.makeSlice(codes.buffer, count))
        }

        recipe.addNumber("maskTieOrder", count == 1 and .pointMipBlend ? 3 : 2)
    }
}
