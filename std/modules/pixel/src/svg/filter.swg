// Evaluates the ordered filter operations recorded from an SVG drawing.

#global namespace Svg

using Core, Core.Math

internal const SourceGraphicFilterInput = -1_s32
internal const SourceAlphaFilterInput   = -2_s32
internal const InvalidFilterInput       = -3_s32

internal enum FilterPrimitiveKind
{
    GaussianBlur
    Offset
    Flood
    ColorMatrix
    Composite
}

internal enum FilterComposite
{
    Over
    In
    Out
    Atop
    Xor
    Arithmetic
    Multiply
    Screen
    Darken
    Lighten
}

internal enum FilterColorSpace
{
    Unstated
    Srgb
    Linear
}

internal struct FilterPrimitive
{
    kind:         FilterPrimitiveKind
    first:        s32
    second:       s32
    lastUse:      u64
    x, y:         f32
    radius:       f32
    radiusY:      f32
    color:        Color = Color.fromArgb(Argb.Black)
    matrix:       [20] f32
    composite:    FilterComposite
    coefficients: Vector4
    colorSpace:   FilterColorSpace
    isLinear:     bool     // Works on linear light, once the default of the filter is known.
}

#[Swag.Opaque]
internal struct SvgFilter
{
    primitives:    Array!{FilterPrimitive}
    x, y:          SvgLength
    width, height: SvgLength
    userSpace:     bool     // The region is in the space of the element, not in shares of its box.
    isUnsupported: bool     // Holds a primitive that is not evaluated: the element paints without the filter.
    buffers:       u64
}

// Items that an element's filter or mask applies to as one picture.
internal struct SvgFilterScope
{
    first, end:  u64
    filterId:    u64           // Filter that applies, or zero without one.
    region:      Rectangle     // Extent of the filter, in the space of its element.
    clip:        s64           // Clip of the filtered picture, which its items do not have.
    maskId:      u64
    transform:   Transform2
    nextAtStart: u64
    mask:        u64           // Range plus one that holds the items of the mask.
    maskBounds:  Rectangle     // Drawing rectangle outside which the mask is empty.
    isAlphaMask: bool
}

impl SvgFilter
{
    // Remember when each result can be released, including names that are redefined later.
    internal mtd finishGraph()
    {
        for ref primitive, index in .primitives
        {
            primitive.lastUse = index
        }

        for ref primitive, index in .primitives
        {
            if primitive.first >= 0
            {
                .primitives[primitive.first].lastUse = index
            }

            if primitive.second >= 0
            {
                .primitives[primitive.second].lastUse = index
            }
        }

        var released: Array!{u64}
        released.resize(.primitives.count)
        for primitive in .primitives
        {
            released[primitive.lastUse] += 1
        }

        var live, peak: u64
        for count in released
        {
            live += 1
            peak = Math.max(peak, live)
            live -= count
        }

        // SourceGraphic, SourceAlpha, a separable intermediate, the source raster, and two
        // inputs in another color space.
        .buffers = peak + 6
    }

    // Returns how far, in samples, a result can lie from the input that it depends on.
    internal mtd const reach(scale: Vector2)->Vector2
    {
        var result: #returntype = {1, 1}
        for primitive in .primitives
        {
            if primitive.kind == .Offset
            {
                result.x += Math.abs(primitive.x * scale.x)
                result.y += Math.abs(primitive.y * scale.y)
            }
            else if primitive.kind == .GaussianBlur
            {
                result.x += Math.ceil(3 * primitive.radius * scale.x)
                result.y += Math.ceil(3 * primitive.radiusY * scale.y)
            }
        }

        return result
    }
}

// Returns an input of a primitive in the color space that the primitive works in. `converted` holds a copy when
// the input has another one.
private func graphInput(id: s32, values: [..] const Image, graphic, alpha: *const Image, isLinear: bool, converted: *Image)->*const Image
{
    let image = id >= 0 ? ref values[id] : id == SourceAlphaFilterInput ? alpha : graphic
    if (image.colorEncoding == .Linear) == isLinear
    {
        return image
    }

    deref converted = deref image
    converted.convertAlphaTo(.Straight)
    converted.convertColorEncoding(isLinear ? .Linear : .Srgb)
    converted.convertAlphaTo(.Premultiplied)
    return converted
}

