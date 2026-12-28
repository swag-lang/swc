using Core, Gui, Pixel

// How a form is painted: its zoom, its render scale, whether it is a quick-style preview, and
// whether the pass only tests hits.
struct FormPaintContext
{
    z:           f32
    renderScale: f32 = 1
    quickMode:   bool
    hitTest:     bool
}

// The interaction state a gizmo is painted in.
#[Swag.EnumFlags]
enum FormFlags
{
    Zero
    Hot
    Selected
}

// What a form is used as, beyond its kind: an ordinary form, a highlighter stroke, or a pixel
// selection.
enum FormSubKind
{
    None
    Highlight
    PixSel
}

// What every form of a capture provides: painting itself and its gizmo, answering hits, moving
// and resizing, editing under the mouse, and copying its settings.
interface IForm is BaseForm
{
    mtd paintGizmo(painter: *Painter, z: f32, flags: FormFlags)
        where ends me
        where ends painter
    mtd paint(painter: *Painter, cxt: FormPaintContext)
    mtd mouse(view: *EditView, pos: Math.Point, evt: *MouseEvent)->bool
    mtd isInside(pt: Math.Point)->bool
    mtd hitTest(pt: Math.Point, z: f32)->bool
    mtd boundRect()->Math.Rectangle
        where ends me
    mtd moveForm(newPosX, newPosY: s32)
    mtd moveBaseForm(newPosX, newPosY, newSizeX, newSizeY: s32)
    mtd scaleBaseForm(scale: f32)
    mtd setBaseForm(newPosX, newPosY, newSizeX, newSizeY: s32)
        where ends me
    mtd movePoint(pt: u32, newPosX, newPosY: s32)
    mtd edit(evt: *MouseEvent, movingStart: Math.Point, localPos: Math.Point, zoom: f32)->bool
    mtd setup(capt: maybe *Capture)
    mtd isSame(ptr: *BaseForm)->bool
    mtd copy(dst, src: *BaseForm)

    mtd mustClipToBound()->bool => false
    mtd canRotate()->bool       => false
}

// The property panel is generated from the fields carrying a Properties.Name attribute
// (see PropWnd): the attribute set declares the editor (slider, checkbox, min/max box)
// and the panel builds itself by reflection, undo included. Field order below is the
// display order of the generated panel; serialization matches fields by canonical key, so it is
// free to follow the UI. A Category paints as a thin separator above its field.
#[Swag.Using(Properties), Swag.DynCast]
struct BaseForm
{
    // x/y/w/h carry no grid attribute: the panel appends its own compact x/y and w/h
    // rows right after the generated content (PropWnd.propXY).
    x, y: s32 = 0
    w, h: s32 = 32

    // The text forms edit this as "Outline" with a thinner range (PropWnd.bindGrid)
    #[Name("Thickness"), SliderMinMax(MinBorderSize, MaxBorderSize), Category("Stroke")]
    borderSize: f32 = 5
    #[Name("Joins"), Category("Stroke")]
    joinStyle = JoinStyle.Round
    #[Name("Line"), BoolCombo("Straight", "Bezier"), Category("Stroke")]
    bezier: bool
    #[Name("Enlarge"), SliderMinMax(0, 100), Unit("%"), Category("Effects")]
    scale: f32 = 0
    #[Name("Rotate"), SliderMinMax(0, 360), Unit("°"), Category("Effects")]
    rotate: f32 = 0
    #[Name("Opacity"), SliderMinMax(0, 100), Unit("%"), Category("Effects")]
    alpha: u8 = 100
    #[Name("Shadow"), BoolCombo("None", "Small"), Category("Effects")]
    paintShadow: bool = true

    shadowOffsetX: f32         = 2
    shadowOffsetY: f32         = 2
    borderColor:   Color       = Argb.White
    backColor:     Color       = Argb.Red
    dashStyle:     DashStyle   = None
    subKind:       FormSubKind = None

    // Group membership as a path of group ids, outermost first (empty = ungrouped).
    // Grouping prepends a fresh id shared by every member; ungrouping pops the front,
    // so nested groups collapse one level at a time. Ids are minted by Capture and
    // remapped on paste; the field is style-agnostic (copyBase/isSameBase ignore it).
    groups: Array!{u64}

    // When the form shows in a timed capture, in microseconds from its start: from `timeStart`,
    // until `timeEnd` excluded, or to the end when `timeEnd` is zero. A picture ignores both, and
    // style copies leave them alone.
    timeStart: u64
    timeEnd:   u64

    #[Serialization.NoSerialize]
    {
        capture:  maybe *Capture
        paintPos: Math.Rectangle
        freeze:   bool
    }
}

impl BaseForm
{
    internal mtd const ownerApp()->*Application
    {
        if .capture and .capture.editView
        {
            return .capture.editView.app()
        }

        return ref g_App
    }

