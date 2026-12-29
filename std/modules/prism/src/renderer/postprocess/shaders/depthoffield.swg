#global #[Swag.StrictSafety]
#global internal
#global namespace Shading

// Constants and descriptors of the depth-of-field stages.
struct DepthOfFieldPush
{
    size:          S32x4     // Output and half-resolution sizes.
    optics:        F32x4     // Radius at infinity, inverse-depth scale, projection Z and W.
    mapping:       F32x4     // Render size and jitter in UV.
    color:         Sampled
    depth:         u32
    linearSampler: SamplerSlot
    samples:       u32
    nearColor:     u32
    farColor:      u32
    circles:       u32
    tiles:         u32
    nearBlur:      u32
    farBlur:       u32
    outputColor:   Texels!{.Rgba16F}
    fullCircles:   u32
    wideNearColor: u32
    wideNearGuide: u32
    nearCoverage:  u32
    wideFarColor:  u32
    wideFarGuide:  u32
    sharpness:     f32       // Sharpens the unfiltered contribution only.
}

private const BaseDefocusRadius     = 12.0_f32
private const ExtendedFarRadius    = 16.0_f32
private const DefocusReferenceHeight = 1080_s32
const ApertureBlock = 8_s32

private const WideStart       = 8.0_f32
private const WideFull        = 10.0_f32
private const MinApertureEdge = 1.25_f32
private const MaxApertureEdge = 5.0_f32
private const FocusedBackgroundLimit = 1.35_f32
private const BackgroundBit          = 1_u32
private const FocusedBackgroundBit   = 2_u32

private func wideAperture(radius: f32)->f32 => smoothstep(WideStart, WideFull, radius)

// Returns a signed circle of confusion in half-resolution pixels. Positive is behind the focus plane.
private func defocusCircle!{Multisampled: bool}(push: *const DepthOfFieldPush, at: S32x2, farLimit: f32)->f32
{
    var depth = 1.0_f32
    if Multisampled
    {
        let samples = Swag.Shader.texture2DMultisampled(TableSet, TextureTable, push.depth)
        for i in cast(s32, push.samples)
        {
            depth = Swag.min(depth, Swag.Shader.fetch(samples, at, i).x)
        }
    }
    else
    {
        depth = fetchTexel(push.depth, at).x
    }

    let inverseZ = depth < 1 ? (2 * depth - 1 + push.optics.z) / push.optics.w : 0
    return clamp(push.optics.x - push.optics.y * inverseZ, -BaseDefocusRadius, farLimit)
}

private groupshared var ApertureNear:   [64] F32x4
private groupshared var ApertureFar:    [64] F32x4
private groupshared var ApertureGuides: [64] F32x4

private struct ApertureFootprint
{
    color:            F32x4
    moment:           F32x2
    luminanceSquared: f32
    secondMoment:     f32
    radius:           f32
    area:             f32
}

private groupshared var NearApertureRows: [ApertureBlock] ApertureFootprint
private groupshared var FarApertureRows:  [ApertureBlock] ApertureFootprint
private groupshared var ApertureRanges:   [ApertureBlock] F32x4
private groupshared var NearCoverageRows: [ApertureBlock] F32x3

// Extended sources cover more of their block than highlights do. Their second
// moment integrates that footprint at the aperture edge, smoothing the block grid.
private func apertureEdge(center: F32x2, secondMoment: f32)->f32
{
    let variance = Swag.max(secondMoment - Swag.vecDot(center, center), 0)
    return clamp(Swag.sqrt(variance) * 1.7, MinApertureEdge, MaxApertureEdge)
}

private impl ApertureFootprint
{
    mtd add(color: F32x4, at: F32x2, radius, area: f32)
    {
        // The luminance moment locates a small light within the block. The coverage moment
        // keeps the area and radius independent of how bright that light is.
        let luminance = Swag.max(Swag.vecDot(color.xyz, Luminance), 0.015)
        let weight    = luminance * luminance * area
        .color            += color * area
        .moment           += at * weight
        .luminanceSquared += weight
        .secondMoment     += Swag.vecDot(at, at) * weight
        .radius           += radius * area
        .area             += area
    }

    mtd merge(row: ApertureFootprint)
    {
        .color            += row.color
        .moment           += row.moment
        .luminanceSquared += row.luminanceSquared
        .secondMoment     += row.secondMoment
        .radius           += row.radius
        .area             += row.area
    }

