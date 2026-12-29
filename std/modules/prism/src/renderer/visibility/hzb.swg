#global #[Swag.StrictSafety]
#global internal

using Core, Core.Math

// Sizes of the hierarchical depth of an image: a mip chain whose texels hold the nearest and the
// farthest stored depth of the image texels they cover.
//
// The first level is half of the next power of two above the image along each axis, so that each
// level halves the one before exactly: texel `c` of level `l` covers the image texels
// `c * 2^(l+1)` to `(c + 1) * 2^(l+1) - 1`, the same span at every place, which is what lets a ray
// march from cell to cell without resampling. Texels past the image read its edge. The chain
// stops at one texel along the longer axis. [[HzbLayout.forCulling]] also lets the last texel
// cover the remaining image texels when the mip chain halves an odd size.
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
        return fromSize(Math.max(nextPowerOfTwo(width) / 2, 1), Math.max(nextPowerOfTwo(height) / 2, 1))
    }

    // Culling reads conservative extrema, so the last texel can absorb an odd edge.
    // Alignment to eight lets the first dispatch still reduce four levels together.
    func forCulling(width, height: u32)->HzbLayout
    {
        Swag.assert(width > 0 and height > 0)
        return fromSize(cullingSize(width), cullingSize(height))
    }

    private func cullingSize(pixels: u32)->u32
    {
        let half = pixels / 2 + (pixels & 1)
        return Math.min(Math.max(nextPowerOfTwo(pixels) / 2, 1), (half + 7) & ~7_u32)
    }

    private func fromSize(width, height: u32)->HzbLayout
    {
        var levels = 1_u32
        while (Math.max(width, height) >> (levels - 1)) > 1
        {
            levels += 1
        }

        return {width, height, levels}
    }

    // Returns the levels one dispatch can build in shared memory. An odd edge can straddle
    // workgroups, so the next dispatch reads the previous level before folding that edge.
    mtd const cullingBatch(first: u32)->u32
    {
        var count = 1_u32
        while count < 4 and first + count < .levels
        {
            let from = .levelSize(first + count - 1)
            if (from.width > 1 and (from.width & 1)) or (from.height > 1 and (from.height & 1))
            {
                break
            }

            count += 1
        }

        return count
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
