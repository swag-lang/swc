using Core, Gui, Pixel

// A freehand stroke, or a highlighter stroke when its sub-kind says so.
#[Swag.Using(Properties),
  Serialization.TypeKey("swag.capture.form.draw")]
struct FormDraw
{
    using base: BaseForm
    #[Name("Outline"), SliderMinMax(MinOutlineSize, MaxOutlineSize), Category("Stroke")]
    outlineSize:  f32
    outlineColor: Color = Argb.Black
    points:       Array!{Math.Vector2}
    anchorSize:   f32   = 12
}

impl FormDraw
{
    mtd setDefaultShape()
        where ends .points
    {
        .points.clear()
        .points.add({48, 0})
        .points.add({0, 12})
        .points.add({34, 28})
        .points.add({0, 48})
    }

    mtd paintOutlineSize(cxt: FormPaintContext)->f32 => BaseForm.adaptSize(.outlineSize, MinOutlineSize, MaxOutlineSize, cxt, 0, 3)
}

impl IForm for FormDraw
{
    mtd impl isSame(ptr: *BaseForm)->bool
    {
        let other = catch cast(maybe *FormDraw, ptr) orelse null
        if not other
        {
            return false
        }

        return .isSameBase(ptr) and
               .outlineSize == other.outlineSize and
               .outlineColor == other.outlineColor
    }

    mtd impl copy(dst, src: *BaseForm)
    {
        BaseForm.copyBase(dst, src)
        let dstf = assume cast(*FormDraw, dst)
        let srcf = assume cast(*FormDraw, src)
        dstf.outlineSize  = srcf.outlineSize
        dstf.outlineColor = srcf.outlineColor
    }

    mtd impl edit(evt: *MouseEvent, movingStart: Math.Point, localPos: Math.Point, zoom: f32)->bool
    {
        if evt.kind == .Released and evt.button == .Left
        {
            return false
        }

        let x0 = localPos.x / zoom
        let y0 = localPos.y / zoom

        if .points.count < 2
        {
            let xs = movingStart.x / zoom
            let ys = movingStart.y / zoom
            .points.add(Math.Vector2{xs, ys})
            .points.add(Math.Vector2{x0, y0})
        }
        else if evt.kind == .Move
        {
            let xs = Math.abs(x0 - .points.back().x)
            let ys = Math.abs(y0 - .points.back().y)
            if xs > 5 or ys > 5
            {
                .points.add(Math.Vector2{x0, y0})
            }
        }
        else
        {
            .points[.points.count - 1] = Math.Vector2{x0, y0}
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
        var bound = .boundRect()
        bound.inflate(-(.borderSize * 0.5 + .outlineSize))
        scalePointsTo(ref .points, bound, newPosX, newPosY, newSizeX, newSizeY)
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

        return boundOfPoints(ref .points, .borderSize * 0.5 + .outlineSize)
    }

    mtd impl mouse(_: *EditView, _: Math.Point, _: *MouseEvent)->bool => false

    mtd impl paintGizmo(painter: *Painter, z: f32, flags: FormFlags)
    {
        if flags.has(.Hot | .Selected)
        {
            let anchorSize2 = .anchorSize * 0.5
            let ink         = selectionInk()
            let hot         = flags.has(.Hot) and not flags.has(.Selected)

            let start = .points[0] * z
            paintSelectionHandle(painter, start.x, start.y, anchorSize2, ink, hot)
            let end = .points.back() * z
            paintSelectionHandle(painter, end.x, end.y, anchorSize2, ink, hot)
        }
    }

    mtd impl isInside(pt: Math.Point)->bool        => Math.Geometry.polygonContainsPoint(.points, Math.Vector2{pt.x, pt.y})
    mtd impl hitTest(pt: Math.Point, z: f32)->bool => BaseForm.drawHitTest(me, pt, z)

    mtd impl paint(painter: *Painter, cxt: FormPaintContext)
    {
        var dash  = .dashStyle
        var bSize = BaseForm.adaptSize(.borderSize, MinBorderSize, MaxBorderSize, cxt)
        bSize = Math.max(bSize, 2)
        let outlineSize = .paintOutlineSize(cxt)

        let z = cxt.z
        var pl: LinePath
        pl.start(.points[0].x * z, .points[0].y * z)
        for i in 1 until .points.count
        {
            pl.lineTo(.points[i].x * z, .points[i].y * z)
        }

        if .subKind == .PixSel
        {
            pl.close()
            destructure {bSize, dash} = .applyPixSelStyle(painter, cxt)
            .backColor.a  = 5
            painter.fillPath(ref pl, .backColor)
        }

        // The contour is the pen's own border, so a dashed stroke keeps one pattern for both:
        // widening a second pen instead measured its dashes against the wider stroke, and the
        // black under the line stopped lining up with the dashes over it.
        var pen = Pen.createDash(dash, .borderColor, bSize)
        pen.joinStyle = .Round
        if .subKind != .PixSel and outlineSize and .outlineColor.a
        {
            pen.outlineSize  = outlineSize
            pen.outlineColor = .outlineColor
        }

        if cxt.quickMode and .alpha != 100 and .subKind == .Highlight
        {
            var pen1 = pen
            pen1.brush = Brush.createHatch(.CheckBoardLarge, Argb.DarkGray)
            painter.drawPath(ref pl, pen1)
            pen.brush.color.a = .opacityAlpha()

            // The hatch pass already laid the contour down; a second one would darken the
            // translucent stroke drawn over it.
            pen.outlineSize = 0
        }

        painter.drawPath(ref pl, pen)
    }

    mtd impl setup(capt: maybe *Capture)
    {
        .capture = capt
    }
}
