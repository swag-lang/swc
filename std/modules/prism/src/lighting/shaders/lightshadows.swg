#global internal
#global namespace Shading

// The shadows of the lights, from the maps of an atlas.
//
// A light with a size casts a shadow whose edge gets softer away from the caster: the casters found around a point tell how wide.

// One view of the shadow atlas.
struct ShadowView
{
    toView:        Columns4x4     // From the world to the atlas and its depth.
    rect:          F32x4          // Of the view in the atlas.
    texelSize:     f32            // Meters of a texel, at one meter from the light in perspective.
    isPerspective: f32
    offset:        f32       // Of a receiver along its normal, in texels.
    margin:        f32       // Border where a cascade gives way to the next one, zero for none.
    toDistance:    F32x2     // Scale and bias from a depth to a distance from the light, or to its inverse in perspective.
    filter:        U32x2     // Light that thin casters let through and its sampler, zero for none.
    second:        U32x4     // Their second layer in X.
}

#assert(#sizeof(ShadowView) == 8 * 16)

// The depths where a receiver looks for its casters.
struct ShadowMap
{
    depths:   u32
    comparer: u32     // Sampler that compares, then a plain one.
    sampler:  u32
    limits:   F32x4     // One over the size, the size, the filter radius and the widest soft filter, in texels.
}

// Brings the classic shadow back to full light as its configured distance runs out.
func fadeCascadeShadow!{T}(lit: T, depth, start, end: f32)->T
{
    if start > 0 and depth > start
    {
        return lit + (1 - lit) * smoothstep(start, end, depth)
    }

    return lit
}

// A surface that receives a shadow.
struct ShadowSurface
{
    place, normal: F32x3
    dx, dy:        F32x3     // How the place changes from a pixel to the next ones.
    depth:         f32       // In front of the camera.
}

// A receiver in a shadow map.
struct ShadowReceiver
{
    at:            F32x3          // In the map, then its depth.
    rect:          F32x4          // That holds what it may read.
    toView:        Columns4x4     // From the world to the map.
    texelSize:     f32            // Meters of a texel, at one meter from the light in perspective.
    toDistance:    F32x2          // As [[ShadowView.toDistance]].
    isPerspective: bool
}

// Points of a disk, along the golden angle. Every receiver has the same ones, so that a moving camera does not change what they read.
private const DiskPoints = 16_u32
private const ShadowDisk: [DiskPoints] F32x2 = #run goldenDisk!{DiskPoints}()

// Weight that a search finds when all its points are behind casters, but for their rounding.
const Umbra = 15.999_f32

// Returns the depths of a plane over the four texels of a gather, from the one over the first of them.
private func planeDepths(depth: f32, slope: F32x2)->F32x4 => cast(F32x4, [slope.y, slope.x + slope.y, slope.x, 0]) + depth

// Returns the weights of the texels of a gather between which a point is, at `f` from the first one.
func tapWeights(f: F32x2)->F32x4 => [(1 - f.x) * f.y, f.x * f.y, f.x * (1 - f.y), (1 - f.x) * (1 - f.y)]

// Returns the weight of the texels that are not in front of a receiver.
func litWeight(receiver, depths, weights: F32x4)->f32 => Swag.vecReduceAdd(Swag.vecSelect(depths >= receiver, weights, splat4(0)))

impl LightRecord
{
    // Returns the radius that stands for the surface of the light in a soft shadow: meters, the tangent of the angular radius of the sun,
    // or zero.
    mtd const shadowRadius()->f32
    {
        switch .shape()
        {
        case .Directional: return .axisY.w > 0 ? .axisX.w / .axisY.w : 0
        case .Tube:        return 0.5 * (.axisX.w + .axisY.w)
        case .Rect:        return Swag.sqrt(4 * .axisX.w * .axisY.w / Pi)
        default:           return .axisX.w
        }
    }
}

impl ShadowMap
{
    // Returns the depths of the four texels from `first` on.
    //
    // The coordinates name the corner that they share, so that the rounding of the sampler cannot choose other ones than their weights.
    mtd const gather(first: F32x2)->F32x4 => Swag.Shader.gather(textureAt(.depths), samplerAt(.sampler), (first + 1) / .limits.y)