    // Whether the form is painted turned; highlighter strokes and pixel
    // selections ignore their angle.
    mtd const isRotated()->bool => .subKind != .Highlight and .subKind != .PixSel and not Math.isZeroEpsilon(.rotate)

    // The margin of a preset sample, which is drawn at a fraction of its document size.
    //
    // Everything a sample paints outside its own rectangle is scaled down with it, so the
    // document margin would size the layer of a 44 pixel picture at 438 pixels a side — a
    // hundred times the pixels, on the one surface that repaints on every hover.
    const QuickPaintOverdraw = 32.0

    // Returns the form-space margin geometry can paint beyond [[IForm.boundRect]].
    // Shadows reserve their own margin in [[Pixel.Layer]], so this covers only strokes,
    // joins, caps, and the antialiasing fringe of the form itself.
    func paintOverdraw(itf: IForm, quickMode: bool)->f32
    {
        if quickMode
        {
            return QuickPaintOverdraw
        }

        let base: *BaseForm = itf
        let type   = Swag.kindOf(itf)
        var extent = base.borderSize * 1.5
        if type == FormLine or type == FormArrow
        {
            // A line runs in any direction, and this box does not turn with it, so each end is
            // held by the radius that covers it whatever that direction is. Taken from the two
            // axes of the line instead, the box cut the corner off a square end and off an arrow
            // head as soon as the line stopped being axis aligned, and cut more of it the larger
            // the end was.
            //
            // The caps are shaped from the stroke itself and the contour is pushed out around the
            // result, so the contour adds its own width once rather than widening the stroke the
            // caps are measured against.
            let line   = assume cast(*FormLine, base)
            let stroke = base.borderSize
            let beg    = Painter.capStyleRadius(line.beginCap, stroke, line.startSize)
            let end    = Painter.capStyleRadius(line.endCap, stroke, line.endSize)
            extent = Math.max(stroke * 1.5, beg, end) + line.outlineSize
        }
        else if type == FormDraw
        {
            let draw = assume cast(*FormDraw, base)
            extent = base.borderSize * 1.5 + draw.outlineSize
        }

        return Math.ceil(extent + 2)
    }

    // Returns the form-space box the form paints into: its bound, at least one unit a side, grown
    // by its [[BaseForm.paintOverdraw]].
    func paintExtent(itf: IForm, quickMode: bool)->Math.Rectangle
    {
        var result = itf.boundRect()
        result.width  = Math.max(result.width, 1)
        result.height = Math.max(result.height, 1)
        result.inflate(paintOverdraw(itf, quickMode))
        return result
    }

    func adaptSize(size: f32, minSize, maxSize: f32, cxt: FormPaintContext, dstMin: f32 = 2, dstMax: f32 = 5)->f32
    {
        if not cxt.quickMode
        {
            return size * cxt.z
        }

        return Math.map(size * cxt.z, minSize, maxSize, dstMin, dstMax)
    }

    // Style fields shared by every form type. Each form's isSame/copy compares and
    // copies these through the two helpers below, then handles its own fields.
    // FormImage opts out of the backColor comparison for its processed kinds.
    mtd isSameBase(other: *BaseForm, compareBackColor = true)->bool
    {
        if compareBackColor and .backColor != other.backColor
        {
            return false
        }

        return .borderColor == other.borderColor and
               .borderSize == other.borderSize and
               .alpha == other.alpha and
               .subKind == other.subKind and
               .dashStyle == other.dashStyle and
               .paintShadow == other.paintShadow
    }

    func copyBase(dst, src: *BaseForm)
    {
        dst.borderColor = src.borderColor
        dst.borderSize  = src.borderSize
        dst.backColor   = src.backColor
        dst.alpha       = src.alpha
        dst.subKind     = src.subKind
        dst.dashStyle   = src.dashStyle
        dst.paintShadow = src.paintShadow
    }

    // Default geometry of the axis-aligned box forms (shape, step, text, image).
    mtd moveRectForm(newPosX, newPosY, newSizeX, newSizeY: s32)
    {
        .x += newPosX
        .y += newPosY
        .w += newSizeX
        .h += newSizeY
    }

    // Scales the box of an axis-aligned form about the origin.
    mtd scaleRectForm(scale: f32)
    {
        .x = cast(s32, .x * scale)
        .y = cast(s32, .y * scale)
        .w = cast(s32, .w * scale)
        .h = cast(s32, .h * scale)
    }

    // Assign the box, normalizing a negative size so width/height stay positive.
    mtd setRectForm(newPosX, newPosY, newSizeX, newSizeY: s32)
    {
        if newSizeX < 0
        {
            .x = newPosX + newSizeX
            .w = -newSizeX
        }
        else
        {
            .x = newPosX
            .w = newSizeX
        }

        if newSizeY < 0
        {
            .y = newPosY + newSizeY
            .h = -newSizeY
        }
        else
        {
            .y = newPosY
            .h = newSizeY
        }
    }

    mtd rectFormBound()->Math.Rectangle => Math.Rectangle{.x, .y, .w, .h}

