#global internal

using Core, Pixel, Threading

// Coefficients on each side of the coarse corner that is compared before the whole image.
private const SimilarCorner = 8_u64

// What a comparison reads first: the coarse corner of an image, scaled so that the whole image has
// a length of one, the length left to the other coefficients, and the scale.
private struct SimilarOutline
{
    corner: [SimilarCorner * SimilarCorner] f32
    rest:   f32
    scale:  f32
}

private func similarOutline(haar: *const ImageStatistics.HaarFeatures)->SimilarOutline
{
    var result: #returntype
    var total:  f64
    for value in haar.coefficients
    {
        total += cast(f64, value) * value
    }

    // A black image resembles only another black one. Its products are all null, so that nothing is
    // ruled out before the exact comparison.
    if total == 0
    {
        return result
    }

    let scale  = 1 / Math.sqrt(total)
    var corner = 0_f64
    for y in SimilarCorner
    {
        for x in SimilarCorner
        {
            let value = haar.coefficients[y * cast(u64, haar.size) + x] * scale
            result.corner[y * SimilarCorner + x] = cast(f32, value)
            corner += value * value
        }
    }

    result.scale = cast(f32, scale)
    result.rest  = cast(f32, Math.sqrt(Math.max(1 - corner, 0)))
    return result
}

// Sums the products of two lists of `count` values, a multiple of 16.
#[Swag.Safety(.All, false)]
private func dotProduct(a, b: [*] const f32, count: u64)->f32
{
    var even, odd = Math.Simd.splatWide(0_f32)
    var at: u64
    while at < count
    {
        even = Math.mulAdd(Math.Simd.loadWide(a + at), Math.Simd.loadWide(b + at), even)
        odd  = Math.mulAdd(Math.Simd.loadWide(a + at + 8), Math.Simd.loadWide(b + at + 8), odd)
        at   += 16
    }

    return Math.Simd.sum(even + odd)
}

// Covers the rounding of the quick products, far below what tells two images apart.
private const SimilarMargin = 1e-4_f32

// The most two images can resemble each other, whatever their fine coefficients: the corners are
// correlated, and the rest is at best aligned.
private func similarityBound(a, b: *const SimilarOutline)->f32
{
    let corner = dotProduct(ref a.corner[0], ref b.corner[0], SimilarCorner * SimilarCorner)
    return Math.abs(corner) + a.rest * b.rest + SimilarMargin
}

// Orders images so that each one is followed by the most similar of those left, the earliest one
// among equals, and returns their places in `features`. The first image stays first, and an image
// without features is followed by the first one left.
//
// Every image is compared with all those left. Most are ruled out by the bound of their coarse
// corners, and nearly all the others by a quick product: only those that could still win are
// compared exactly, so the order is the one of the exact comparisons.
//
// When `thread` is asked to end, the order is left incomplete.
func orderBySimilarity(features: [..] *const ImageStatistics.HaarFeatures, thread: maybe *const Thread = null)->Array!{u64}
{
    var result: #returntype
    result.reserve(features.count)
    var outlines: Array!{SimilarOutline}
    outlines.reserve(features.count)
    var remaining: Array!{u64}
    remaining.reserve(features.count)
    for haar, index in features
    {
        outlines.add(haar.size != 0 ? similarOutline(haar) : {})
        remaining.add(index)
    }

    var bounds: Array!{f32}
    bounds.resize(features.count)
    var last = Swag.U64.Max
    while not remaining.isEmpty()
    {
        if thread and thread.requestEnd.isRaised()
        {
            break
        }

        var bestSlot: u64
        if last != Swag.U64.Max and features[last].size != 0
        {
            // The image with the highest bound is likely the most similar: comparing it first
            // sets the similarity the others have to reach.
            let from   = features[last]
            var likely = Swag.U64.Max
            var most   = -1_f32
            for index, slot in remaining
            {
                bounds[slot] = -1
                if features[index].size == from.size
                {
                    bounds[slot] = similarityBound(ref outlines[last], ref outlines[index])
                    if bounds[slot] > most
                    {
                        most   = bounds[slot]
                        likely = slot
                    }
                }
            }

            var best: f32
            if likely != Swag.U64.Max
            {
                best = ImageStatistics.quickCompareHaarCoefficients(deref from, deref features[remaining[likely]])
                if best > 0
                {
                    bestSlot = likely
                }
            }

            let size = from.coefficients.count
            for index, slot in remaining where bounds[slot] >= best and slot != likely
            {
                let other = features[index]
                let scale = outlines[last].scale * outlines[index].scale
                let quick = Math.abs(dotProduct(from.coefficients.storage(), other.coefficients.storage(), size)) * scale
                if quick + SimilarMargin < best
                {
                    continue
                }

                let similarity = ImageStatistics.quickCompareHaarCoefficients(deref from, deref other)
                if similarity > best or (similarity == best and best > 0 and slot < bestSlot)
                {
                    best     = similarity
                    bestSlot = slot
                }

                // Nothing resembles an image more than its copy.
                if best >= 1 and slot >= bestSlot
                {
                    break
                }
            }
        }

        last = remaining[bestSlot]
        result.add(last)
        remaining.removeAtOrdered(bestSlot)
    }

    return result
}
