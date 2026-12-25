using Core, Gui, Pixel

// The edges of the box a resize handle moves.
#[Swag.EnumFlags]
enum GizmoEdges
{
    Zero
    Left
    Top
    Right
    Bottom
}

// The frame of handles that moves, resizes, and rotates a box-shaped form.
struct GizmoRect
{
    paintBorder: bool
    roundShape:  bool = false
    anchorSize:  f32  = 12
    trackChange: bool = false

    rect:          Math.Rectangle
    startRect:     Math.Rectangle
    anchors:       [8] Math.Rectangle
    hotAnchor:     u32 = Swag.U32.Max
    moving:        bool
    firstMoving:   bool
    movingRect:    Math.Rectangle
    movingStart:   Math.Point
    sigChanged:    maybe func||(*GizmoRect, bool, GizmoEdges)
    sigHasChanged: maybe func||()

    // Rotation: the whole gizmo (box + anchors + handle) rotates with the form
    rotateEnabled:    bool = false
    rotateValue:      f32  = 0
    rotateAnchor:     Math.Rectangle
    rotateHot:        bool
    rotating:         bool
    firstRotating:    bool
    rotateStartValue: f32
    rotateStartAngle: f32
    sigRotate:        maybe func||(*GizmoRect, bool, bool, f32)

    // Captured at the start of a resize so the math stays in the rotated frame
    gizmoRad:    f32
    gizmoCenter: Math.Point

    minSizeX: f32 = 2
    minSizeY: f32 = 2
}

// Distance of the rotation handle above the bounding box edge
const RotateHandleDist = 26.0

// The edges each handle moves, in the order of `GizmoRect.anchors`: the corners and the middle
// of each side, from the top left to the bottom right.
const AnchorEdges: [8] GizmoEdges = [.Left | .Top, .Top, .Top | .Right, .Left, .Right, .Left | .Bottom, .Bottom, .Right | .Bottom]

// The cursor over each handle, in the same order.
const AnchorCursors: [8] CursorShape = [.ResizeNorthwestSoutheast, .ResizeVertical, .ResizeNortheastSouthwest, .ResizeHorizontal,
                                        .ResizeHorizontal, .ResizeNortheastSouthwest, .ResizeVertical, .ResizeNorthwestSoutheast]

impl GizmoRect
{
    // Moves the `edges` of `movingRect` by `diff`, never below the minimum size. With `keepRatio`,
    // a corner follows its diagonal.
    mtd resizeFrom(edges: GizmoEdges, diff: Math.Point, keepRatio: bool)
    {
        var delta = diff
        if keepRatio and (edges & (.Left | .Right)) and (edges & (.Top | .Bottom))
        {
            // The top-left and bottom-right corners grow both ways at once, the others one
            // against the other.
            let sign = (edges == .Left | .Top or edges == .Right | .Bottom) ? 1_f32 : -1
            if Math.abs(delta.x) > Math.abs(delta.y)
            {
                delta.y = sign * delta.x
            }
            else
            {
                delta.x = sign * delta.y
            }
        }

        if edges & .Left
        {
            .movingRect.x     = Math.min(.startRect.right() - .minSizeX, .movingRect.x + delta.x)
            .movingRect.width = .startRect.right() - .movingRect.x
        }

        if edges & .Top
        {
            .movingRect.y      = Math.min(.startRect.bottom() - .minSizeY, .movingRect.y + delta.y)
            .movingRect.height = .startRect.bottom() - .movingRect.y
        }

        if edges & .Right
        {
            .movingRect.width = Math.max(.movingRect.width + delta.x, .minSizeX)
        }

        if edges & .Bottom
        {
            .movingRect.height = Math.max(.movingRect.height + delta.y, .minSizeY)
        }
    }

    // Moves, resizes, or rotates the box from the anchor or handle under the mouse, and returns
    // whether the gizmo handled `evt`. Shift keeps the ratio of a corner resize.
    mtd mouse(view: *EditView, pos: Math.Point, evt: *MouseEvent)->bool
    {
        switch evt.kind
        {
        case .Pressed:
            return .press(view, pos, evt)

        case .Released:
            return .release(view, evt)

        case .Move:
            return .drag(view, pos, evt)

        case .Leave:
            if .hotAnchor == Swag.U32.Max
            {
                return false
            }

            .hotAnchor = Swag.U32.Max
            return true

        default:
            break
        }

        return false
    }