    mtd const store(cell: S32x2, color, guide: u32)->f32
    {
        let inverse = 1 / Swag.max(.area, 0.0001)
        let inverseLuminance = 1 / Swag.max(.luminanceSquared, 1e-10)
        let center  = .moment * inverseLuminance
        Swag.Shader.store(imageAt!{.Rgba16F}(color), cell, .color * inverse)
        Swag.Shader.store(imageAt!{.Rgba16F}(guide), cell, [.radius * inverse, .area, center.x, center.y])

        return apertureEdge(center, .secondMoment * inverseLuminance)
    }
}

private func sumApertureRow(row: s32)
{
    var front, back: ApertureFootprint
    var ranges:      F32x4
    var coverage:    F32x3
    for x in ApertureBlock
    {
        let lane            = row * ApertureBlock + x
        let guide           = ApertureGuides[lane]
        let nearArea        = guide.z * wideAperture(guide.x)
        let background      = guide.w - guide.z
        let farArea         = background * clamp(guide.y - (WideStart - 2), 0.0_f32, 1.0_f32)
        let position: F32x2 = [cast(f32, x), cast(f32, row)]
        if nearArea > 0
        {
            let color = ApertureNear[lane]
            front.add(color, position, guide.x, nearArea)
            coverage += cast(F32x3, [position.x, position.y, Swag.vecDot(position, position)]) * (color.w * nearArea)
        }

        if farArea > 0
        {
            back.add(ApertureFar[lane], position, guide.y, farArea)
        }

        ranges.x = Swag.max(ranges.x, guide.x < WideFull ? guide.x : 0)
        ranges.y = Swag.max(ranges.y, guide.x > WideStart ? guide.x : 0)
        let backgroundKind = background > 0 ? (guide.y < FocusedBackgroundLimit ? 2.0_f32 : 1.0_f32) : 0.0_f32
        ranges.z = Swag.max(ranges.z, backgroundKind)
        ranges.w = Swag.max(ranges.w, guide.y)
    }

    NearApertureRows[row] = front
    FarApertureRows[row]  = back
    ApertureRanges[row]   = ranges
    NearCoverageRows[row] = coverage
}

private func storeAperture(push: *const DepthOfFieldPush)
{
    var front  = NearApertureRows[0]
    var back   = FarApertureRows[0]
    var ranges = ApertureRanges[0]
    var coverage = NearCoverageRows[0]
    for i in 1 until ApertureBlock
    {
        front.merge(NearApertureRows[i])
        back.merge(FarApertureRows[i])
        ranges = Swag.max(ranges, ApertureRanges[i])
        coverage += NearCoverageRows[i]
    }

    let tile     = cast(S32x2, Swag.Shader.workgroupId().xy)
    let nearEdge = front.store(tile, push.wideNearColor, push.wideNearGuide)
    let farEdge  = back.store(tile, push.wideFarColor, push.wideFarGuide)
    // Highlights steer the radiance footprint. Foreground opacity follows the
    // geometry even when a brighter part of the block changes.
    let geometry = coverage / Swag.max(front.color.w, 0.0001)
    let coverageEdge = apertureEdge(geometry.xy, geometry.z)
    Swag.Shader.store(imageAt!{.Rgba16F}(push.nearCoverage), tile, [geometry.x, geometry.y, nearEdge, coverageEdge])

    // The far edge's sign marks wide far gathering. The near edge's sign marks
    // tiles with a focused background donor, without a separate guide fetch.
    let farTile = ranges.z > 0 ? (ranges.w > WideStart ? farEdge : -farEdge) : 0
    let nearTile = Swag.max(nearEdge, coverageEdge) * (ranges.z > 1 ? -1.0_f32 : 1.0_f32)
    Swag.Shader.store(imageAt!{.Rgba16F}(push.tiles), tile, [ranges.x, ranges.y, nearTile, farTile])
}

