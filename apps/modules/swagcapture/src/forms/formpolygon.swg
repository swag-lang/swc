using Core, Gui, Pixel

// A closed shape drawn point by point.
#[Serialization.TypeKey("swag.capture.form.polygon")]
struct FormPolygon
{
    using base: BaseForm
    points:     Array!{Math.Vector2}

    #[Serialization.NoSerialize]
    {
        gizmo:    GizmoPoints
        linePath: LinePath
    }
}

impl FormPolygon
{
    mtd setDefaultShape()
        where ends .points
    {
        .points.clear()
        .points.add({0, 10})
        .points.add({16, 0})
        .points.add({36, 10})
        .points.add({48, 32})
        .points.add({36, 48})
        .points.add({0, 48})
    }
}

impl IForm for FormPolygon
{
    mtd impl isSame(ptr: *BaseForm)->bool
    {
        let other = catch cast(maybe *FormPolygon, ptr) orelse null
        if not other
        {
            return false
        }

        return .isSameBase(ptr) and .bezier == other.bezier
    }

    mtd impl copy(dst, src: *BaseForm)
    {
        BaseForm.copyBase(dst, src)
        let dstf = assume cast(*FormPolygon, dst)
        let srcf = assume cast(*FormPolygon, src)
        dstf.bezier = srcf.bezier
    }

    mtd impl edit(evt: *MouseEvent, movingStart: Math.Point, localPos: Math.Point, zoom: f32)->bool
    {
        if evt.kind == .DoubleClick and evt.button == .Left
        {
            if .points.count > 3
            {
                .points.removeBack()
            }

            return false
        }

        let x0 = cast(s32, localPos.x / zoom)
        let y0 = cast(s32, localPos.y / zoom)

        if .points.count < 2
        {
            let xs = cast(s32, movingStart.x / zoom)
            let ys = cast(s32, movingStart.y / zoom)
            .points.add(Math.Vector2{xs, ys})
            .points.add(Math.Vector2{x0, y0})
        }
        else if evt.kind == .Released and evt.button == .Left
        {
            .points.add(Math.Vector2{x0, y0})
        }
        else
        {
            .points[.points.count - 1].x = x0
            .points[.points.count - 1].y = y0
        }

        return true
    }

    mtd impl moveBaseForm(newPosX, newPosY, _, _: s32)
    {
        offsetPoints(ref .points, newPosX, newPosY)
    }

    mtd impl scaleBaseForm(scale: f32)
    {
        scalePointsBy(ref .points, scale)
    }

    mtd impl setBaseForm(newPosX, newPosY, newSizeX, newSizeY: s32)
    {
        scalePointsTo(ref .points, .boundRect(), newPosX, newPosY, newSizeX, newSizeY)
    }

    mtd impl moveForm(newPosX, newPosY: s32)
    {
        offsetPoints(ref .points, newPosX, newPosY)
    }

    mtd impl movePoint(pt: u32, newPosX, newPosY: s32)
    {
        .points[pt].x += newPosX
        .points[pt].y += newPosY
    }

    mtd impl boundRect()->Math.Rectangle
    {
        if not .points.count
        {
            .setDefaultShape()
        }

        return boundOfPoints(ref .points)
    }

    mtd impl mouse(view: *EditView, pos: Math.Point, evt: *MouseEvent)->bool => .gizmo.mouse(view, pos, evt)

    mtd impl paintGizmo(painter: *Painter, z: f32, flags: FormFlags)
    {
        if flags.has(.Hot | .Selected)
        {
            .gizmo.anchors.clear()
            for pt in .points
            {
                .gizmo.anchors.add(Math.Point{pt.x * z, pt.y * z})
            }

            let col = selectionInk()
            .gizmo.paint(null, painter, not flags.has(.Selected), col)
        }
    }

    mtd impl isInside(pt: Math.Point)->bool        => Math.Geometry.polygonContainsPoint(.points, Math.Vector2{pt.x, pt.y})
    mtd impl hitTest(pt: Math.Point, z: f32)->bool => BaseForm.drawHitTest(me, pt, z)

    mtd impl paint(painter: *Painter, cxt: FormPaintContext)
    {
        var dash  = .dashStyle
        var bSize = cxt.hitTest ? Math.max(.borderSize, 5) : .borderSize
        bSize = BaseForm.adaptSize(bSize, MinBorderSize, MaxBorderSize, cxt)

        let backBrush = Brush.createHatch(.CheckBoardLarge, Argb.DarkGray)
        var bk        = .backColor
        if cxt.quickMode and .alpha != 100 and .subKind == .Highlight
        {
            bk.a = .opacityAlpha()
        }

        if .subKind == .PixSel
        {
            destructure {bSize, dash} = .applyPixSelStyle(painter, cxt)
            bk.a = 5
        }

        var pen = Pen.createDash(dash, .borderColor, bSize)

        let z = cxt.z
        .linePath.start(.points[0].x * z, .points[0].y * z)
        for i in 1 until .points.count
        {
            if .bezier
            {
                .linePath.curveTo(.points[i].x * z, .points[i].y * z)
            }
            else
            {
                .linePath.lineTo(.points[i].x * z, .points[i].y * z)
            }
        }

        .linePath.close()

        if cxt.quickMode
        {
            if .alpha != 100 and .subKind == .Highlight
            {
                painter.fillPath(ref .linePath, backBrush)
            }

            painter.fillPath(ref .linePath, bk)
        }
        else
        {
            painter.fillPolygon(ref .linePath, bk)
        }

        pen.joinStyle = .joinStyle
        painter.drawPath(ref .linePath, pen)
    }

    mtd impl setup(capt: maybe *Capture)
    {
        .capture = capt
        .gizmo.sigChanged = func|form = me|(diff, pt, first) { GizmoPoints.apply(form, diff, pt, first) }
    }
}