    // Starts a rotation from the handle, or a move or resize from the anchor, under `pos`.
    mtd press(view: *EditView, pos: Math.Point, evt: *MouseEvent)->bool
    {
        if .moving or .rotating
        {
            return true
        }

        if evt.button != .Left
        {
            return false
        }

        if .rotateEnabled and .rotateAnchor.contains(.toLocal(pos))
        {
            .rotating         = true
            .firstRotating    = true
            .rotateStartValue = .rotateValue
            .rotateStartAngle = .computeRotate(pos)
            view.captureMouse()
            return true
        }

        if .hotAnchor == Swag.U32.Max
        {
            return false
        }

        .moving, .firstMoving = true
        .gizmoRad    = .gizmoAngleRad()
        .gizmoCenter = Math.Point{.rect.horzCenter(), .rect.vertCenter()}
        if .gizmoRad != 0
        {
            // Work in a frame centered on the box and aligned to its axes
            let halfW = .rect.width * 0.5
            let halfH = .rect.height * 0.5
            .startRect  = Math.Rectangle{-halfW, -halfH, .rect.width, .rect.height}
            .movingRect = .startRect
        }
        else
        {
            .startRect  = .rect
            .movingRect = .rect
        }

        .movingStart = pos
        view.captureMouse()
        return true
    }

    // Ends the rotation or the drag in progress, and reports it when the mouse actually moved.
    mtd release(view: *EditView, evt: *MouseEvent)->bool
    {
        if .rotating
        {
            if evt.button == .Left
            {
                .rotating  = false
                .rotateHot = false
                view.releaseMouse()

                // Only commit if a rotation actually happened (mouse moved)
                if not .firstRotating
                {
                    if .sigRotate
                    {
                        .sigRotate(me, false, true, .rotateValue)
                    }

                    if .sigHasChanged
                    {
                        .sigHasChanged()
                    }
                }
            }

            return true
        }

        if .moving
        {
            if evt.button == .Left
            {
                .moving, .firstMoving = false
                .hotAnchor = Swag.U32.Max
                view.releaseMouse()
                if not .trackChange and .sigChanged
                {
                    .sigChanged(me, false, .Zero)
                }

                if .sigHasChanged
                {
                    .sigHasChanged()
                }
            }

            return true
        }

        return false
    }

    // Turns or resizes the box while a drag runs, otherwise finds the handle under `pos`, and
    // shows the cursor of that handle.
    mtd drag(view: *EditView, pos: Math.Point, evt: *MouseEvent)->bool
    {
        if .rotating
        {
            var deg = .rotateStartValue + (.computeRotate(pos) - .rotateStartAngle)
            while deg < 0
            {
                deg += 360
            }

            while deg >= 360
            {
                deg -= 360
            }

            // Snap to 15° steps while Shift is held
            if evt.modifiers & .Shift
            {
                deg = Math.round(deg / 15) * 15
            }

            .rotateValue = deg
            if .sigRotate
            {
                .sigRotate(me, .firstRotating, false, deg)
            }

            .firstRotating = false

            view.app().setFrameCursor(Cursor.from(.Hand))
            return true
        }

        if .moving
        {
            let keepRatio = (evt.modifiers & .Shift) and not (evt.modifiers & .Control)
            if .firstMoving and .sigChanged and .trackChange
            {
                .sigChanged(me, true, .Zero)
            }

            .firstMoving = false

            var diff = pos - .movingStart
            .movingStart = pos

            // Express the drag in the box's own (rotated) axes
            if .gizmoRad != 0
            {
                diff = GizmoRect.rotateVec(diff, -.gizmoRad)
            }

            // A `Leave` drops the hot handle in the middle of a drag; the box then stays put.
            let edges = .hotAnchor < AnchorEdges.count ? AnchorEdges[.hotAnchor] : .Zero
            .resizeFrom(edges, diff, keepRatio)
            if .trackChange and .sigChanged
            {
                .sigChanged(me, false, edges)
            }
        }
        else
        {
            let lp = .toLocal(pos)
            .hotAnchor = Swag.U32.Max
            for c, i in .anchors where c.contains(lp)
            {
                .hotAnchor = cast(u32, i)
                break
            }

            .rotateHot = .rotateEnabled and .hotAnchor == Swag.U32.Max and .rotateAnchor.contains(lp)
        }

        if .hotAnchor < AnchorCursors.count
        {
            view.app().setFrameCursor(Cursor.from(AnchorCursors[.hotAnchor]))
        }

        if .rotateHot
        {
            view.app().setFrameCursor(Cursor.from(.Hand))
            return true
        }

        return .hotAnchor != Swag.U32.Max
    }

    // Angle (in degrees, 0..360) of a point around the bounding box center,
    // matching the painter rotation convention (0 = up, clockwise positive).
    mtd computeRotate(pos: Math.Point)->f32
    {
        let dx  = pos.x - .rect.horzCenter()
        let dy  = pos.y - .rect.vertCenter()
        var deg = Math.toDegrees(Math.atan2(dx, -dy))
        if deg < 0
        {
            deg += 360
        }

        return deg
    }