// Separates the two layers before filtering. Keep each layer's premultiplied scene alpha.
#[Swag.Shader.Compute(8, 8)]
func prepareDefocus!{Multisampled: bool}(push: DepthOfFieldPush)
{
    let lane = cast(s32, Swag.Shader.localInvocationIndex())
    let cell = cast(S32x2, Swag.Shader.globalInvocationId().xy)
    var nearValue, farValue, tileGuide: F32x4
    if Swag.vecAll(cell < push.size.zw)
    {
        var foreground, background: F32x4
        var fullRadius: F32x4
        var coverage, count, nearRadius, farRadius: f32
        let farLimit   = clamp(BaseDefocusRadius * cast(f32, push.size.y) / DefocusReferenceHeight, BaseDefocusRadius, ExtendedFarRadius)
        let outputSize = cast(F32x2, push.size.xy)
        let renderSize = push.mapping.xy
        let remapDepth = Swag.vecAny(outputSize != renderSize) or Swag.vecAny(push.mapping.zw != 0)
        for i in 4_s32
        {
            let at = cell * 2 + cast(S32x2, [i & 1, i / 2])
            if Swag.vecAny(at >= push.size.xy)
            {
                continue
            }

            var depthAt = at
            if remapDepth
            {
                let uv = (cast(F32x2, at) + 0.5) / outputSize + push.mapping.zw
                depthAt = Swag.min(Swag.max(cast(S32x2, Swag.floor(uv * renderSize)), 0), cast(S32x2, renderSize) - 1)
            }

            let radius = defocusCircle!{Multisampled}(ref push, depthAt, farLimit)
            fullRadius[i] = radius
            let weight = smoothstep(0.35, 1.1, -radius)
            let source = Swag.min(push.color.fetch(at), 65504)
            foreground += source * weight
            background += source * (1 - weight)
            coverage   += weight
            count      += 1
            nearRadius = Swag.max(nearRadius, weight > 0 ? -radius : 0)
            farRadius  = Swag.max(farRadius, radius)
        }

        // The gather reads a layer only when its coverage is positive.
        if coverage > 0
        {
            nearValue = foreground / Swag.max(coverage, 0.0001)
            Swag.Shader.store(imageAt!{.Rgba16F}(push.nearColor), cell, nearValue)
        }

        let backgroundCoverage = count - coverage
        if backgroundCoverage > 0
        {
            farValue = background / Swag.max(backgroundCoverage, 0.0001)
            Swag.Shader.store(imageAt!{.Rgba16F}(push.farColor), cell, farValue)
        }

        tileGuide = [nearRadius, farRadius, coverage * 0.25, count * 0.25]
        Swag.Shader.store(imageAt!{.Rgba16F}(push.circles), cell, [nearRadius, farRadius, coverage / count, 0])
        Swag.Shader.store(imageAt!{.Rgba16F}(push.fullCircles), cell, fullRadius)
    }

    ApertureNear[lane]   = nearValue
    ApertureFar[lane]    = farValue
    ApertureGuides[lane] = tileGuide
    Swag.Shader.workgroupBarrier()
    if lane < ApertureBlock
    {
        sumApertureRow(lane)
    }

    Swag.Shader.workgroupBarrier()
    if lane == 0
    {
        storeAperture(ref push)
    }
}

// A fixed disk avoids frame-to-frame noise. Subsets retain the disk's full extent.
private const DefocusDisk: [24] F32x2 = #run goldenDisk!{24}()

private groupshared var ReachableNearCircle:     u32
private groupshared var ReachableWideNearCircle: u32
private groupshared var ReachableBackground:     u32
private groupshared var NeedsBackground:         u32
private groupshared var NeedsWideFar:            u32
private groupshared var WideFrontGuides:         [25] F32x4
private groupshared var WideFrontColors:         [25] F32x4
private groupshared var WideFrontCoverage:       [25] F32x4
private groupshared var WideBackGuides:           [49] F32x4
private groupshared var WideBackColors:           [49] F32x4
private groupshared var WideBackEdges:            [49] f32

private struct ApertureSum
{
    color:  F32x4
    weight: f32
}

private func apertureWeight(offset: F32x2, radius, edge, area: f32)->f32
{
    let inner = radius - edge
    let outer = radius + edge
    let disk  = 1 - smoothstep(inner * inner, outer * outer, Swag.vecDot(offset, offset))
    return area * disk / (Pi * (radius * radius + edge * edge))
}

