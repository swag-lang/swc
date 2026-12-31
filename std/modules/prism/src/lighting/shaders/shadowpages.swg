#global internal
#global namespace Shading

// The shadows of the directional lights from the pages of [[Prism.VirtualShadowMaps]], drawn around the camera.
//
// A level of texels 2^(exponent + level) meters wide covers a window of pages around the camera. Each page is drawn into a tile of a pool,
// with a border on each side, so that a filter inside of it reads real depths past the page.

private const NoPages      = 0xFFFFFFFF_u32     // Table of a level without a page.
private const PagesAcross  = 128_s32
private const PageTexels   = 128.0_f32
private const PageBorder   = 8.0_f32
private const PageInterior = 112.0_f32
private const SoftTexels   = PageBorder - 2     // Widest soft filter within the border of a page.

// What the light data says of the pages of a light. Its windows follow, one by level, then its tables.
struct PagedShadow
{
    axisX, axisY: F32x4     // Give the place of a point in the space of the light, in meters.
    axisZ:        F32x4     // Gives its depth from zero to one.
    eye:          F32x4     // Camera, then the footprint of a pixel by meter of distance, or minus the one of every pixel.
    exponent:     s32       // Of the size of a texel of the first level.
    levels:       s32
    poolAcross:   u32       // Pages in a row of the pool.
    pool:         u32       // Descriptor of its depths.
    limits:       F32x4     // One over the size of the pool, its size and the filter radius, in texels.
    toDistance:   F32x2     // Scale and bias from a depth to a distance.
    offset:       f32       // Of a receiver along its normal, in texels.
    bias:         f32       // Of the level of a footprint.
    widest:       f32       // Widest soft filter, in texels.
    coarser:      f32       // Levels past its own that a wide penumbra can come from.
    blend:        f32       // Share of a level that gives way to the next one, at its end.
    lightRadius:  f32
    filter:       u32     // Light that thin casters let through, and their second layer, zero for none.
    second:       u32
    sampler:      u32
    marks:        u32     // Descriptor of the marks of the frame, zero when it does not mark.
}

#assert(#sizeof(PagedShadow) == 9 * 16)

impl PagedShadow
{
    // Returns the level whose texel has the size of `footprint` meters, as a real number that can be out of the levels.
    mtd const levelOf(footprint: f32)->f32 => Swag.log2(Swag.max(footprint, 1e-30)) + .bias - cast(f32, .exponent)

    // Returns the level whose texel matches the footprint of a pixel at `place`.
    mtd const levelAt(place: F32x3)->f32
    {
        let away = place - .eye.xyz
        return .levelOf(.eye.w < 0 ? -.eye.w : Swag.sqrt(Swag.vecDot(away, away)) * .eye.w)
    }

    // Returns the size of a texel of a level, in meters.
    mtd const texelOf(level: s32)->f32 => Swag.exp2(cast(f32, .exponent + level))

    // Returns the place of a point across the light, in meters.
    mtd const metersOf(place: F32x3)->F32x2
    {
        let point = withAlpha(place, 1)
        return [Swag.vecDot(point, .axisX), Swag.vecDot(point, .axisY)]
    }

    // Returns the page of a level where the point `meters` of the light is.
    mtd const pageOf(level: s32, meters: F32x2)->S32x2 => cast(S32x2, Swag.floor(meters / (.texelOf(level) * PageInterior)))
}

// The pages of a light: the light data and the first texel of its [[PagedShadow]] there.
struct ShadowPages
{
    data:   u32
    record: u32
}

// A receiver on the drawn page of a level.
struct PagePlace
{
    at:    F32x3     // In the pool, then its depth.
    tile:  F32x2     // First corner of the page in the pool.
    texel: f32       // Meters of a texel.
}

impl ShadowPages
{
    mtd const shadow()->*const PagedShadow => cast(*const PagedShadow, ref bufferAt!{U32x4}(.data)[.record])

    // Returns the first page of the window of a level, as signed numbers, then the texel of its table from the record, or [[NoPages]].
    mtd const window(level: s32)->U32x4 => bufferAt!{U32x4}(.data)[.record + 9 + cast(u32, level)]