    // Current gizmo rotation in radians (0 when the form is not rotated)
    mtd gizmoAngleRad()->f32
    {
        if not .rotateEnabled or Math.isZeroEpsilon(.rotateValue)
        {
            return 0
        }

        return Math.toRadians(.rotateValue)
    }

    // Rotate a vector by the given angle (painter convention: clockwise in screen space)
    func rotateVec(v: Math.Point, ang: f32)->Math.Point
    {
        let c = Math.cos(ang)
        let s = Math.sin(ang)
        return Math.Point{c * v.x - s * v.y, s * v.x + c * v.y}
    }

    // Map a screen point into the gizmo's unrotated frame, so the axis-aligned
    // anchors/handle can be hit-tested even when the box is rotated.
    mtd toLocal(pos: Math.Point)->Math.Point
    {
        let ang = .gizmoAngleRad()
        if ang == 0
        {
            return pos
        }

        let cx = .rect.horzCenter()
        let cy = .rect.vertCenter()
        let r  = GizmoRect.rotateVec(Math.Point{pos.x - cx, pos.y - cy}, -ang)
        return Math.Point{cx + r.x, cy + r.y}
    }

    // Sets the eight anchors on the corners and the middles of the edges of `rect`, where the
    // pointer finds them, whether or not they are painted.
    mtd placeAnchors()
    {
        let anchorSize2 = .anchorSize * 0.5
        .anchors[0] = Math.Rectangle{.rect.x - anchorSize2, .rect.y - anchorSize2, .anchorSize, .anchorSize}
        .anchors[1] = Math.Rectangle{.rect.horzCenter() - anchorSize2, .rect.y - anchorSize2, .anchorSize, .anchorSize}
        .anchors[2] = Math.Rectangle{.rect.right() - anchorSize2, .rect.y - anchorSize2, .anchorSize, .anchorSize}
        .anchors[3] = Math.Rectangle{.rect.x - anchorSize2, .rect.vertCenter() - anchorSize2, .anchorSize, .anchorSize}
        .anchors[4] = Math.Rectangle{.rect.right() - anchorSize2, .rect.vertCenter() - anchorSize2, .anchorSize, .anchorSize}
        .anchors[5] = Math.Rectangle{.rect.x - anchorSize2, .rect.bottom() - anchorSize2, .anchorSize, .anchorSize}
        .anchors[6] = Math.Rectangle{.rect.horzCenter() - anchorSize2, .rect.bottom() - anchorSize2, .anchorSize, .anchorSize}
        .anchors[7] = Math.Rectangle{.rect.right() - anchorSize2, .rect.bottom() - anchorSize2, .anchorSize, .anchorSize}
    }

    // Paints the box, its anchors, and the rotation handle, turned with the form.
    //
    // Drawn in the selection ink, as the charter marks what is chosen on a canvas: a form's gizmo
    // is a hairline box with round handles and a rotation knob; the capture's own gizmo is square
    // handles on its edges and corners, with no frame.
    mtd paint(painter: *Painter, hot: bool, col: Color)
        where ends painter
    {
        let anchorSize2 = .anchorSize * 0.5

        let color = Color.lerp(Argb.Black, col, hot ? 0.8 : 1)

        // Rotate the whole gizmo (box + anchors + handle) around the box center.
        // Anchors are kept axis-aligned in storage; hit-testing un-rotates the mouse.
        // rotateTransform pivots in screen space, so map the content-space center
        // through the current transform first (otherwise the pivot drifts with zoom).
        let ang = .gizmoAngleRad()
        if ang != 0
        {
            painter.pushTransform()
            let sc = painter.transform().transformPoint(Math.Vector2{.rect.horzCenter(), .rect.vertCenter()})
            painter.rotateTransform(ang, sc.x, sc.y)
        }

        if .moving and not .trackChange
        {
            painter.drawRect(.movingRect, Pen.createDash(.Dot, color, 1))
        }

        if not hot
        {
            // A form is framed by a hairline in the ink; the capture's own edge needs none, since
            // the picture ends there.
            if .paintBorder
            {
                painter.drawRect(.rect, col, 1)
            }
        }

        .placeAnchors()

        for c in .anchors
        {
            if .roundShape
            {
                paintSelectionHandle(painter, c.horzCenter(), c.vertCenter(), anchorSize2, col, hot)
            }
            else
            {
                // A square handle, the size of a round one, for the edges of the capture.
                let side = .anchorSize * HandleScale
                let mark = Math.Rectangle{c.horzCenter() - side * 0.5, c.vertCenter() - side * 0.5, side, side}
                painter.fillRect(mark, hot ? col : Argb.White)
                painter.drawRect(mark, col, HandleRing)
            }
        }

        // Rotation handle: sticks to the top edge (the transform rotates it with the box)
        if .rotateEnabled and not hot
        {
            let cx      = .rect.horzCenter()
            let topY    = .rect.y
            let handleY = topY - RotateHandleDist
            let knobR   = anchorSize2 + 2

            .rotateAnchor = Math.Rectangle{cx - knobR, handleY - knobR, knobR * 2, knobR * 2}
            painter.drawLine(cx, topY, cx, handleY, col, 1)
            paintSelectionHandle(painter, cx, handleY, anchorSize2, col, .rotateHot)
        }

        if ang != 0
        {
            painter.popTransform()
        }
    }

