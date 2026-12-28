#global internal

using Core, Core.Math

// Sizes of the hierarchical depth of an image: a mip chain whose texels hold the nearest and the
// farthest stored depth of the image texels they cover.
//
// The first level is half of the next power of two above the image along each axis, so that each
// level halves the one before exactly: texel `c` of level `l` covers the image texels
// `c * 2^(l+1)` to `(c + 1) * 2^(l+1) - 1`, the same span at every place, which is what lets a ray
// march from cell to cell without resampling. Texels past the image read its edge. The chain
// stops at one texel along the longer axis.
struct HzbLayout
{
    width:  u32     // Texels of the first level.
    height: u32
    levels: u32
}

impl HzbLayout
{
    // Returns the layout of the hierarchical depth of an image of `width` by `height` texels.
    func of(width, height: u32)->HzbLayout
    {
        Swag.assert(width > 0 and height > 0)
        let result = HzbLayout{Math.max(nextPowerOfTwo(width) / 2, 1), Math.max(nextPowerOfTwo(height) / 2, 1), 0}
        var levels = 1_u32
        while (Math.max(result.width, result.height) >> (levels - 1)) > 1
        {
            levels += 1
        }

        return {result.width, result.height, levels}
    }

    // Returns the texels of level `level`, at least one along each axis.
    mtd const levelSize(level: u32)->struct {width: u32, height: u32} => {Math.max(.width >> level, 1), Math.max(.height >> level, 1)}

    // Returns the image texels one texel of level `level` spans along each axis.
    func span(level: u32)->u32 => 2_u32 << level

    // Returns the smallest power of two at least `value`.
    func nextPowerOfTwo(value: u32)->u32
    {
        var result = 1_u32
        while result < value
        {
            result <<= 1
        }

        return result
    }
}