    // Returns the share of the light that passes at `uv`, where each of the four texels around has the depth of the plane of the receiver.
    mtd const compare(uv: F32x2, receiver: F32x3, slope: F32x2)->f32
    {
        if Swag.vecAll(slope == 0)
        {
            return Swag.Shader.sampleCompare(textureAt(.depths), samplerAt(.comparer), uv, receiver.z)
        }

        let position = uv * .limits.y - 0.5
        let base     = Swag.floor(position)
        let f        = position - base
        let first    = receiver.z + Swag.vecDot(slope, (uv - receiver.xy) * .limits.y - f)
        return litWeight(planeDepths(first, slope), .gather(base), tapWeights(f))
    }

    // Compares four texels, with a weight for each column and each row.
    private mtd const compareBlock(first: F32x2, depth: f32, slope, across, down: F32x2)->f32
    {
        return litWeight(planeDepths(depth, slope), .gather(first), across.xyyx * down.yyxx)
    }

    // Returns the mean of nine comparisons a texel apart, that share sixteen texels: each inner one has a weight of one on each axis.
    // `magnification` goes from their mean to the one in the center.
    private mtd const compareNine(receiver: F32x3, slope: F32x2, magnification: f32)->f32
    {
        if magnification == 1
        {
            return .compare(receiver.xy, receiver, slope)
        }

        let position = receiver.xy * .limits.y - 0.5
        let cell     = Swag.floor(position)
        let f        = position - cell
        let base     = cell - 1
        let first    = receiver.z - Swag.vecDot(slope, 1 + f)
        let step     = slope * 2
        let low      = 1 - f
        let left     = mix(cast(F32x2, [low.x, 1]), cast(F32x2, [0, 3 * low.x]), magnification)
        let right    = mix(cast(F32x2, [1, f.x]), cast(F32x2, [3 * f.x, 0]), magnification)
        let lower    = mix(cast(F32x2, [low.y, 1]), cast(F32x2, [0, 3 * low.y]), magnification)
        let upper    = mix(cast(F32x2, [1, f.y]), cast(F32x2, [3 * f.y, 0]), magnification)
        let sum      = .compareBlock(base, first, slope, left, lower) +
                       .compareBlock(base + cast(F32x2, [2, 0]), first + step.x, slope, right, lower) +
                       .compareBlock(base + cast(F32x2, [0, 2]), first + step.y, slope, left, upper) +
                       .compareBlock(base + 2, first + step.x + step.y, slope, right, upper)
        return sum / 9
    }

    // Does the same at a single depth, where the sampler can sum each group of four texels.
    private mtd const compareFlat(receiver: F32x3)->f32
    {
        let position = receiver.xy * .limits.y - 0.5
        let cell     = Swag.floor(position)
        let f        = position - cell
        let near     = 2 - f
        let far      = 1 + f
        let center   = cell + 0.5
        let low      = (center - 1 + 1 / near) * .limits.x
        let high     = (center + 1 + f / far) * .limits.x
        let atlas    = textureAt(.depths)
        let comparer = samplerAt(.comparer)
        let lower    = near.x * Swag.Shader.sampleCompare(atlas, comparer, low, receiver.z) + far.x * Swag.Shader.sampleCompare(atlas, comparer, [high.x, low.y], receiver.z)
        let upper    = near.x * Swag.Shader.sampleCompare(atlas, comparer, [low.x, high.y], receiver.z) + far.x * Swag.Shader.sampleCompare(atlas, comparer, high, receiver.z)
        return (lower * near.y + upper * far.y) / 9
    }
}

impl ShadowReceiver
{
    // Returns the distance to the light of what the map has at each depth.
    private mtd const distances(depths: F32x4)->F32x4
    {
        let line = .toDistance.x * depths + .toDistance.y
        return .isPerspective ? 1 / Swag.max(line, splat4(1e-6)) : line
    }

    private mtd const distance(depth: f32)->f32
    {
        let line = .toDistance.x * depth + .toDistance.y
        return .isPerspective ? 1 / line : line
    }

    // Returns the radius in texels of the penumbra of a caster at the distance `blocker`, on a receiver at the distance `receiver`, for a
    // light of radius `radius`: see [[LightRecord.shadowRadius]]. In perspective, it is the disk of the light seen from the receiver
    // through the plane of the caster.
    mtd const penumbra(receiver, blocker, radius: f32)->f32
    {
        let spread = Swag.max(receiver - blocker, 0) * radius
        return .isPerspective ? spread / (Swag.max(blocker, 1e-6) * .texelSize * Swag.max(receiver, 1e-6)) : spread / .texelSize
    }

