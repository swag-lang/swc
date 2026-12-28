using Core, Core.Math

private struct MaskCoverageTarget
{
    cutoff:   u32
    fraction: f64
}

// How many authored texels passed each cutoff of a shared or animated mask.
struct MaskCoverage
{
    private targets: Array!{MaskCoverageTarget}
    private classes: [256] u8
}

impl MaskCoverage
{
    private func passingCounts(image: *const Pixel.Image)->[257] u64
    {
        var counts: #returntype
        let pixels = image.pixels.toSlice()
        for i in pixels.count / 4
        {
            counts[pixels[i * 4 + 3]] += 1
        }

        for code in reversed(256_u32)
        {
            counts[code] += counts[code + 1]
        }

        return counts
    }

    func from(image: *const Pixel.Image, cutoffs: MaskCutoffs)->MaskCoverage
    {
        var result: #returntype
        let passing = passingCounts(image)
        var band = 0_u8
        for code in 1 until 256_u32
        {
            if cutoffs.contains(code)
            {
                result.targets.add({code, cast(f64, passing[code]) / cast(f64, passing[0])})
                band += 1
            }

            result.classes[code] = band
        }

        return result
    }

    // Code 256 makes every texel fail. Code zero is excluded so padding stays clear.
    private func closestCutoff(passing: [*] const u64, target: MaskCoverageTarget)->u32
    {
        let wanted = target.fraction * cast(f64, passing[0])
        var best = target.cutoff
        var difference = Math.abs(cast(f64, passing[best]) - wanted)
        for code in reversed(257_u32) where code != 0
        {
            let error = Math.abs(cast(f64, passing[code]) - wanted)
            if error < difference or (error == difference and Math.abs(cast(s32, code) - cast(s32, target.cutoff)) < Math.abs(cast(s32, best) - cast(s32, target.cutoff)))
            {
                difference = error
                best = code
            }
        }

        return best
    }

    // The single-cutoff cook scales all alpha by the same factor.
    private func scaleAlpha(table: [*] u8, passing: [*] const u64, best, cutoff: u32)
    {
        var lower = best - 1
        while lower != 0 and passing[lower] == passing[lower + 1]
        {
            lower -= 1
        }

        var upper = best
        while upper < 256 and passing[upper] == passing[upper + 1]
        {
            upper += 1
        }

        // The midpoint of the two bins maps to the boundary between the last failing
        // code and the first passing one, allowing for rounding to the nearest byte.
        let divisor = upper + lower
        let multiplier = cutoff * 2 - 1
        for code in 256_u32
        {
            table[code] = cast(u8, Math.min(255, (2 * code * multiplier + divisor) / (2 * divisor)))
        }
    }

    // Coverage is nonincreasing with cutoff in both images. Nearest coverage, with
    // ties favoring the original cutoff, therefore gives ordered source boundaries.
    // In each band move alpha just far enough to pass or fail those same tests.
    private mtd const remapAlpha(table: [*] u8, passing: [*] const u64)
    {
        var source = 1_u32
        var lower = 0_u32
        var first = 1_u32
        var last = 1_u32
        for target in .targets
        {
            let wanted = target.fraction * cast(f64, passing[0])
            // Walk successive coverage plateaus once for the whole set of thresholds.
            while true
            {
                while last < 256 and passing[last + 1] == passing[first]
                {
                    last += 1
                }

                if last == 256
                {
                    break
                }

                let error = Math.abs(cast(f64, passing[first]) - wanted)
                let next  = Math.abs(cast(f64, passing[last + 1]) - wanted)
                if next > error or (next == error and target.cutoff <= last)
                {
                    break
                }

                first = last + 1
                last  = first
            }

            let boundary = Math.clamp(target.cutoff, first, last)
            for code in source until boundary
            {
                table[code] = cast(u8, Math.clamp(code, lower, target.cutoff - 1))
            }

            source = boundary
            lower = target.cutoff
        }

        for code in source until 256_u32
        {
            table[code] = cast(u8, Math.max(code, lower))
        }
    }

    mtd const preserve(image: *Pixel.Image)
    {
        let passing = passingCounts(image)
        var table: [256] u8
        if .targets.count == 1
        {
            let target = .targets[0]
            let best = closestCutoff(passing.buffer, target)
            if best == target.cutoff
            {
                return
            }

            scaleAlpha(table.buffer, passing.buffer, best, target.cutoff)
        }
        else
        {
            .remapAlpha(table.buffer, passing.buffer)
        }

        let pixels = image.pixels.toSlice()
        for i in pixels.count / 4
        {
            let at = i * 4 + 3
            pixels[at] = table[pixels[at]]
        }
    }

    // The compressed level can be kept when quantization preserves every cutoff test.
    mtd const matches(source, decoded: *const Pixel.Image)->bool
    {
        let before = source.pixels.toSlice()
        let after = decoded.pixels.toSlice()
        for i in before.count / 4
        {
            let at = i * 4 + 3
            if .classes[before[at]] != .classes[after[at]]
            {
                return false
            }
        }

        return true
    }
}