private func evaluateFilter(filter: *const SvgFilter, raster: *const Image, scale: Vector2, cancellable: bool)->Image
{
    var graphic = raster.convertedTo(.RGBAF32)
    graphic.convertAlphaTo(.Premultiplied)
    var mask = filterImage(raster.width, raster.height)
    filterAlpha(ref graphic, ref mask)

    var values: Array!{Image}
    values.resize(filter.primitives.count)
    for ref primitive, index in filter.primitives
    {
        if cancellable and Swag.isCancelled()
        {
            return {}
        }

        var firstCopy, secondCopy: Image
        var output = filterImage(raster.width, raster.height)
        output.setColorEncoding(primitive.isLinear ? .Linear : .Srgb)
        let first = graphInput(primitive.first, values.toSlice(), ref graphic, ref mask, primitive.isLinear, ref firstCopy)
        switch #complete primitive.kind
        {
        case .Flood:
            let light = primitive.isLinear ? primitive.color.toLinear() : primitive.color.toVector4()
            filterFlood(Vector4{light.x * light.w, light.y * light.w, light.z * light.w, light.w}, ref output)

        case .Offset:
            filterOffset(first, primitive.x * scale.x, primitive.y * scale.y, ref output)

        case .GaussianBlur:
            var across = filterImage(raster.width, raster.height)
            filterGaussianAxis!{false}(first, primitive.radius * scale.x, ref across)
            filterGaussianAxis!{true}(ref across, primitive.radiusY * scale.y, ref output)

        case .ColorMatrix:
            filterColorMatrix(first, primitive.matrix[0 to], ref output)

        case .Composite:
            let second = graphInput(primitive.second, values.toSlice(), ref graphic, ref mask, primitive.isLinear, ref secondCopy)
            filterComposite(first, second, primitive.composite, primitive.coefficients, ref output)
        }

        if index + 1 == filter.primitives.count
        {
            return output.convertedTo(.RGBA8)
        }

        values[index] = #move output
        if primitive.first >= 0 and filter.primitives[primitive.first].lastUse == index
        {
            values[primitive.first] = {}
        }

        if primitive.second >= 0 and filter.primitives[primitive.second].lastUse == index
        {
            values[primitive.second] = {}
        }

        if primitive.lastUse == index
        {
            values[index] = {}
        }
    }

    return {}
}

impl Drawing
{
    internal mtd indexFilterScopes()
        where ends .filterStarts
        where ends .paintUse
    {
        for ref effectRange, index in .filterScopes
        {
            let filter = .filters.tryFind(effectRange.filterId)
            if not effectRange.mask and not filter
            {
                continue
            }

            if .filterStarts.isEmpty()
            {
                .filterStarts.resize(.items.count)
                if .paintUse.isEmpty()
                {
                    .paintUse.add({})
                }
            }

            effectRange.nextAtStart = .filterStarts[effectRange.first]
            .filterStarts[effectRange.first] = index + 1
        }
    }

    // Reports whether the current paint can still compute an effect over some samples, and counts them.
    //
    // Each level of nested effects paints its content more than once, so a small document could
    // otherwise ask for work without end.
    internal mtd useEffectSamples(width, height: f32, passes: u64)->bool
    {
        const MaxSamples   = 128.0 * 1024 * 1024
        const FixedSamples = 4096.0
        let use = ref .paintUse[0]
        use.effects += cast(f64, width) * cast(f64, height) * cast(f64, passes) + FixedSamples
        return use.effects <= MaxSamples
    }

    internal mtd const filterScopeAt(item, enclosing: u64)->u64
    {
        if .filterStarts.isEmpty()
        {
            return 0
        }

        var effectRange = .filterStarts[item]

        // Closing order assigns each nested range a smaller index than its enclosing range.
        while effectRange and enclosing and effectRange >= enclosing
        {
            effectRange = .filterScopes[effectRange - 1].nextAtStart
        }

        return effectRange
    }