    // Returns how the depth of a surface changes from a texel to the next one, in a map of `size` texels without perspective.
    mtd const slope(size: f32, surface: *const ShadowSurface)->F32x2
    {
        return .orthographicSlope(size, surface.normal, turn(.toView, surface.dx), turn(.toView, surface.dy))
    }

    // Does the same from the derivatives of the surface in the map, or its normal without any. The slope of a plane seen on edge is
    // limited.
    private mtd const orthographicSlope(size: f32, normal, dx, dy: F32x3)->F32x2
    {
        let meters: F32x3 = [.texelSize * size, .texelSize * size, .toDistance.x]
        var plane         = Swag.vecCross(dx * meters, dy * meters)
        if Swag.vecDot(plane, plane) <= 0
        {
            plane = turn(.toView, normal) * meters
        }

        let inverse = plane.z / Swag.max(plane.z * plane.z, Swag.max(0.01 * Swag.vecDot(plane, plane), 1e-30))
        return -plane.xy * (.texelSize / .toDistance.x * inverse)
    }

    // Finds the casters on a disk of `radius` texels: the sum of their distances, then their weight, which is [[DiskPoints]] when they
    // cover it all.
    mtd const findCasters(map: *const ShadowMap, slope: F32x2, radius: f32)->F32x2
    {
        let low     = .rect.xy + 0.5 * map.limits.x
        let high    = .rect.zw - 0.5 * map.limits.x
        var casters = splat2(0)
        for point in ShadowDisk
        {
            let uv       = clamp(.at.xy + point * (map.limits.x * radius), low, high)
            let position = uv * map.limits.y - 0.5
            let base     = Swag.floor(position)
            let f        = position - base
            let depths   = map.gather(base)

            // Compare each depth before its weight: a mean of depths would be that of a caster that does not exist.
            let first   = .at.z + Swag.vecDot(slope, (uv - .at.xy) * map.limits.y - f)
            let weights = Swag.vecSelect(depths >= planeDepths(first, slope), splat4(0), tapWeights(f))
            casters += cast(F32x2, [Swag.vecDot(.distances(depths), weights), Swag.vecReduceAdd(weights)])
        }

        return casters
    }