// Integrate coarse footprints over a disk. Every footprint has a continuous radial
// response, so a small bright source fills its aperture rather than lighting just a few taps.
private func gatherWide!{Foreground: bool}(push: *const DepthOfFieldPush, cell: S32x2, reach, centerRadius: f32, cacheRadius: s32)->ApertureSum
{
    let pad   = cast(s32, Swag.ceil(reach + MaxApertureEdge))
    let tile  = cast(S32x2, Swag.Shader.workgroupId().xy)
    let first = Swag.max(Swag.max(cell - pad, 0) / ApertureBlock, tile - cacheRadius)
    let last  = Swag.min(Swag.min(cell + pad, push.size.zw - 1) / ApertureBlock, tile + cacheRadius)
    var sum: ApertureSum
    for y in first.y to last.y
    {
        var rowFirst = first.x
        var rowLast  = last.x
        if cacheRadius > 2
        {
            // Bound this row by the closest point of its tiles to the receiver.
            let top        = y * ApertureBlock
            let separation = Swag.max(Swag.max(top - cell.y, cell.y - (top + ApertureBlock - 1)), 0)
            let rowPad     = cast(s32, Swag.ceil(Swag.sqrt(cast(f32, pad * pad - separation * separation))))
            rowFirst = Swag.max(rowFirst, Swag.max(cell.x - rowPad, 0) / ApertureBlock)
            rowLast  = Swag.min(rowLast, (cell.x + rowPad) / ApertureBlock)
        }

        for x in rowFirst to rowLast
        {
            let at       = cast(S32x2, [x, y])
            let relative = at - tile + cacheRadius
            let index    = relative.y * (2 * cacheRadius + 1) + relative.x
            let guide    = Foreground ? WideFrontGuides[index] : WideBackGuides[index]
            let order    = clamp(guide.x - centerRadius + (Foreground ? 1 : 2), 0.0_f32, 1.0_f32)
            if guide.y <= 0 or order <= 0
            {
                continue
            }

            let radius   = Foreground ? guide.x : Swag.min(centerRadius, guide.x)
            let position = cast(F32x2, cell - at * ApertureBlock)
            let area     = guide.y * order
            let edgeCap  = radius * 0.75
            if Foreground
            {
                let shape    = WideFrontCoverage[index]
                let light    = apertureWeight(position - guide.zw, radius, Swag.min(shape.z, edgeCap), area)
                let coverage = apertureWeight(position - shape.xy, radius, Swag.min(shape.w, edgeCap), area)
                if light > 0 or coverage > 0
                {
                    sum.color  += WideFrontColors[index] * cast(F32x4, [light, light, light, coverage])
                    sum.weight += coverage
                }
            }
            else
            {
                let weight = apertureWeight(position - guide.zw, radius, Swag.min(WideBackEdges[index], edgeCap), area)
                if weight > 0
                {
                    sum.color  += WideBackColors[index] * weight
                    sum.weight += weight
                }
            }
        }
    }

    return sum
}

private func diskStride(radius: f32)->s32 => radius < 3 ? 3 : radius < 6 ? 2 : 1

private func diskTexel(cell: S32x2, offset: F32x2, last: S32x2)->S32x2
{
    return Swag.min(Swag.max(cell + cast(S32x2, Swag.floor(offset + 0.5)), 0), last)
}

// A pair of similar focused samples straddling a silhouette can continue an edge
// through the gap. A shifted or blurred background needs the ordinary disk gather.
private func focusedPair(push: *const DepthOfFieldPush, cell, offset: S32x2)->ApertureSum
{
    let first = cell - offset
    let last  = cell + offset
    if Swag.vecAny(first < 0) or Swag.vecAny(last >= push.size.zw)
    {
        return {}
    }

    let donors     = Swag.max(fetchTexel(push.circles, first).yz, fetchTexel(push.circles, last).yz)
    let visibility = (1 - smoothstep(0.55, FocusedBackgroundLimit, donors.x)) * (1 - smoothstep(0.15, 0.5, donors.y))
    if visibility <= 0
    {
        return {}
    }

    let a          = fetchTexel(push.farColor, first)
    let b          = fetchTexel(push.farColor, last)
    let difference = a.xyz - b.xyz
    let brightness = a.xyz + b.xyz
    let variation  = Swag.vecDot(difference, difference) / Swag.max(Swag.vecDot(brightness, brightness), 0.000001)
    let weight     = visibility * (1 - smoothstep(0.0064, 0.0324, variation)) * (1 - smoothstep(0.05, 0.2, Swag.abs(a.w - b.w)))
    return {(a + b) * (0.5 * weight), weight}
}