    // Reports whether the window of a level holds a page.
    mtd const holds(level: s32, page: S32x2)->bool
    {
        let local = page - cast(S32x2, .window(level).xy)
        return Swag.vecAll(cast(U32x2, local) < cast(u32, PagesAcross))
    }

    // Finds the receiver at `place`, moved along `normal` by the offset of `level`, on the page of this level. Returns false when its
    // window does not hold it, or when the page is not drawn.
    mtd const find(level: s32, place, normal: F32x3, result: *PagePlace)->bool
    {
        let window = .window(level)
        if window.z == NoPages
        {
            return false
        }

        let shadow        = .shadow()
        let texel         = shadow.texelOf(level)
        let receiver      = withAlpha(place + normal * (texel * shadow.offset), 1)
        let meters: F32x2 = [Swag.vecDot(receiver, shadow.axisX), Swag.vecDot(receiver, shadow.axisY)]
        let page          = cast(S32x2, Swag.floor(meters / (texel * PageInterior)))
        let local         = page - cast(S32x2, window.xy)
        if not Swag.vecAll(cast(U32x2, local) < cast(u32, PagesAcross))
        {
            return false
        }

        // Two entries of sixteen bits by word: zero, or the page of the pool plus one.
        let slot  = cast(U32x2, page & (PagesAcross - 1))
        let index = slot.x + slot.y * cast(u32, PagesAcross)
        let entry = (bufferAt!{u32}(.data)[(.record + window.z) * 4 + index / 2] >> ((index & 1) * 16)) & 0xFFFF
        if entry == 0
        {
            return false
        }

        let physical = entry - 1
        let tile     = cast(F32x2, cast(U32x2, [physical % shadow.poolAcross, physical / shadow.poolAcross])) * PageTexels
        let inside   = (meters - cast(F32x2, page) * texel * PageInterior) / texel + PageBorder
        let at       = (tile + inside) * shadow.limits.x
        deref result = {[at.x, at.y, Swag.vecDot(receiver, shadow.axisZ)], tile * shadow.limits.x, texel}
        return true
    }

    private mtd const receiver(place: *const PagePlace)->ShadowReceiver
    {
        let shadow = .shadow()
        let scale  = 1 / (place.texel * shadow.limits.y)
        let x      = shadow.axisX * scale
        let y      = shadow.axisY * scale
        let z      = shadow.axisZ
        let last   = place.tile + PageTexels * shadow.limits.x
        return {place.at, [place.tile.x, place.tile.y, last.x, last.y],
                [cast(F32x4, [x.x, y.x, z.x, 0]), [x.y, y.y, z.y, 0], [x.z, y.z, z.z, 0], [x.w, y.w, z.w, 1]], place.texel, shadow.toDistance, false}
    }

    // Finds the first drawn page that holds a surface from a level on, the coarser ones after it. Returns its level, or the number of levels
    // when none is drawn.
    private mtd const findFrom(first: s32, surface: *const ShadowSurface, found: *PagePlace)->s32
    {
        let levels = .shadow().levels
        var level  = first
        while level < levels and not .find(level, surface.place, surface.normal, found)
        {
            level += 1
        }

        return level
    }