    // Returns the share of the light that passes the opaque casters. `radius` is that of [[LightRecord.shadowRadius]].
    mtd const opaqueVisibility!{IsPunctual: bool}(map: *const ShadowMap, surface: *const ShadowSurface, radius: f32)->f32
    {
        // The footprint of the receiver decides of the taps in each map, so that a cascade that slides over it does not change them.
        let texel         = map.limits.x
        let least         = map.limits.z
        let widest        = map.limits.w
        let low           = .rect.xy + texel * 0.5
        let high          = .rect.zw - texel * 0.5
        let isSoft        = radius > 0 and widest > least
        var taps          = splat2(least)
        var magnification = 0.0_f32
        var slope         = splat2(0)
        if not .isPerspective
        {
            let dx = turn(.toView, surface.dx)
            let dy = turn(.toView, surface.dy)
            slope = .orthographicSlope(map.limits.y, surface.normal, dx, dy)

            // A pixel can cover many texels on a surface that goes away. Filter its footprint: a point would show the fine pattern of the
            // casters. Where it covers less than a texel, the comparison in the center is enough, and it takes over progressively.
            let half = 0.5 * map.limits.y * (Swag.abs(dx.xy) + Swag.abs(dy.xy))
            let span = 2 * Swag.max(half.x, half.y)
            if least == 1 and span > 0
            {
                magnification = 1 - smoothstep(0.125, 0.625, span)
            }

            taps = clamp(half, splat2(least), splat2(Swag.max(least, 8)))
        }
        else
        {
            // Light that grazes a surface crosses many depths within the taps of even the narrowest filter.
            //
            // The projection of both tangents has the same divisor, and a triangle is flat in the depth of the map. Its correction is
            // limited to ten texels along the axis of the light.
            let dx    = transform(.toView, withAlpha(surface.dx, 0))
            let dy    = transform(.toView, withAlpha(surface.dy, 0))
            let plane = Swag.vecCross(dx.xyz - .at * dx.w, dy.xyz - .at * dy.w)
            let limit = splat2(10 * .texelSize * Swag.abs(.at.z + .toDistance.y / .toDistance.x))
            if Swag.abs(plane.z) > 1e-20
            {
                slope = clamp(-plane.xy * (texel / plane.z), -limit, limit)
            }
        }

        var softWeight, soft: f32
        #static if not IsPunctual
        {
            if isSoft and widest > Swag.min(taps.x, taps.y)
            {
                // The casters are not farther than the penumbra of one at the near plane, nor than the widest filter.
                let receiver = .distance(.at.z)
                let nearest  = .isPerspective ? 1 / .toDistance.y : .toDistance.y
                let search   = clamp(.penumbra(receiver, nearest, radius), 1.0_f32, widest)
                let casters  = .findCasters(map, slope, search)
                let found    = casters.y

                // The search can miss a near edge. The narrow filter stays until the penumbra is wider, then gives way over one texel.
                let blurred = splat2(.penumbra(receiver, casters.x / Swag.max(found, 1e-6), radius))
                let size    = mix(taps, clamp(blurred, taps, Swag.max(taps, splat2(widest))), Swag.min(found, 1))

                // When casters cover the whole search, a filter that spans most of it is in their umbra. A narrower one can still find a
                // hole between the points of the search.
                if found >= Umbra and
                   Swag.min(size.x, size.y) >= 0.5 * search and
                   Swag.max(size.x, size.y) <= search
                {
                    return 0
                }

                let growth = size - taps
                softWeight = smoothstep(0, 1, Swag.max(growth.x, growth.y))
                if softWeight > 0
                {
                    if Swag.vecAll(size == search)
                    {
                        // The same points at the same depths: the search already has the answer.
                        soft = clamp(1 - found / cast(f32, DiskPoints), 0.0_f32, 1.0_f32)
                    }
                    else
                    {
                        // A map is never that small, but the compiler does not know: sixteen copies would double the code of the pass.
                        let turns = Swag.min(cast(u32, map.limits.y), DiskPoints)
                        for i in turns
                        {
                            let point = ShadowDisk[i]
                            soft += map.compare(clamp(.at.xy + point * size * texel, low, high), .at, slope)
                        }

                        soft /= cast(f32, DiskPoints)
                    }

                    if softWeight >= 1
                    {
                        return soft
                    }
                }
            }
        }

        var lit: f32
        if Swag.vecAll(taps == 1) and
           Swag.vecAll(.at.xy - texel >= low) and
           Swag.vecAll(.at.xy + texel <= high)
        {
            lit = .isPerspective and Swag.vecAll(slope == 0) ? map.compareFlat(.at) : map.compareNine(.at, slope, magnification)
        }
        else
        {
            for y in -1_s32 to 1
            {
                for x in -1_s32 to 1
                {
                    lit += map.compare(clamp(.at.xy + cast(F32x2, [cast(f32, x), cast(f32, y)]) * taps * texel, low, high), .at, slope)
                }
            }

            lit /= 9
        }

        return mix(lit, soft, softWeight)
    }
}

// Returns the light that the thin casters of a view let through to a receiver at the depth `depth`. One sample has the tint and the depth
// of a sheet, weighted by its coverage.
func filteredLight(texture, sampler: u32, uv: F32x2, depth: f32)->F32x3
{
    let texel      = sampleTexture(texture, sampler, uv)
    let absorption = (texel.x + texel.y + texel.z) / 3

    // The depth of the sheet itself can differ by a step of a half float.
    return texel.w > (1 - depth) * absorption * 1.002 ? 1 - texel.xyz : splat3(1)
}

impl SceneLights
{
    private mtd const shadowView(index: u32)->*const ShadowView => cast(*const ShadowView, ref .texels()[.header().sections.y + index * 8])

