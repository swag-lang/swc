#global if #command == Swag.CompilerCommand.Test

using Swag, Core

// Command-stream goldens for paths, strokes and render targets. See [[Testing.assertGolden]].

#[Swag.TestTag("golden")]
#test
{
    var path:    LinePath
    var painter: Painter

    path.start(10, 10)
    path.lineTo(90, 10)
    path.lineTo(50, 80)
    path.close()

    painter.begin()
    painter.fillPath(ref path, Color.fromArgb(Argb.Red))
    painter.end()
    Testing.assertGolden(ref painter, "path.fill.triangle")
}

// A convex polygon can skip the general tessellator; the vertex count in the golden is what
// tells the two paths apart.
#[Swag.TestTag("golden")]
#test
{
    var path:    LinePath
    var painter: Painter

    path.start(10, 10)
    path.lineTo(90, 10)
    path.lineTo(50, 80)
    path.close()

    painter.begin()
    painter.fillPolygon(ref path, Color.fromArgb(Argb.Red))
    painter.end()
    Testing.assertGolden(ref painter, "path.fillpolygon.triangle")
}

// A self-intersecting outline in a list must be normalized before reaching Poly2Tri.
#[Swag.TestTag("golden")]
#test
{
    var painter: Painter
    var list:    LinePathList
    let path = list.newPath()

    path.start(10, 10)
    path.lineTo(90, 90)
    path.lineTo(90, 10)
    path.lineTo(10, 90)
    path.close()

    painter.begin()
    painter.fillPath(ref list, Color.fromArgb(Argb.Red))
    painter.end()
    Testing.assertGolden(ref painter, "path.fill.selfintersect")
}

// An outer contour plus an inner one: the inner contour must be punched out, not filled.
#[Swag.TestTag("golden")]
#test
{
    var painter: Painter
    var list:    LinePathList

    let outer = list.newPath()
    outer.setRect(0, 0, 100, 100)
    let inner = list.newPath()
    inner.setRect(30, 30, 40, 40)

    painter.begin()
    painter.fillPath(ref list, Color.fromArgb(Argb.Red))
    painter.end()
    Testing.assertGolden(ref painter, "path.fill.hole")
}

// Several holes in this real PDF glyph-like outline meet at exact vertices. Each contour is
// simple by itself, but Poly2Tri also requires contours to be mutually disjoint.
#[Swag.TestTag("golden")]
#test
{
    func addContour(list: *LinePathList, points: [..] const Math.Vector2)
    {
        let path = list.newPath()
        path.start(points[0].x, points[0].y)
        for point, index in points where index
        {
            path.lineTo(point.x, point.y)
        }

        path.close()
    }

    var painter: Painter
    var list:    LinePathList
    addContour(ref list, [Math.Vector2{115.8, 226}, Math.Vector2{118.5, 232.7}, Math.Vector2{119, 233.8}, Math.Vector2{117.9, 233.2}, Math.Vector2{115.5, 231.7}, Math.Vector2{112.9, 233.2}, Math.Vector2{111.9, 233.8}, Math.Vector2{112.3, 232.7}, Math.Vector2{115.1, 226}, Math.Vector2{115.5, 225.1}])
    addContour(ref list, [Math.Vector2{117.8, 233}, Math.Vector2{118.2, 232.8}, Math.Vector2{118.4, 232.5}, Math.Vector2{117.3, 231.9}])
    addContour(ref list, [Math.Vector2{115.5, 227.2}, Math.Vector2{113.6, 231.8}, Math.Vector2{115.2, 230.9}, Math.Vector2{115.5, 230.8}, Math.Vector2{115.6, 230.9}, Math.Vector2{117.3, 231.9}])
    addContour(ref list, [Math.Vector2{115.1, 226.3}, Math.Vector2{115.5, 227.2}, Math.Vector2{115.8, 226.3}, Math.Vector2{115.5, 226.2}])
    addContour(ref list, [Math.Vector2{115.2, 231.6}, Math.Vector2{115.5, 231.7}, Math.Vector2{115.6, 231.6}, Math.Vector2{115.5, 231.3}])
    addContour(ref list, [Math.Vector2{112.5, 232.5}, Math.Vector2{112.7, 232.8}, Math.Vector2{113.1, 233}, Math.Vector2{113.6, 231.8}])

    painter.begin()
    painter.fillPath(ref list, Color.fromArgb(Argb.Red))
    painter.end()
    Testing.assertGolden(ref painter, "path.fill.touching-holes")
}