    // Returns the light that passes the casters of one level, from the page `found` that it has at the surface, for a light whose radius
    // is `given`.
    //
    // A penumbra wider than the border of a page is filtered from a coarser level, where it covers fewer texels. The casters around the
    // point on the coarsest one tell how wide it is.
    private mtd const levelVisibility!{IsPunctual: bool, HasFilters: bool}(level: s32, found: *const PagePlace, surface: *const ShadowSurface, given: f32)->F32x3
    {
        var place    = deref found
        let shadow   = .shadow()
        let textures = bufferAt!{LightDataHeader}(.data)[0].textures
        var map      = ShadowMap{shadow.pool, textures.z, textures.w, shadow.limits}
        var radius   = given
        var widest   = shadow.widest
        #static if not IsPunctual
        {
            if radius > 0 and widest > SoftTexels and shadow.coarser > 0
            {
                // While the page of the search waits to be drawn, the next coarser one that is drawn takes its place. The fixed filter alone
                // would leave the page as lit as the gaps between its casters.
                let coarse = Swag.min(level + cast(s32, shadow.coarser), shadow.levels - 1)
                var wide: PagePlace
                let search = .findFrom(coarse, surface, ref wide)
                if coarse > level and search < shadow.levels
                {
                    let receiver = .receiver(ref wide)
                    let casters  = receiver.findCasters(ref map, receiver.slope(map.limits.y, surface), SoftTexels)
                    let gap      = casters.y > 0 ? Swag.max(shadow.toDistance.x * wide.at.z + shadow.toDistance.y - casters.x / casters.y, 0) : 0.0_f32
                    let texels   = gap * radius / place.texel

                    // Casters cover the search and their penumbra spans most of it: the filter would be in their umbra. Without a caster,
                    // or with a penumbra narrower than the fixed filter, this one is enough, and a second search would find nothing more.
                    if casters.y >= Umbra and texels * place.texel >= 0.5 * SoftTexels * wide.texel
                    {
                        return splat3(0)
                    }

                    if texels <= 0.5
                    {
                        radius = 0
                    }

                    let shift = clamp(cast(s32, Swag.ceil(Swag.log2(Swag.max(texels / SoftTexels, 1)))), 0_s32, search - level)
                    var shifted: PagePlace
                    if shift > 0
                    {
                        // The page of the search is drawn, so this finds one at the latest there.
                        let used = .findFrom(level + shift, surface, ref shifted)
                        place  = shifted
                        widest /= Swag.exp2(cast(f32, used - level))
                    }
                }
            }
        }

        map.limits.w = Swag.min(widest, SoftTexels)
        let receiver = .receiver(ref place)
        let opaque   = receiver.opaqueVisibility!{IsPunctual}(ref map, surface, radius)
        var result   = splat3(opaque)
        if HasFilters and opaque > 0 and shadow.filter != 0
        {
            result *= filteredLight(shadow.filter, shadow.sampler, place.at.xy, place.at.z)
            if shadow.second != 0
            {
                result *= filteredLight(shadow.second, shadow.sampler, place.at.xy, place.at.z)
            }
        }

        return result
    }

    // Finds the light that passes the casters for a surface, from the level of the footprint of a pixel. Returns false when no drawn page
    // holds it.
    //
    // A level whose page is not drawn yet gives way to the coarser ones. At its end, the level of the footprint blends with the next one,
    // so that no seam shows where the footprint reaches it.
    mtd const visibility!{IsPunctual: bool, HasFilters: bool}(surface: *const ShadowSurface, radius: f32, lit: *F32x3)->bool
    {
        let shadow     = .shadow()
        let blend      = shadow.blend
        let levels     = shadow.levels
        let continuous = shadow.levelAt(surface.place)
        let own        = cast(s32, Swag.floor(continuous))

        // Only the search of the page is in the loop: neighbors that find theirs on different levels then filter it together.
        var level = Swag.max(own, 0)
        var place: PagePlace
        while level < levels and not .find(level, surface.place, surface.normal, ref place)
        {
            level += 1
        }

        if level >= levels
        {
            return false
        }

        var visibility = .levelVisibility!{IsPunctual, HasFilters}(level, ref place, surface, radius)
        let toward     = (continuous - cast(f32, level) - 1 + blend) / Swag.max(blend, 1e-6)
        var next: PagePlace
        if level == own and
           blend > 0 and
           toward > 0 and
           level + 1 < levels and
           .find(level + 1, surface.place, surface.normal, ref next)
        {
            let coarser = .levelVisibility!{IsPunctual, HasFilters}(level + 1, ref next, surface, radius)
            visibility = mix(visibility, coarser, Swag.min(toward, 1))
        }

        deref lit = visibility
        return true
    }

    // Finds the share of the light that reaches a point of a medium, which has no surface to filter over, from the first drawn page from
    // the level `continuous` on. Returns false when no drawn page holds it.
    mtd const pointVisibility(place: F32x3, continuous: f32, sampler: u32, lit: *f32)->bool
    {
        let shadow = .shadow()
        for level in Swag.max(cast(s32, Swag.floor(continuous)), 0) until shadow.levels
        {
            var found: PagePlace
            if .find(level, place, splat3(0), ref found)
            {
                let f      = fraction(found.at.xy * shadow.limits.y - 0.5)
                let depths = Swag.Shader.gather(textureAt(shadow.pool), samplerAt(sampler), found.at.xy)
                deref lit = litWeight(splat4(found.at.z - 1e-4), depths, tapWeights(f))
                return true
            }
        }

        return false
    }
}