    // Finds the light that passes the casters of the view `index` of the atlas, for a surface at `distance` from the light.
    // `directionalTexel` is the size of a texel for a directional light, whose cascades all move the receiver as far. Returns the share of
    // the view that this light counts for, zero when the surface is outside.
    private mtd const viewVisibility!{IsDirectional: bool, IsPunctual: bool, HasFilters: bool}(index: u32, surface: *const ShadowSurface, distance, radius, directionalTexel: f32, lit: *F32x3)->f32
    {
        let view      = .shadowView(index)
        let texelSize = IsDirectional ? directionalTexel : view.texelSize * distance
        let clip      = transform(view.toView, withAlpha(surface.place + surface.normal * (texelSize * view.offset), 1))
        if clip.w <= 0 or clip.z < 0 or clip.z > clip.w
        {
            return 0
        }

        // The view is read once, not at each of its tests.
        let rect = view.rect
        let at   = clip.xyz / clip.w
        if Swag.vecAny(at.xy < rect.xy) or Swag.vecAny(at.xy > rect.zw)
        {
            return 0
        }

        var coverage = 1.0_f32
        if view.margin > 0
        {
            let edge = Swag.min(at.xy - rect.xy, rect.zw - at.xy)
            coverage = smoothstep(view.margin, view.margin + (rect.z - rect.x) * 0.075, Swag.min(edge.x, edge.y))
            if coverage <= 0
            {
                return 0
            }
        }

        let header   = .header()
        let map      = ShadowMap{header.textures.x, header.textures.z, header.textures.w, header.shadow}
        let receiver = ShadowReceiver{at, rect, view.toView, view.texelSize, view.toDistance, not IsDirectional}
        let opaque   = receiver.opaqueVisibility!{IsPunctual}(ref map, surface, radius)
        var result   = splat3(opaque)
        if HasFilters and opaque > 0 and view.filter.x != 0
        {
            let uv     = (at.xy - rect.xy) / (rect.zw - rect.xy)
            let second = view.second.x
            result *= filteredLight(view.filter.x, view.filter.y, uv, at.z)
            if second != 0
            {
                result *= filteredLight(second, view.filter.y, uv, at.z)
            }
        }

        deref lit = result
        return coverage
    }

    // Returns the light that passes the casters of the cascades of a directional light: the finest one that holds the surface, then the
    // next ones where it ends.
    private mtd const cascadeVisibility!{IsPunctual: bool, HasFilters: bool}(light: *const LightRecord, surface: *const ShadowSurface, radius: f32)->F32x3
    {
        let header = .header()
        let count  = light.shadowViewCount()
        let end    = header.splits[light.shadows.y][count - 1]
        if surface.depth > end
        {
            return splat3(1)
        }

        let texel      = .shadowView(light.shadow).texelSize
        var visibility = splat3(0)
        var remaining  = 1.0_f32
        for cascade in count
        {
            if remaining <= 0
            {
                break
            }

            var lit: F32x3
            let coverage = .viewVisibility!{true, IsPunctual, HasFilters}(light.shadow + cascade, surface, 1, radius, texel, ref lit)
            visibility += lit * (remaining * coverage)
            remaining  *= 1 - coverage
        }

        return fadeCascadeShadow(visibility + remaining, surface.depth, header.cascadeFade[light.shadows.y], end)
    }

    // Returns the light of a local light that passes its casters. All but a spot have a view for each face of a cube that they light.
    private mtd const localVisibility!{IsPunctual: bool, HasFilters: bool}(light: *const LightRecord, surface: *const ShadowSurface, radius: f32)->F32x3
    {
        let away = surface.place - light.position.xyz
        let size = Swag.abs(away)
        let spot = light.shape() == .Spot
        let mask = spot ? 1_u32 : light.shadows.y
        var faces = 1_u32
        var major, start: f32
        if not spot
        {
            let axis = size.x >= size.y and size.x >= size.z ? 0_u32 : size.y >= size.z ? 1 : 2
            let face = axis * 2 + cast(u32, away[axis] <= 0)
            faces = 1_u32 << face
            if (mask & faces) == 0
            {
                return splat3(1)
            }

            major = size[axis]
            let minor = axis == 0 ? Swag.max(size.y, size.z) : axis == 1 ? Swag.max(size.x, size.z) : Swag.max(size.x, size.y)

            // The projections overlap in their filter guards. Blend only the
            // nearest texels around a join, including both neighbors at a corner.
            if minor > major * 0.95
            {
                let view  = light.shadow + Swag.countOnes(mask & (faces - 1))
                let width = major * Swag.min(1.5 * .shadowView(view).texelSize, 0.05)
                start = major - width
                for other in 3_u32 where other != axis and size[other] > start
                {
                    let adjacent = other * 2 + cast(u32, away[other] <= 0)
                    faces |= mask & (1_u32 << adjacent)
                }
            }
        }

        let single   = (faces & (faces - 1)) == 0
        let distance = Swag.sqrt(Swag.vecDot(away, away))
        var result: F32x3
        var weight: f32
        while faces != 0
        {
            let face = Swag.trailingZeros(faces)
            let bit  = 1_u32 << face
            let view = light.shadow + Swag.countOnes(mask & (bit - 1))
            var lit: F32x3
            let coverage = .viewVisibility!{false, IsPunctual, HasFilters}(view, surface, distance, radius, 0, ref lit)
            if single
            {
                return coverage > 0 ? lit : splat3(1)
            }

            if coverage > 0
            {
                let share = smoothstep(start, major, size[face / 2])
                result += lit * share
                weight += share
            }

            faces ^= bit
        }

        return weight > 0 ? result / weight : splat3(1)
    }