private func focusedBackground(push: *const DepthOfFieldPush, cell: S32x2, reach: f32, result: *F32x4)->f32
{
    // Test the shorter spans first. Their endpoints are more likely to belong to
    // the same feature. Fixed spacings keep a focus pull from moving the samples.
    for i in 4_s32
    {
        let spacing = 2 + i * 3
        let support = smoothstep(cast(f32, spacing) - 0.8, cast(f32, spacing) + 0.2, reach)
        if support <= 0
        {
            break
        }

        let horizontal = focusedPair(push, cell, [spacing, 0])
        let vertical   = focusedPair(push, cell, [0, spacing])
        let weight     = horizontal.weight + vertical.weight
        if weight > 0.0001
        {
            deref result = (horizontal.color + vertical.color) / weight
            return Swag.max(horizontal.weight, vertical.weight) * support
        }
    }

    return 0
}

private func cacheFarAperture(push: *const DepthOfFieldPush, tile: S32x2, index: s32, edge: f32)
{
    var guide, color: F32x4
    if edge != 0
    {
        guide = fetchTexel(push.wideFarGuide, tile)
        color = fetchTexel(push.wideFarColor, tile)
    }

    WideBackGuides[index] = guide
    WideBackColors[index] = color
    WideBackEdges[index]  = Swag.abs(edge)
}

