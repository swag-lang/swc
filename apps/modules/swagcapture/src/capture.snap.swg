using Core

// What a snapped move measures against: the box being moved, in capture pixels, and the
// coordinates a moved point can snap to on each axis.
struct SnapTargets
{
    bound: Math.Rectangle
    xs:    Array!{s32}
    ys:    Array!{s32}
}

impl Capture
{
    // Returns the point that snapping tests once moved by `nx, ny`: the edited polygon
    // point or line end when one is being dragged, otherwise the corner of `bound`
    // that `right` and `bottom` name.
    mtd getSnapPoint(bound: Math.Rectangle, right, bottom: bool, nx, ny: s32, idxPt: u32, editForm: maybe IForm = null)->Math.Point
    {
        var result: #returntype

        let form = editForm orelse .forms[.selection[0]]
        if form is FormPolygon as poly where .selection.count == 1
        {
            result.x = poly.points[idxPt].x + nx
            result.y = poly.points[idxPt].y + ny
        }
        else if form is FormLine as line where .selection.count == 1 or editForm
        {
            if not right or not bottom
            {
                result.x = line.xa
                result.y = line.ya
            }
            else
            {
                result.x = line.xb
                result.y = line.yb
            }

            result.x += nx
            result.y += ny
        }
        else
        {
            result.x = right ? bound.right() : bound.x
            result.y = bottom ? bound.bottom() : bound.y
            result.x += nx
            result.y += ny
        }

        return result
    }

    // Returns the box around the selected forms, or around `editForm` when it is given. An empty
    // selection has an empty box.
    mtd getSelectionBoundRect(editForm: maybe IForm = null)->Math.Rectangle
    {
        if editForm
        {
            return editForm.boundRect()
        }

        var result: #returntype
        foreachSelected!{BaseForm}(me, .selection)
        {
            if idx == 0
            {
                result = itf.boundRect()
            }
            else
            {
                result.combine(itf.boundRect())
            }
        }

        return result
    }

    // Gathers what snapping measures against: the box being moved, and the coordinates a moved
    // point can snap to — the canvas edges and middle, and the edges or points of every form,
    // except the parts of the forms being moved.
    mtd snapTargets(idxPt: u32, editForm: maybe IForm)->SnapTargets
    {
        var result: #returntype
        result.bound = .getSelectionBoundRect(editForm)

        // Whether each form is being moved, looked up per form rather than searched for in the
        // selection.
        var moving: Array!{bool}
        moving.resize(.forms.count)
        for s in .selection
        {
            moving[s] = true
        }

        result.xs.add(0)
        result.xs.add(.width)
        result.xs.add(.width / 2)
        result.ys.add(0)
        result.ys.add(.height)
        result.ys.add(.height / 2)

        for f, i in .forms
        {
            let autoSel         = moving[i] or f.buffer == editForm.buffer
            let form: *BaseForm = f

            switch f
            {
            case FormLine as form2:
                if not autoSel or (idxPt != 0 and Math.abs(form2.ya - form2.yb) > 25)
                {
                    result.xs.add(cast(s32, form2.xa))
                }

                if not autoSel or (idxPt != 0 and Math.abs(form2.xa - form2.xb) > 25)
                {
                    result.ys.add(cast(s32, form2.ya))
                }

                if not autoSel or idxPt != 1
                {
                    result.xs.add(cast(s32, form2.xb))
                    result.ys.add(cast(s32, form2.yb))
                }

            case FormPolygon as form2:
                for pt, idx in form2.points
                {
                    if not autoSel or idx != idxPt
                    {
                        result.xs.add(cast(s32, pt.x))
                        result.ys.add(cast(s32, pt.y))
                    }
                }

            case FormDraw:
                if autoSel
                {
                    continue
                }

                let boundR = f.boundRect()
                result.xs.add(cast(s32, boundR.x))
                result.xs.add(cast(s32, boundR.right()))
                result.ys.add(cast(s32, boundR.y))
                result.ys.add(cast(s32, boundR.bottom()))

            default:
                if autoSel
                {
                    continue
                }

                result.xs.add(cast(s32, form.x))
                result.xs.add(cast(s32, form.x + form.w))
                result.ys.add(cast(s32, form.y))
                result.ys.add(cast(s32, form.y + form.h))
            }
        }

        return result
    }

    // The coordinate of `candidates` nearest to `value`, and how far it is.
    func nearestSnap(value: f32, candidates: [..] const s32)->struct {distance: f32, coord: f32}
    {
        var result: #returntype
        result.distance = Swag.F32.Max
        for candidate in candidates
        {
            let distance = Math.abs(value - candidate)
            if distance < result.distance
            {
                result.distance = distance
                result.coord    = candidate
            }
        }

        return result
    }

    // Whether moves snap: when snapping is on, or while Control is held.
    mtd isSnapping()->bool
    {
        let editView = unwrap .editView
        return editView.main.snap or editView.app().keyboard.isKeyPressed(.Control)
    }

    // Adjusts the move in `x` and `y` so the dragged point lands on the nearest edge or
    // center of another form within reach, and records the guide lines to show. Snapping
    // applies when it is on or while Control is held; a null axis is left alone.
    mtd snap(x, y: maybe *s32, right, bottom: bool, idxPt: u32 = 0, editForm: maybe IForm = null)
    {
        if x
        {
            .snapX = -1
        }

        if y
        {
            .snapY = -1
        }

        if .isSnapping()
        {
            .snapTo(.snapTargets(idxPt, editForm), x, y, right, bottom, idxPt, editForm)
        }
    }

    // Snaps the move in `x` and `y` against `targets`, gathered for the same `idxPt` and
    // `editForm`, as [[Capture.snap]] does; a caller testing several corners of one move gathers
    // the targets once.
    mtd snapTo(targets: SnapTargets, x, y: maybe *s32, right, bottom: bool, idxPt: u32 = 0, editForm: maybe IForm = null)
    {
        const SnapToler = 10

        if x
        {
            .snapX = -1
        }

        if y
        {
            .snapY = -1
        }

        var nx = x ? deref x : 0
        var ny = y ? deref y : 0

        let pMoved = .getSnapPoint(targets.bound, right, bottom, nx, ny, idxPt, editForm)
        let pOrg   = .getSnapPoint(targets.bound, right, bottom, 0, 0, idxPt, editForm)
        if x
        {
            let near = nearestSnap(pMoved.x, targets.xs.toSlice())
            if near.distance < SnapToler
            {
                .snapX = near.coord
                nx     = cast(s32, near.coord - pOrg.x)
            }
        }

        if y
        {
            let near = nearestSnap(pMoved.y, targets.ys.toSlice())
            if near.distance < SnapToler
            {
                .snapY = near.coord
                ny     = cast(s32, near.coord - pOrg.y)
            }
        }

        if x
        {
            deref x = nx
        }

        if y
        {
            deref y = ny
        }
    }
}
