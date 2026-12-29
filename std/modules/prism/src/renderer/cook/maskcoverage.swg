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
    private pointMipBlend: bool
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
        result.pointMipBlend = cutoffs.pointMipBlend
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
            for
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

    // Find the alpha band of this texel's descending rank and keep its filtered
    // value as close as possible within that band.
    private mtd const rankedAlpha(alpha: u8, rank: u64, coverage: [*] const u64)->u8
    {
        var first = 0_u64
        var last = .targets.count
        while first < last
        {
            let middle = (first + last) / 2
            if rank < coverage[middle]
            {
                first = middle + 1
            }
            else
            {
                last = middle
            }
        }

        let lower = first ? .targets[first - 1].cutoff : 0
        let upper = first < .targets.count ? .targets[first].cutoff - 1 : 255
        return cast(u8, Math.clamp(cast(u32, alpha), lower, upper))
    }

    // When equal filtered values straddle a coverage target, rank them in an
    // ordered 8x8 pattern anchored to the image. Shift the pattern in each tile
    // so the screen's sampling grid cannot lock onto a single repeating phase.
    private mtd const distributeTies(image: *Pixel.Image, table: [*] u8, passing: [*] const u64, topDown: bool)->bool
    {
        var coverage: [255] u64
        var nextRank: [256] u64
        var tied = false
        var code = 1_u32
        var below, above: u8
        for target, index in .targets
        {
            let wanted = Math.min(cast(u64, Math.round(target.fraction * cast(f64, passing[0]))), passing[1])
            coverage[index] = wanted
            while code < 256 and passing[code + 1] >= wanted
            {
                code += 1
            }

            if passing[code] != wanted
            {
                nextRank[code] = passing[code + 1] + 1
                tied = true
                if .targets.count == 1
                {
                    let alpha = cast(s32, table[code])
                    let center = cast(s32, target.cutoff * 2 - 1)
                    let distance = cast(u32, (Math.abs(alpha * 2 - center) + 1) / 2)
                    let reach = Math.min(distance, Math.min(target.cutoff, 256 - target.cutoff))

                    // Equal mip weights are the crossover for opposite point samples.
                    // Within a linearly filtered mip, pull the more common rank toward the cutoff.
                    let hits = cast(f32, wanted - passing[code + 1])
                    let misses = cast(f32, passing[code] - wanted)
                    let ratio = .pointMipBlend ? 1.0_f32 : Math.sqrt(Math.min(hits, misses) / Math.max(hits, misses))
                    let shorter = Math.max(1_u32, cast(u32, Math.round(cast(f32, reach) * ratio)))
                    below = cast(u8, target.cutoff - (misses > hits ? shorter : reach))
                    above = cast(u8, target.cutoff + (hits > misses ? shorter : reach) - 1)
                }
            }
        }

        if not tied
        {
            return false
        }

        for code in 1 until 256_u32 where nextRank[code] == 0 and passing[code] != passing[code + 1]
        {
            table[code] = .rankedAlpha(table[code], passing[code + 1], coverage.buffer)
        }

        let width  = cast(u32, image.width)
        let height = cast(u32, image.height)
        let tilesWide = (width + 7) / 8
        let tilesHigh = (height + 7) / 8
        let pixels = image.pixels.toSlice()
        for phase in 64_u32
        {
            var xPhase, yPhase: u32
            for bit in 3_u32
            {
                let pair = (phase >> (2 * (2 - bit))) & 3
                xPhase |= (((pair + 1) / 2) & 1) << bit
                yPhase |= (pair & 1) << bit
            }

            for tileY in tilesHigh
            {
                for tileX in tilesWide
                {
                    let shift = Shading.mixBits(tileY * tilesWide + tileX)
                    let x = tileX * 8 + ((xPhase + (shift & 7)) & 7)
                    let y = tileY * 8 + ((yPhase + ((shift >> 3) & 7)) & 7)
                    if x >= width or y >= height
                    {
                        continue
                    }

                    let row = cast(u64, topDown ? y : height - 1 - y) * width
                    let at = (row + x) * 4 + 3
                    let alpha = pixels[at]
                    let rank  = nextRank[alpha]
                    if not rank
                    {
                        pixels[at] = table[alpha]
                        continue
                    }

                    pixels[at] = .targets.count == 1 ? (rank <= coverage[0] ? above : below) : .rankedAlpha(table[alpha], rank - 1, coverage.buffer)
                    nextRank[alpha] = rank + 1
                }
            }
        }

        return true
    }

    mtd const preserve(image: *Pixel.Image, topDown = false)
    {
        let passing = passingCounts(image)
        var table: [256] u8
        var remapped = true
        if .targets.count == 1
        {
            let target = .targets[0]
            let best = closestCutoff(passing.buffer, target)
            remapped = best != target.cutoff
            if remapped
            {
                scaleAlpha(table.buffer, passing.buffer, best, target.cutoff)
            }
            else
            {
                for code in table.count
                {
                    table[code] = cast(u8, code)
                }
            }
        }
        else
        {
            .remapAlpha(table.buffer, passing.buffer)
        }

        if .distributeTies(image, table.buffer, passing.buffer, topDown) or not remapped
        {
            return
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