    // PixSel forms share one look: an almost transparent fill and a thin dashed
    // outline, widened when hit-testing so the outline stays clickable.
    mtd applyPixSelStyle(painter: *Painter, cxt: FormPaintContext)->struct { bSize: f32, dash: DashStyle }
    {
        var result: #returntype
        if cxt.hitTest
        {
            result.bSize = 10
            result.dash  = .None
        }
        else
        {
            result.bSize = 2
            result.dash  = .Dash
        }

        .borderColor = .ownerApp().theme.colors.btnIcon_Icon
        painter.removeParams(.Antialiased)
        return result
    }

    // Returns the opacity, a percentage, as an alpha from 0 to 255. The editor fades the layer of
    // a form with it, and a quick-style preview, which has no such layer, fades the highlighter
    // fill itself, over a checkerboard that shows the transparency.
    mtd const opacityAlpha()->u8 => cast(u8, Math.map(cast(f32, .alpha), 0, 100, 0, 255))

    // Reports whether `pt` touches what the form actually paints at zoom `z`, by testing the
    // triangles it draws rather than its bounds.
    func drawHitTest(itf: IForm, pt: Math.Point, z: f32)->bool
    {
        // The form paints into an un-rotated buffer (rotation is applied around the
        // center at draw time), so un-rotate the test point to match.
        let base: *BaseForm = itf
        let formBound       = itf.boundRect()
        var pos             = Math.Vector2{pt.x, pt.y}
        if base.isRotated()
        {
            let center = formBound.center() * z
            let turned = GizmoRect.rotateVec(pt - center, -Math.toRadians(base.rotate))
            pos.x = center.x + turned.x
            pos.y = center.y + turned.y
        }

        // Cheap rejection before tessellating the whole form: nothing is painted
        // beyond the form's actual stroke/cap extent around the bound.
        var bound = formBound * z
        bound.inflate(BaseForm.paintOverdraw(itf, false) * z)
        if not bound.contains(pos.x, pos.y)
        {
            return false
        }

        var painter: Painter
        painter.begin(layoutOnly: true)

        var cxt: FormPaintContext
        cxt.z       = z
        cxt.hitTest = true
        itf.paint(ref painter, cxt)

        painter.end()

        for cmd in painter.commandBuffer where cmd.op is .DrawTriangles
        {
            for var i = 0; i < cmd.drawTriangles.count; i += 3
            {
                let tri = cmd.drawTriangles.start + i
                let xx0 = painter.vertexBuffer[tri].pos
                let xx1 = painter.vertexBuffer[tri + 1].pos
                let xx2 = painter.vertexBuffer[tri + 2].pos
                if Math.Geometry.triangleContainsPoint(pos, xx0, xx1, xx2)
                {
                    return true
                }
            }
        }

        return false
    }
}

// Shared geometry of the forms defined by a cloud of points (FormDraw & FormPolygon)
func offsetPoints(points: *Array!{Math.Vector2}, newPosX, newPosY: s32)
{
    for ref pt in deref points
    {
        pt.x += newPosX
        pt.y += newPosY
    }
}

func scalePointsBy(points: *Array!{Math.Vector2}, scale: f32)
{
    for ref pt in deref points
    {
        pt.x, pt.y *= scale
    }
}

// Rescale all the points from the given bound to the given box.
// Guard against a near-zero divisor (colinear/degenerate shapes): a zero width
// or height would yield inf/NaN and destroy every point, so keep scale at 1.
func scalePointsTo(points: *Array!{Math.Vector2}, bound: Math.Rectangle, newPosX, newPosY, newSizeX, newSizeY: s32)
{
    let fx = Math.isZeroEpsilon(bound.width) ? 1_f32 : newSizeX / bound.width
    let fy = Math.isZeroEpsilon(bound.height) ? 1_f32 : newSizeY / bound.height

    for ref pt in deref points
    {
        pt.x = ((pt.x - bound.x) * fx) + newPosX
        pt.y = ((pt.y - bound.y) * fy) + newPosY
    }
}

// Bounding rectangle of the points, optionally padded (half border size)
func boundOfPoints(points: *Array!{Math.Vector2}, pad: f32 = 0)->Math.Rectangle
{
    var result: #returntype

    var x0 = Swag.F32.Max
    var y0 = Swag.F32.Max

    // Max accumulators must start at -F32.Max (not 0), else shapes entirely in
    // negative coordinates stay clamped at 0 and produce oversized/misplaced bounds.
    var x1 = -Swag.F32.Max
    var y1 = -Swag.F32.Max
    for ref pt in deref points
    {
        x0 = Math.min(x0, pt.x - pad)
        y0 = Math.min(y0, pt.y - pad)
        x1 = Math.max(x1, pt.x + pad)
        y1 = Math.max(y1, pt.y + pad)
    }

    result.x      = x0
    result.y      = y0
    result.width  = x1 - x0
    result.height = y1 - y0
    return result
}
