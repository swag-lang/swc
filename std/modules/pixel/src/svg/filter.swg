//! Paints filtered ranges in bounded tiles.
#global namespace Svg

using Core, Core.Math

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
        for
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