// The marks of a frame: bits, one by page of every window, in the order of the lights, of the levels, then of the pages as the tables of
// the levels have them. The passes that come after draw the pages that they ask for.
struct PageMarks
{
    descriptor: u32
    first:      u32     // Bit where those of a light start.
}

impl PageMarks
{
    // Returns the marks of the directional light `index` in the buffer `descriptor`.
    func ofLight(descriptor, index: u32)->PageMarks => {descriptor, index * 16 * cast(u32, PagesAcross * PagesAcross)}

    private mtd const mark(level: s32, page: S32x2)
    {
        let slot  = cast(U32x2, page & (PagesAcross - 1))
        let index = .first + (cast(u32, level) * cast(u32, PagesAcross) + slot.y) * cast(u32, PagesAcross) + slot.x
        let bit   = 1_u32 << (index & 31)
        let words = writableAt!{u32}(.descriptor)

        // Neighbors mark the same few pages. A first read leaves the atomic to the first of them, where all of them would queue for the
        // same words.
        if (words[index / 32] & bit) == 0
        {
            Swag.Shader.atomicOr(ref words[index / 32], bit)
        }
    }

    // Marks each page of a level around the point `meters` of the light, as far as the offset of the receivers and their filter go.
    private mtd const markAround(pages: ShadowPages, level: s32, meters: F32x2)
    {
        let shadow = pages.shadow()
        let texel  = shadow.texelOf(level)
        let guard  = Swag.max(2, Swag.abs(shadow.offset)) * texel
        let origin = cast(S32x2, pages.window(level).xy)
        let pitch  = texel * PageInterior
        let low    = Swag.max(origin, cast(S32x2, Swag.floor((meters - guard) / pitch)))
        let high   = Swag.min(origin + (PagesAcross - 1), cast(S32x2, Swag.floor((meters + guard) / pitch)))
        var y      = low.y
        while y <= high.y
        {
            var x = low.x
            while x <= high.x
            {
                .mark(level, [x, y])
                x += 1
            }

            y += 1
        }
    }

    // Marks the pages that a surface at `place` reads from the level `continuous` on: those of the first level whose window holds it, and
    // of the coarser ones that its blend and its wide penumbra read.
    //
    // The page of the same point two levels coarser is marked too, for a frame that needs a page before it is drawn.
    mtd const markSurface(pages: ShadowPages, place: F32x3, continuous: f32)
    {
        let shadow = pages.shadow()
        let meters = shadow.metersOf(place)
        let own    = cast(s32, Swag.floor(continuous))
        let wide   = shadow.lightRadius > 0 and shadow.widest > SoftTexels ? cast(s32, shadow.coarser) : 0
        for level in Swag.max(own, 0) until shadow.levels
        {
            if not pages.holds(level, shadow.pageOf(level, meters))
            {
                continue
            }

            .markAround(pages, level, meters)
            let isBlended = level == own and shadow.blend > 0 and continuous - cast(f32, level) > 1 - shadow.blend
            let last      = Swag.min(level + wide + (isBlended ? 1 : 0), shadow.levels - 1)
            for coarser in level + 1 until last + 1
            {
                .markAround(pages, coarser, meters)
            }

            .markFallback(pages, level, meters)
            break
        }
    }

    // Marks the pages that [[ShadowPages.pointVisibility]] reads, and the one two levels coarser.
    mtd const markPoint(pages: ShadowPages, place: F32x3, continuous: f32)
    {
        let shadow = pages.shadow()
        let meters = shadow.metersOf(place)
        for level in Swag.max(cast(s32, Swag.floor(continuous)), 0) until shadow.levels
        {
            let page = shadow.pageOf(level, meters)
            if pages.holds(level, page)
            {
                .mark(level, page)
                .markFallback(pages, level, meters)
                break
            }
        }
    }

    private mtd const markFallback(pages: ShadowPages, level: s32, meters: F32x2)
    {
        let shadow = pages.shadow()
        if level + 2 < shadow.levels
        {
            let page = shadow.pageOf(level + 2, meters)
            if pages.holds(level + 2, page)
            {
                .mark(level + 2, page)
            }
        }
    }
}
