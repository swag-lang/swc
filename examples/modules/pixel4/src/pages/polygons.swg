#global #[Swag.StrictSafety]
using Core, Pixel

func addPolygonPath(path: *LinePath, points: [..] const Math.Vector2)
    where ends path.elements
{
    if points.count < 2
    {
        return
    }

    path.start(points[0].x, points[0].y)
    for pt, index in points where index
    {
        path.lineTo(pt.x, pt.y)
    }

    path.close()
}

func buildPolygonHoleList(rect: Math.Rectangle)->LinePathList
{
    var result: #returntype
    let cx = rect.horzCenter()
    let cy = rect.vertCenter() + 4

    let outer = makeHexPolygon(cx, cy, Math.min(rect.width, rect.height) * 0.34)
    let inner = [
        Math.Vector2{cx, cy - 42},
        Math.Vector2{cx + 42, cy},
        Math.Vector2{cx, cy + 42},
        Math.Vector2{cx - 42, cy}]

    scope
    {
        let path = result.newPath()
        addPolygonPath(path, outer[to])
    }

    scope
    {
        let path = result.newPath()
        path.start(inner[0].x, inner[0].y)
        for i in 1 to inner.count
        {
            let idx = inner.count - i
            path.lineTo(inner[idx].x, inner[idx].y)
        }

        path.close()
    }

    return result
}

func drawPolygonSamplesCard(painter: *Pixel.Painter,
                            rect: Math.Rectangle,
                            title,
                            subtitle: string,
                            fillColor,
                            strokeColor: Color,
                            points0,
                            points1: [..] const Math.Vector2)
    where ends painter.commandBuffer
    where ends painter.vertexBuffer
    where waits
{
    let body   = drawPanel(painter, rect, title, subtitle)
    let center = body.horzCenter()

    painter.drawLine(center, body.y + 14, center, body.bottom() - 14, Color.fromArgb(26, Argb.SlateGray), 1)

    painter.fillPolygon(points0, Brush.createSolid(fillColor))
    drawClosedOutline(painter, points0, Pen.createSolid(strokeColor, 4))

    painter.fillPolygon(points1, Brush.createSolid(fillColor))
    drawClosedOutline(painter, points1, Pen.createSolid(strokeColor, 4))
}

func drawPolygonHoleCard(painter: *Pixel.Painter, rect: Math.Rectangle)
    where ends painter.commandBuffer
    where ends painter.gradientStops
    where ends painter.scanContourEnds
    where ends painter.scanPoints
    where ends painter.vertexBuffer
    where waits
{
    let body = drawPanel(painter, rect, "Winding and holes", "Outer ring filled, inner ring reversed to carve a hole.")
    var list = buildPolygonHoleList(body)

    painter.fillPath(ref list, Color.fromArgb(214, Argb.MediumPurple))

    with var outlinePen = Pen.createSolid(Argb.Indigo, 4)
    {
        .begCapStyle = .None
        .endCapStyle = .None
        .joinStyle   = .Round
    }

    painter.drawPath(ref list, outlinePen)

    drawWrappedText(painter,
                    Math.Rectangle{body.x + 22, body.bottom() - 38, body.width - 44, 24},
                    "Counter-wound inner contour",
                    g_HelpFont,
                    Argb.Indigo)
}

func drawPolygonsPage(painter: *Pixel.Painter)
    where ends painter.commandBuffer
    where ends painter.gradientStops
    where ends painter.scanContourEnds
    where ends painter.scanPoints
    where ends painter.vertexBuffer
    where waits
{
    drawPageHeader(painter,
                   "Pixel polygon rendering",
                   "Convex fills, concave triangulation and polygon winding for holes.")

    let convexRect   = Math.Rectangle{28, 110, 452, 248}
    let concaveRect  = Math.Rectangle{500, 110, 452, 248}
    let holeRect     = Math.Rectangle{28, 386, 924, 276}
    let convexLeft   = insetRect(convexRect, 36, 88, 246, 26)
    let convexRight  = insetRect(convexRect, 246, 88, 36, 26)
    let concaveLeft  = insetRect(concaveRect, 36, 88, 246, 26)
    let concaveRight = insetRect(concaveRect, 246, 88, 36, 26)

    let diamond = [
        Math.Vector2{convexLeft.horzCenter(), convexLeft.y + 10},
        Math.Vector2{convexLeft.right() - 18, convexLeft.vertCenter()},
        Math.Vector2{convexLeft.horzCenter(), convexLeft.bottom() - 10},
        Math.Vector2{convexLeft.x + 18, convexLeft.vertCenter()}]
    let hexagon = makeHexPolygon(convexRight.horzCenter(), convexRight.vertCenter(), 58)

    let star  = makeStarPolygon(concaveLeft.horzCenter(), concaveLeft.vertCenter(), 62, 26, 5)
    let arrow = makeArrowPolygon(concaveRight)

    drawPolygonSamplesCard(painter,
                           convexRect,
                           "Convex polygons",
                           "Direct fills with clean straight edges and sharp corners.",
                           Argb.CadetBlue,
                           Argb.MidnightBlue,
                           diamond[to],
                           hexagon[to])
    drawPolygonSamplesCard(painter,
                           concaveRect,
                           "Concave polygons",
                           "Non-convex fills go through polygon cleaning and triangulation.",
                           Argb.Goldenrod,
                           Argb.SaddleBrown,
                           star[to],
                           arrow[to])
    drawPolygonHoleCard(painter, holeRect)
}
