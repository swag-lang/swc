#global public

using Core

impl Painter
{
    // Strokes a circular arc from `startAngle` to `endAngle`.
    //
    // Angles run clockwise from the top of the circle, and `endAngle` must be greater than
    // `startAngle`. The center and radius are snapped to the pixel grid.
    mtd drawArc(centerX, centerY: f32, radius: f32, startAngle, endAngle: Math.Angle, color: Color, penSize: f32 = 1)
        where ends .commandBuffer
        where ends .vertexBuffer
    {
        if radius == 0 or .isInvisible(color)
        {
            return
        }

        if Math.isZeroEpsilon(endAngle.radians - startAngle.radians)
        {
            return
        }

        Swag.assert(endAngle.radians > startAngle.radians)

        let pen = Pen.createSolid(color, penSize)
        .sharedLinePath.setArc(centerX, centerY, radius, startAngle, endAngle)
        .drawPath(ref .sharedLinePath, pen)
    }

    mtd drawArc(centerX, centerY: f32, radius: f32, startAngle, endAngle: Math.Angle, pen: Pen)
        where ends .commandBuffer
        where ends .vertexBuffer
    {
        if radius == 0 or .isInvisible(pen.brush)
        {
            return
        }

        if Math.isZeroEpsilon(endAngle.radians - startAngle.radians)
        {
            return
        }

        Swag.assert(endAngle.radians > startAngle.radians)
        .sharedLinePath.setArc(centerX, centerY, radius, startAngle, endAngle)
        .drawPath(ref .sharedLinePath, pen)
    }

    // Strokes the outline of a circle.
    mtd drawCircle(centerX, centerY: f32, radius: f32, color: Color, penSize: f32 = 1)
        where ends .commandBuffer
        where ends .vertexBuffer
    {
        if radius == 0 or .isInvisible(color)
        {
            return
        }

        let pen = Pen.createSolid(color, penSize)
        .drawCircle(centerX, centerY, radius, pen)
    }

    mtd drawCircle(centerX, centerY: f32, radius: f32, pen: Pen)
        where ends .commandBuffer
        where ends .vertexBuffer
    {
        .drawEllipse(centerX, centerY, radius, radius, pen)
    }

    // Fills a circle.
    //
    // The center is snapped to whole pixels and the radius to half pixels.
    mtd fillCircle(centerX, centerY: f32, radius: f32, brush: Brush)
        where ends .sharedLinePath
        where ends .commandBuffer
        where ends .vertexBuffer
    {
        if radius == 0 or .isInvisible(brush)
        {
            return
        }

        .sharedLinePath.setCircle(centerX, centerY, radius)
        .fillPath(ref .sharedLinePath, brush)
    }

    mtd fillCircle(centerX, centerY: f32, radius: f32, color: Color)
        where ends .sharedLinePath
        where ends .commandBuffer
        where ends .vertexBuffer
    {
        if radius == 0 or .isInvisible(color)
        {
            return
        }

        .fillCircle(centerX, centerY, radius, Brush.createSolid(color))
    }

    // Strokes the outline of an axis-aligned ellipse.
    //
    // With [[Pixel.BorderPos.Inside]], the stroke stays inside the radii.
    mtd drawEllipse(centerX, centerY: f32, radiusX, radiusY: f32, color: Color, penSize: f32 = 1)
        where ends .commandBuffer
        where ends .vertexBuffer
    {
        if radiusX == 0 or radiusY == 0 or .isInvisible(color) or penSize == 0
        {
            return
        }

        let pen = Pen.createSolid(color, penSize)
        .drawEllipse(centerX, centerY, radiusX, radiusY, pen)
    }

    mtd drawEllipse(centerX, centerY: f32, radiusX, radiusY: f32, pen: Pen)
        where ends .commandBuffer
        where ends .vertexBuffer
    {
        if radiusX == 0 or radiusY == 0 or .isInvisible(pen.brush)
        {
            return
        }

        var rX = radiusX
        var rY = radiusY

        switch #complete pen.borderPos
        {
        case .None:
            break

        case .Inside:
            rX -= pen.size * 0.5
            rY -= pen.size * 0.5
        }

        .sharedLinePath.setEllipseRaw(centerX, centerY, rX, rY)
        .drawPath(ref .sharedLinePath, pen)
    }

    mtd drawEllipse(rect: Math.Rectangle, color: Color, penSize: f32 = 1)
        where ends .commandBuffer
        where ends .vertexBuffer
    {
        .drawEllipse(rect.horzCenter(), rect.vertCenter(), rect.width * 0.5, rect.height * 0.5, color, penSize)
    }

    mtd drawEllipse(rect: Math.Rectangle, pen: Pen)
        where ends .commandBuffer
        where ends .vertexBuffer
    {
        .drawEllipse(rect.horzCenter(), rect.vertCenter(), rect.width * 0.5, rect.height * 0.5, pen)
    }

    // Fills an axis-aligned ellipse.
    //
    // The geometry is not snapped, so the fill matches the ellipse that
    // [[Pixel.Painter.drawEllipse]] strokes with the same center and radii.
    mtd fillEllipse(centerX, centerY: f32, radiusX, radiusY: f32, brush: Brush)
        where ends .sharedLinePath
        where ends .commandBuffer
        where ends .vertexBuffer
    {
        if radiusX == 0 or radiusY == 0 or .isInvisible(brush)
        {
            return
        }

        .sharedLinePath.setEllipseRaw(centerX, centerY, radiusX, radiusY)
        .fillPath(ref .sharedLinePath, brush)
    }

    mtd fillEllipse(centerX, centerY: f32, radiusX, radiusY: f32, color: Color)
        where ends .sharedLinePath
        where ends .commandBuffer
        where ends .vertexBuffer
    {
        if radiusX == 0 or radiusY == 0 or .isInvisible(color)
        {
            return
        }

        .fillEllipse(centerX, centerY, radiusX, radiusY, Brush.createSolid(color))
    }

    mtd fillEllipse(rect: Math.Rectangle, brush: Brush)
        where ends .sharedLinePath
        where ends .commandBuffer
        where ends .vertexBuffer
    {
        .fillEllipse(rect.horzCenter(), rect.vertCenter(), rect.width * 0.5, rect.height * 0.5, brush)
    }

    mtd fillEllipse(rect: Math.Rectangle, color: Color)
        where ends .sharedLinePath
        where ends .commandBuffer
        where ends .vertexBuffer
    {
        .fillEllipse(rect.horzCenter(), rect.vertCenter(), rect.width * 0.5, rect.height * 0.5, color)
    }
}