#[Swag.TestTag("golden")]
#test
{
    var painter: Painter
    painter.begin()
    painter.fillCircle(50, 50, 40, Color.fromArgb(Argb.Red))
    painter.end()
    Testing.assertGolden(ref painter, "path.fill.circle")
}

#[Swag.TestTag("golden")]
#test
{
    var painter: Painter
    painter.begin()
    painter.fillEllipse(50, 50, 40, 20, Color.fromArgb(Argb.Red))
    painter.end()
    Testing.assertGolden(ref painter, "path.fill.ellipse")
}

#[Swag.TestTag("golden")]
#test
{
    var painter: Painter
    painter.begin()
    painter.drawCircle(50, 50, 40, Color.fromArgb(Argb.Red), 3)
    painter.end()
    Testing.assertGolden(ref painter, "path.draw.circle")
}

// Join style changes the geometry emitted at every corner, and nothing else.
#[Swag.TestTag("golden")]
#test
{
    var painter: Painter
    var path:    LinePath
    var pen = Pen.createSolid(Color.fromArgb(Argb.Red), 6)
    pen.joinStyle = .Miter

    path.start(10, 80)
    path.lineTo(50, 10)
    path.lineTo(90, 80)

    painter.begin()
    painter.drawPath(ref path, pen)
    painter.end()
    Testing.assertGolden(ref painter, "path.stroke.join.miter")
}

#[Swag.TestTag("golden")]
#test
{
    var painter: Painter
    var path:    LinePath
    var pen = Pen.createSolid(Color.fromArgb(Argb.Red), 6)
    pen.joinStyle = .Round

    path.start(10, 80)
    path.lineTo(50, 10)
    path.lineTo(90, 80)

    painter.begin()
    painter.drawPath(ref path, pen)
    painter.end()
    Testing.assertGolden(ref painter, "path.stroke.join.round")
}

#[Swag.TestTag("golden")]
#test
{
    var painter: Painter
    var path:    LinePath
    var pen = Pen.createSolid(Color.fromArgb(Argb.Red), 6)
    pen.joinStyle = .Bevel

    path.start(10, 80)
    path.lineTo(50, 10)
    path.lineTo(90, 80)

    painter.begin()
    painter.drawPath(ref path, pen)
    painter.end()
    Testing.assertGolden(ref painter, "path.stroke.join.bevel")
}

#[Swag.TestTag("golden")]
#test
{
    var painter: Painter
    var path:    LinePath
    var pen = Pen.createSolid(Color.fromArgb(Argb.Red), 6)
    pen.begCapStyle = .Square
    pen.endCapStyle = .Triangle

    path.start(10, 50)
    path.lineTo(90, 50)

    painter.begin()
    painter.drawPath(ref path, pen)
    painter.end()
    Testing.assertGolden(ref painter, "path.stroke.caps")
}

#[Swag.TestTag("golden")]
#test
{
    var painter: Painter
    var path:    LinePath
    var pen = Pen.createSolid(Color.fromArgb(Argb.Red), 2)
    pen.dashStyle = .Dash

    path.start(10, 50)
    path.lineTo(90, 50)

    painter.begin()
    painter.drawPath(ref path, pen)
    painter.end()
    Testing.assertGolden(ref painter, "path.stroke.dash")
}

// Binding a render target resets the paint state and pushes it; unbinding restores it. The
// golden pins that symmetry, which a stack bug would break.
#[Swag.TestTag("golden")]
#test
{
    var target:  RenderTarget
    var painter: Painter

    target.attach(cast(RenderTargetHandle, 1), cast(TextureHandle, 11), .BGRA8, 128, 64)

    painter.begin()
    painter.setBlendingMode(.Add)
    painter.bindRenderTarget(ref target)
    painter.fillRect(0, 0, 10, 10, Color.fromArgb(Argb.Red))
    painter.unbindRenderTarget()
    painter.releaseRenderTarget(ref target)
    painter.end()
    Testing.assertGolden(ref painter, "target.bind.unbind")
}