// Gathers a disk of each layer and finds how much of the background its foreground covers.
#[Swag.Shader.Compute(8, 8)]
func gatherDefocus(push: DepthOfFieldPush)
{
    let lane = cast(s32, Swag.Shader.localInvocationIndex())
    let tile = cast(S32x2, Swag.Shader.workgroupId().xy)
    if lane == 0
    {
        ReachableNearCircle     = 0
        ReachableWideNearCircle = 0
        ReachableBackground     = 0
        let range = fetchTexel(push.tiles, tile)
        NeedsBackground = Swag.max(range.x, range.y) > 0 ? 1 : 0
        NeedsWideFar    = range.w > 0 ? 1 : 0
    }

    Swag.Shader.workgroupBarrier()

    let farCacheRadius = push.size.y > DefocusReferenceHeight and push.optics.x > BaseDefocusRadius ? 3 : 2
    let tileExtent     = (push.size.zw + ApertureBlock - 1) / ApertureBlock

    // A tile whose aperture cannot reach this group cannot contribute foreground bokeh.
    if lane < 25
    {
        WideFrontGuides[lane] = [0, 0, 0, 0]
        WideFrontColors[lane] = [0, 0, 0, 0]
        WideFrontCoverage[lane] = [0, 0, 0, 0]
        let offset = cast(S32x2, [lane % 5, lane / 5]) - 2
        let at     = tile + offset
        var range: F32x4
        if Swag.vecAll(at >= 0) and Swag.vecAll(at < tileExtent)
        {
            range = fetchTexel(push.tiles, at)
            let separation = Swag.max(Swag.abs(offset) * 8 - 7, 0)
            let distance   = Swag.vecLength(cast(F32x2, separation))
            if range.x + 1 >= distance
            {
                discard Swag.Shader.atomicMax(ref ReachableNearCircle, cast #bit (u32, range.x))
            }

            // Share the coarse aperture samples across all 64 receivers of this workgroup.
            if range.y > 0 and range.y + Swag.abs(range.z) >= distance
            {
                discard Swag.Shader.atomicMax(ref ReachableWideNearCircle, cast #bit (u32, range.y))
                WideFrontGuides[lane] = fetchTexel(push.wideNearGuide, at)
                WideFrontColors[lane] = fetchTexel(push.wideNearColor, at)
                WideFrontCoverage[lane] = fetchTexel(push.nearCoverage, at)
            }

            if NeedsBackground != 0 and range.w != 0 and BaseDefocusRadius + 1 >= distance
            {
                let focus = range.z < 0 ? FocusedBackgroundBit : 0_u32
                discard Swag.Shader.atomicOr(ref ReachableBackground, BackgroundBit | focus)
            }
        }

        if NeedsWideFar != 0
        {
            let relative = offset + farCacheRadius
            cacheFarAperture(ref push, at, relative.y * (2 * farCacheRadius + 1) + relative.x, range.w)
        }
    }
    else if NeedsWideFar != 0 and farCacheRadius == 3 and lane < 49
    {
        // Fill the extra ring only for wide background bokeh at high resolution.
        // The first 14 slots cover the top and bottom rows, the rest the two sides.
        let ring   = lane - 25
        let index  = ring < 14 ? (ring < 7 ? ring : ring + 35) : ((ring - 14) / 2 + 1) * 7 + (ring & 1) * 6
        let at     = tile + cast(S32x2, [index % 7, index / 7]) - 3
        let edge   = Swag.vecAll(at >= 0) and Swag.vecAll(at < tileExtent) ? fetchTexel(push.tiles, at).w : 0
        cacheFarAperture(ref push, at, index, edge)
    }

    Swag.Shader.workgroupBarrier()
    let cell = cast(S32x2, Swag.Shader.globalInvocationId().xy)
    if Swag.vecAny(cell >= push.size.zw)
    {
        return
    }

    let center           = fetchTexel(push.circles, cell).xyz
    let nearReach        = cast #bit (f32, ReachableNearCircle)
    let wideNearReach    = cast #bit (f32, ReachableWideNearCircle)
    let behindForeground = center.z > 0.5
    let farReach         = behindForeground ? Swag.max(center.x, center.y) : center.y
    var nearSum:   ApertureSum
    var farResult: F32x4 = [0, 0, 0, -1]
    if nearReach >= 0.5
    {
        let stride     = diskStride(nearReach)
        let areaPerTap = nearReach * nearReach / cast(f32, 24 / stride)
        var foreground: F32x4
        var nearWeight: f32
        var i          = 0_s32
        while i < 24
        {
            let offset = DefocusDisk[i] * nearReach
            let at     = diskTexel(cell, offset, push.size.zw - 1)
            let donor  = fetchTexel(push.circles, at).xyz

            // A foreground sample contributes only inside its own aperture. Normalize by its
            // disk area so wide blurs do not add energy or dark halos.
            let nearDisk  = clamp(donor.x - Swag.vecLength(offset) + 0.5, 0.0_f32, 1.0_f32)
            let nearOrder = clamp(donor.x - center.x + 1, 0.0_f32, 1.0_f32)
            let front     = nearDisk * nearOrder * donor.z * (1 - wideAperture(donor.x)) / Swag.max(donor.x * donor.x, 0.5)
            if front > 0
            {
                foreground += fetchTexel(push.nearColor, at) * front
                nearWeight += front
            }

            i += stride
        }

        nearSum = {foreground * areaPerTap, nearWeight * areaPerTap}
    }

    if wideNearReach > 0
    {
        let wide = gatherWide!{true}(ref push, cell, wideNearReach, center.x, 2)
        nearSum.color  += wide.color
        nearSum.weight += wide.weight
    }

    // Sample the far disk at its own radius even beside much wider foreground bokeh.
    let useWideFar = behindForeground ? 0 : wideAperture(farReach)
    var focused: F32x4
    var focusConfidence: f32
    if behindForeground and farReach >= 2 and (ReachableBackground & FocusedBackgroundBit) != 0
    {
        focusConfidence = focusedBackground(ref push, cell, farReach, ref focused)
    }

    if focusConfidence < 1 and farReach >= 0.5 and useWideFar < 1 and (not behindForeground or ReachableBackground != 0)
    {
        // Crossfade the normalized disk subsets without fetching shared taps twice.
        let sparse  = farReach < 4
        let blend   = sparse ? smoothstep(2.4, 3.6, farReach) : smoothstep(5.3, 6.7, farReach)
        let mixed   = blend > 0 and blend < 1
        let stride  = mixed ? 1 : diskStride(farReach)
        let oldPart = (1 - blend) * (sparse ? 3 : 2)
        let newPart = blend * (sparse ? 2 : 1)
        var background: F32x4
        var farWeight:  f32
        var i = 0_s32
        while i < 24
        {
            let tap = i
            i += stride
            var share = 1.0_f32
            if mixed
            {
                let even = (tap & 1) == 0
                let outgoing = sparse ? tap % 3 == 0 : even
                share = (outgoing ? oldPart : 0) + (not sparse or even ? newPart : 0)
                if share <= 0
                {
                    continue
                }
            }

            let offset = DefocusDisk[tap] * farReach
            let at     = diskTexel(cell, offset, push.size.zw - 1)
            let donor  = fetchTexel(push.circles, at).xyz

            // Focused donors cannot bleed into a defocused background. Under blurred foreground,
            // gather visible background to fill in the part of its silhouette the lens uncovers.
            let farDisk  = clamp(Swag.min(center.y, donor.y) - Swag.vecLength(offset) + 0.5, 0.0_f32, 1.0_f32)
            let farOrder = clamp(donor.y - center.y + 1, 0.0_f32, 1.0_f32)
            let back     = share * (1 - donor.z) * (behindForeground ? 1 : farDisk * farOrder)
            if back > 0
            {
                background += fetchTexel(push.farColor, at) * back
                farWeight  += back
            }
        }

        if farWeight > 0.0001
        {
            farResult = background / farWeight
        }
    }

    if focusConfidence > 0
    {
        farResult = farResult.w < 0 ? focused : mix(farResult, focused, focusConfidence)
    }

    if useWideFar > 0
    {
        let wide = gatherWide!{false}(ref push, cell, farReach, center.y, farCacheRadius)
        if wide.weight > 0.0001
        {
            let value = wide.color / wide.weight
            farResult = farResult.w < 0 ? value : mix(farResult, value, useWideFar)
        }
    }

    let opaqueForeground = wideNearReach > 0 and center.z >= 0.99 and ReachableBackground == 0
    let normalization    = Swag.max(nearSum.weight, opaqueForeground ? 0.0001_f32 : 1.0_f32)
    Swag.Shader.store(imageAt!{.Rgba16F}(push.nearBlur), cell, nearSum.color / normalization)
    Swag.Shader.store(imageAt!{.Rgba16F}(push.farBlur), cell, farResult)
}

// Upsamples the layers, limiting background filtering by full-resolution depth.
#[Swag.Shader.Compute(8, 8)]
func composeDefocus(push: DepthOfFieldPush)
{
    let cell = cast(S32x2, Swag.Shader.globalInvocationId().xy)
    if Swag.vecAny(cell >= push.size.xy)
    {
        return
    }

    let source     = Swag.min(push.color.fetch(cell), 65504)
    var base       = source
    var sharpShare = 1.0_f32
    let halfCell   = cell / 2
    let phase      = cell & 1
    let fullRadius = fetchTexel(push.fullCircles, halfCell)
    let circle     = fullRadius[phase.x + phase.y * 2]
    let halfAt     = (cast(F32x2, cell) + 0.5) * 0.5
    let foreground = Sampled{push.nearBlur}.sample(push.linearSampler, halfAt / cast(F32x2, push.size.zw))
    let blur       = smoothstep(0.35, 1.1, Swag.abs(circle))
    if blur > 0
    {
        // Adjacent output pixels are one quarter or three quarters across the pair of taps.
        let lower = halfCell + phase - 1
        let ratio = 0.75 - cast(F32x2, phase) * 0.5
        var sum:   F32x4
        var total: f32
        for i in 4_s32
        {
            let offset = cast(S32x2, [i & 1, i / 2])
            let at     = Swag.min(Swag.max(lower + offset, 0), push.size.zw - 1)
            let tap    = fetchTexel(push.farBlur, at)
            if tap.w < 0
            {
                continue
            }

            let bilinear = Swag.vecSelect(offset != 0, ratio, 1 - ratio)
            var weight   = bilinear.x * bilinear.y
            if circle > 0
            {
                weight *= clamp(fetchTexel(push.circles, at).y - circle + 1, 0.0_f32, 1.0_f32)
            }

            sum   += tap * weight
            total += weight
        }

        if total > 0.0001
        {
            base       = mix(base, sum / total, blur)
            sharpShare = 1 - blur
        }
        else if circle < -WideStart and foreground.w > 0.01
        {
            // Hidden background cannot be restored here. Use the filtered foreground
            // rather than leaking detail from the sharp sample beneath it.
            let covered = blur * wideAperture(-circle)
            base.xyz   = mix(base.xyz, foreground.xyz * (base.w / foreground.w), covered)
            sharpShare = 1 - covered
        }
    }

    let uncovered = 1 - clamp(foreground.w, 0.0_f32, 1.0_f32)
    if push.sharpness > 0 and sharpShare > 0 and uncovered > 0 and source.w > 0
    {
        // Only the original color can carry resolved detail. Aperture samples, including
        // foreground coverage, must never enter the sharpening filter.
        let sharpened = sharpenColor(push.color, cell, push.size.xy - 1, source, push.sharpness)
        base.xyz += (sharpened - source.xyz) * sharpShare
    }

    let result = foreground + base * uncovered
    Swag.Shader.store(push.outputColor.image(), cell, result)
}