    // Applies the current drag to `iform` as one undo step that replaces the previous step of the
    // same drag unless `first`, and invalidates the area the form left and the one it covers.
    mtd apply(iform: IForm, first: bool, edges: GizmoEdges)
    {
        let capture = unwrap iform.capture
        let oldRect = iform.boundRect()
        capture.interactiveMove = true
        if not first
        {
            capture.undo()
        }

        let undo = capture.newUndo(.MoveBaseForm)
        undo.baseForm = iform
        let zoom = capture.editView!.zoom

        // Rotated resize: movingRect lives in the box-centered, rotated frame.
        // Convert it back to an absolute axis-aligned model box (no snapping).
        if .gizmoRad != 0
        {
            let cl  = GizmoRect.rotateVec(Math.Point{.movingRect.horzCenter(), .movingRect.vertCenter()}, .gizmoRad)
            let scx = .gizmoCenter.x + cl.x
            let scy = .gizmoCenter.y + cl.y

            let newW = .movingRect.width / zoom
            let newH = .movingRect.height / zoom

            let startW = .startRect.width / zoom
            let startH = .startRect.height / zoom
            let startX = (.gizmoCenter.x - .startRect.width * 0.5) / zoom
            let startY = (.gizmoCenter.y - .startRect.height * 0.5) / zoom

            undo.newPosX  = cast(s32, ((scx / zoom - newW * 0.5) - startX))
            undo.newPosY  = cast(s32, ((scy / zoom - newH * 0.5) - startY))
            undo.newSizeX = cast(s32, newW - startW)
            undo.newSizeY = cast(s32, newH - startH)

            capture.pushUndo(undo)
            capture.invalidateAfterMove(iform, oldRect)
            return
        }

        let dx = cast(s32, ((.movingRect.x - .startRect.x) / zoom))
        let dy = cast(s32, ((.movingRect.y - .startRect.y) / zoom))
        undo.newPosX = dx
        undo.newPosY = dy
        if edges & .Left
        {
            capture.snap(ref undo.newPosX, null, false, false)
        }

        if edges & .Top
        {
            capture.snap(null, ref undo.newPosY, false, false)
        }

        let dsx = cast(s32, ((.movingRect.width - .startRect.width) / zoom))
        let dsy = cast(s32, ((.movingRect.height - .startRect.height) / zoom))
        undo.newSizeX = dsx
        undo.newSizeY = dsy
        if edges & .Right
        {
            capture.snap(ref undo.newSizeX, null, true, true)
        }

        if edges & .Bottom
        {
            capture.snap(null, ref undo.newSizeY, true, true)
        }

        if edges & .Left
        {
            undo.newSizeX -= (undo.newPosX - dx)
        }

        if edges & .Top
        {
            undo.newSizeY -= (undo.newPosY - dy)
        }

        capture.pushUndo(undo)
        capture.invalidateAfterMove(iform, oldRect)
    }

    // Standard gizmo configuration shared by the axis-aligned box forms (image,
    // shape, step, text): same look, resize/move wired to apply(), and rotation
    // wired to applyRotate() when the form supports it.
    mtd setupForForm(iform: IForm)
    {
        .roundShape  = true
        .anchorSize  = 10
        .trackChange = true
        .paintBorder = true

        .sigChanged = func|form = iform|(g, first, edges) { g.apply(form, first, edges) }

        if iform.canRotate()
        {
            .sigRotate = func|form = iform|(g, first, last, angle) { g.applyRotate(form, first, last, angle) }
        }
    }

    // Apply a rotation (in degrees) to the selected form(s), mirroring the
    // Rotate slider in the property window so undo/redo stays consistent.
    mtd applyRotate(iform: IForm, first, last: bool, angle: f32)
    {
        let capture = unwrap iform.capture
        if not first
        {
            capture.undo()
        }

        with let undo = capture.newUndo(.SetTypedValue)
        {
            .valU32 = cast #bit (u32, angle)
            .valRef = unwrap Reflection.findField(BaseForm, #nameof(BaseForm.rotate))
        }

        capture.pushUndo(undo)

        let main = capture.editView!.main
        if main.quickWnd != null
        {
            main.quickWnd.updateSelection()
        }

        if last and (main.propWnd != null)
        {
            main.propWnd.selectionHasChanged()
        }

        main.editWnd.invalidate()
    }
}
