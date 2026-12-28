using Core, Core.Math

// How many texels passed the material's fixed cutoff in the authored base image.
struct MaskCoverage
{
    cutoff:   u32
    fraction: f64
}

impl MaskCoverage
{
    func from(image: *const Pixel.Image, cutoff: u32)->MaskCoverage
    {
        if cutoff == 0
        {
            return {}
        }

        let pixels = image.pixels.toSlice()
        let count  = pixels.count / 4
        var passing = 0_u64
        for i in count where pixels[i * 4 + 3] >= cutoff
        {
            passing += 1
        }

        return {cutoff, cast(f64, passing) / cast(f64, count)}
    }

    // Scales the filtered alpha so its cutoff lands between two occupied bins. Equal alpha
    // stays equal and zero padding stays clear. The closest attainable coverage wins.
    mtd const preserve(image: *Pixel.Image)
    {
        let pixels = image.pixels.toSlice()
        let count = pixels.count / 4
        var bins: [256] u64
        for i in count
        {
            bins[pixels[i * 4 + 3]] += 1
        }

        let wanted = .fraction * cast(f64, count)
        var passing = 0_u64
        for code in .cutoff until 256_u32
        {
            passing += bins[code]
        }

        var best = .cutoff
        var difference = Math.abs(cast(f64, passing) - wanted)
        passing = 0
        for code in reversed(257_u32) where code != 0
        {
            if code < 256
            {
                passing += bins[code]
            }

            let error = Math.abs(cast(f64, passing) - wanted)
            if error < difference or (error == difference and Math.abs(cast(s32, code) - cast(s32, .cutoff)) < Math.abs(cast(s32, best) - cast(s32, .cutoff)))
            {
                difference = error
                best = code
            }
        }

        if best == .cutoff
        {
            return
        }

        var lower = best - 1
        while lower != 0 and bins[lower] == 0
        {
            lower -= 1
        }

        var upper = best
        while upper < 256 and bins[upper] == 0
        {
            upper += 1
        }

        // The midpoint of the two bins maps to the boundary between the last failing
        // code and the first passing one, allowing for rounding to the nearest byte.
        let divisor = upper + lower
        let multiplier = .cutoff * 2 - 1
        var table: [256] u8
        for code in 256_u32
        {
            table[code] = cast(u8, Math.min(255, (2 * code * multiplier + divisor) / (2 * divisor)))
        }

        for i in count
        {
            let at = i * 4 + 3
            pixels[at] = table[pixels[at]]
        }
    }

    // The compressed level can be kept when its quantization preserves the cutoff test.
    mtd const matches(source, decoded: *const Pixel.Image)->bool
    {
        let before = source.pixels.toSlice()
        let after = decoded.pixels.toSlice()
        for i in before.count / 4
        {
            let at = i * 4 + 3
            if (before[at] >= .cutoff) != (after[at] >= .cutoff)
            {
                return false
            }
        }

        return true
    }
}