    // Samples opaque directional casters at a projected light entry point. The
    // bilinear comparison filters the map over one texel without tracing a penumbra.
    mtd const directionalPointVisibility(slot: u32, place: F32x3)->f32
    {
        let header      = .header()
        let directional = header.directional[slot]
        if directional.w != 0
        {
            let pages = ShadowPages{.descriptor, directional.w}
            var lit: f32
            if pages.pointVisibility(place, pages.shadow().levelAt(place), header.textures.w, ref lit)
            {
                return lit
            }
        }

        let count = directional.z
        if count == 0
        {
            return 1
        }

        let depth = Swag.vecDot(withAlpha(place, 1), header.viewDepth)
        let end   = header.splits[slot][count - 1]
        if depth > end
        {
            return 1
        }

        let texel = header.shadow.x
        let bias  = .shadowView(directional.y).texelSize
        for cascade in count
        {
            let view  = .shadowView(directional.y + cascade)
            let clip  = transform(view.toView, [place.x, place.y + bias * view.offset, place.z, 1])
            if clip.w <= 0 or clip.z < 0 or clip.z > clip.w
            {
                continue
            }

            let at = clip.xyz / clip.w
            if Swag.vecAny(at.xy < view.rect.xy + view.margin) or Swag.vecAny(at.xy > view.rect.zw - view.margin)
            {
                continue
            }

            let uv  = clamp(at.xy, view.rect.xy + 0.5 * texel, view.rect.zw - 0.5 * texel)
            let lit = Swag.Shader.sampleCompare(textureAt(header.textures.x), samplerAt(header.textures.z), uv, at.z)
            return fadeCascadeShadow(lit, depth, header.cascadeFade[slot], end)
        }

        return 1
    }

    // Returns the share of the light that reaches a surface past the casters, one for a light without a shadow. A directional light reads
    // its pages first, and the cascades where no drawn page holds the surface. `HasMarks` asks for the pages of a surface that no depth
    // marks, as a transparent one.
    mtd const casterVisibility!{IsDirectional: bool, IsPunctual: bool, HasFilters: bool, HasMarks: bool, ClassicOnly: bool = false}(light: *const LightRecord, surface: *const ShadowSurface)->F32x3
    {
        let radius = IsPunctual ? 0.0_f32 : light.shadowRadius()
        #static if IsDirectional and not ClassicOnly
        {
            let record = .header().directional[light.shadows.y].w
            if record != 0
            {
                let pages = ShadowPages{.descriptor, record}
                if HasMarks and pages.shadow().marks != 0
                {
                    PageMarks.ofLight(pages.shadow().marks, light.shadows.y).markSurface(pages, surface.place, pages.shadow().levelAt(surface.place))
                }

                var lit: F32x3
                if pages.visibility!{IsPunctual, HasFilters}(surface, radius, ref lit)
                {
                    return lit
                }
            }
        }

        if light.shadow == NoShadowView
        {
            return splat3(1)
        }

        #static if IsDirectional
        {
            return .cascadeVisibility!{IsPunctual, HasFilters}(light, surface, radius)
        }
        else
        {
            return .localVisibility!{IsPunctual, HasFilters}(light, surface, radius)
        }
    }
}