    // Paints a range through its filter.
    //
    // The filter works in the axes of its element, at the scale of the painter. An upright element keeps
    // the device grid, so adjacent tiles and viewports agree at their common edge.
    internal mtd paintSvgFilterScope(painter: *Painter, index: u64, drawingToSurface: Transform2, visible: Rectangle, cancellable: bool)
    {
        const TileSide     = 1024.0_f32
        const MaxSide      = 65536.0_f32
        const SampleBudget = 16.0 * 1024 * 1024
        let effectRange = ref .filterScopes[index - 1]
        let entry       = unwrap .filters.tryFind(effectRange.filterId)
        let filter      = ref entry.value
        var toSurface   = effectRange.transform
        toSurface.multiply(drawingToSurface)

        let axes = toSurface.axisScale()
        if not axes.isFinite() or axes.x == 0 or axes.y == 0
        {
            return
        }

        // What remains of the transform once the scale is taken out: a turn, a mirror or a skew.
        let isUpright = toSurface.m12 == 0 and toSurface.m21 == 0 and toSurface.m11 > 0 and toSurface.m22 > 0
        let turn      = isUpright ? Transform2.Identity :
                        Transform2{toSurface.m11 / axes.x, toSurface.m12 / axes.x,
                                   toSurface.m21 / axes.y, toSurface.m22 / axes.y, 0, 0}
        if Math.abs(turn.m11 * turn.m22 - turn.m12 * turn.m21) < 1e-4
        {
            return
        }

        let toUpright = turn.inverse()
        var elementTo = toSurface
        var drawingTo = drawingToSurface
        elementTo.multiply(toUpright)
        drawingTo.multiply(toUpright)
        let region = elementTo.transformBounds(effectRange.region)
        var output = region
        if painter.hasClippingRect()
        {
            output.intersect(toUpright.transformBounds(visible))
        }

        if output.isEmpty()
        {
            return
        }

        // A sample can cover more than a pixel, when the filter reaches so far that its buffers would not fit.
        var device = painter.contentScale()
        var scale: Vector2
        var halo:  Vector2
        while true
        {
            scale = axes * device
            halo  = filter.reach(scale)
            let width  = Math.min(region.width * device, Math.min(output.width * device, TileSide) + 2 * halo.x) + 2
            let height = Math.min(region.height * device, Math.min(output.height * device, TileSide) + 2 * halo.y) + 2
            if not Math.isFinite(width) or not Math.isFinite(height)
            {
                return
            }

            if cast(f64, width) * cast(f64, height) * cast(f64, filter.buffers) <= SampleBudget and
               output.width * device <= MaxSide and
               output.height * device <= MaxSide
            {
                break
            }

            device *= 0.5
        }

        let original      = painter.transform()
        let interpolation = painter.interpolationMode()
        painter.setTransform(turn)
        painter.setInterpolationMode(isUpright and device == painter.contentScale() ? .Pixel : .Linear)
        defer
        {
            painter.setInterpolationMode(interpolation)
            painter.setTransform(original)
        }

        let left   = Math.floor(output.x * device)
        let top    = Math.floor(output.y * device)
        let right  = Math.ceil(output.right() * device)
        let bottom = Math.ceil(output.bottom() * device)
        var tileY  = top
        while tileY < bottom
        {
            let tileHeight = Math.min(TileSide, bottom - tileY)
            var tileX      = left
            while tileX < right
            {
                // Expand the tile by the greatest accumulated displacement and Gaussian footprint.
                // Adjacent tiles then evaluate the same overlapping inputs.
                let tileWidth = Math.min(TileSide, right - tileX)
                let x         = Math.floor(Math.max(region.x * device, tileX - halo.x))
                let y         = Math.floor(Math.max(region.y * device, tileY - halo.y))
                let width     = Math.ceil(Math.min(region.right() * device, tileX + tileWidth + halo.x)) - x
                let height    = Math.ceil(Math.min(region.bottom() * device, tileY + tileHeight + halo.y)) - y
                if width >= 1 and height >= 1
                {
                    if (cancellable and Swag.isCancelled()) or
                       not .useEffectSamples(width, height, filter.primitives.count + 1)
                    {
                        return
                    }

                    var toRaster = drawingTo
                    toRaster.multiply(Transform2.createScale(device, device, 0, 0))
                    toRaster.tx -= x
                    toRaster.ty -= y
                    let source = .rasterizeSvgFilterSource(cast(s32, width), cast(s32, height), toRaster, index)
                    if not source.isValid()
                    {
                        return
                    }

                    let result = evaluateFilter(filter, ref source, scale, cancellable)
                    if result.isValid()
                    {
                        let texture = painter.renderer().addImage(result)
                        let part    = Rectangle{tileX - x, tileY - y, tileWidth, tileHeight}
                        painter.drawTexture(Rectangle{tileX / device, tileY / device, tileWidth / device, tileHeight / device}, part, texture)
                        painter.releaseTexture(texture)
                    }
                }

                tileX += TileSide
            }

            tileY += TileSide
        }
    }
}
