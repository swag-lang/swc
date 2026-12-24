#global internal

using Core, Pixel

struct PdfRegionCopy
{
    active: bool
    index:  u64 = Swag.U64.Max
    anchor: Math.Point
    bounds: Math.Rectangle
    task:   Swag.Task!{Image}
    toast:  maybe *Toast
}

internal impl PdfView
{
    private mtd showRegionCopyMessage(message: string, tone: ToastTone)
    {
        if not .regionCopy.toast
        {
            .regionCopy.toast = Toast.create(me)
        }

        .regionCopy.toast.show(message, tone: tone)
    }

    mtd cancelRegionCopy()->bool
        where ends any Timer
        where ends any Application.animator.animations
        where ends any Application.timersToDelete
    {
        let pending = .regionCopy.task.isPending() or .regionCopy.task.isDone()
        if not .regionCopy.active and not pending
        {
            return false
        }

        .endRegionDrag()
        .regionCopy.active = false
        .regionCopy.task.cancel()
        .regionCopy.toast?.dismiss()
        .canvas.invalidate()
        return true
    }

    mtd closeRegionCopy()
    {
        discard .cancelRegionCopy()
        .regionCopy.task.wait()
        if .regionCopy.task.isDone()
        {
            discard catch .regionCopy.task.take()
        }
    }

    private mtd endRegionDrag()
    {
        if .regionCopy.index != Swag.U64.Max and .canvas.mouseCapture() == .canvas
        {
            .canvas.releaseMouse()
        }

        .regionCopy.index  = Swag.U64.Max
        .regionCopy.bounds = {}
    }

    mtd regionCopyMouse(evt: *MouseEvent, local: Math.Point)->bool
        where ends any Timer
        where ends any Application.animator.animations
        where ends any Application.timersToDelete
    {
        if not .regionCopy.active
        {
            return false
        }

        switch evt.kind
        {
        case .Pressed where evt.button == .Left:
            let hit  = .documentPointAt(local)
            let size = .pageSizes[hit.pageIndex]
            if evt.modifiers == .None and Math.Rectangle{0, 0, size.x, size.y}.contains(hit.point)
            {
                .regionCopy.index  = hit.pageIndex
                .regionCopy.anchor = hit.point
                .canvas.captureMouse()
                .regionCopy.toast?.dismiss()
            }

        case .Move:
            .app().setFrameCursor(Cursor.from(.Cross))
            .updateRegionDrag(local)

        case .Released where evt.button == .Left:
            .updateRegionDrag(local)
            let index  = .regionCopy.index
            let bounds = .regionCopy.bounds
            .endRegionDrag()
            .canvas.invalidate()
            if not bounds.isEmpty()
            {
                .regionCopy.active = false
                .startRegionCopy(index, bounds)
            }

        case .DoubleClick where evt.button == .Left:
            break

        default:
            return false
        }

        return true
    }

    private mtd updateRegionDrag(local: Math.Point)
    {
        let index = .regionCopy.index
        if index == Swag.U64.Max
        {
            return
        }

        if not .isPageShown(index)
        {
            .regionCopy.bounds = {}
            return
        }

        let paper  = .pageRect(index)
        let origin = .documentOrigin()
        let scale  = .effectiveZoom()
        let size   = .pageSizes[index]
        let x      = Math.clamp((local.x - origin.x - paper.x) / scale, 0, size.x)
        let y      = Math.clamp((local.y - origin.y - paper.y) / scale, 0, size.y)
        let start  = .regionCopy.anchor
        .regionCopy.bounds = {Math.min(x, start.x), Math.min(y, start.y), Math.abs(x - start.x), Math.abs(y - start.y)}
        .canvas.invalidate()
    }

    mtd paintRegionCopy(painter: *Painter)
        where ends painter
    {
        if .regionCopy.bounds.isEmpty() or not .isPageShown(.regionCopy.index)
        {
            return
        }

        let bounds = .regionCopy.bounds
        let page   = .pageRect(.regionCopy.index)
        let origin = .documentOrigin()
        let scale  = .effectiveZoom()
        let box    = Math.Rectangle{origin.x + page.x + bounds.x * scale, origin.y + page.y + bounds.y * scale,
                                    bounds.width * scale, bounds.height * scale}
        let colors = .themeColors()
        var fill   = colors.edit_SelectedBk
        fill.a = cast(u8, cast(u32, fill.a) * 140 / 255)
        painter.fillRect(box, fill)
        painter.drawRect(box, colors.arc, .themeMetrics().separator_HairlineSize)
    }

    private mtd startRegionCopy(index: u64, bounds: Math.Rectangle)
    {
        const MaxDimension = 2048
        let longest = Math.max(bounds.width, bounds.height)
        let scale   = Math.min(.effectiveZoom() * .deviceScale(), cast(f32, MaxDimension - 1) / longest)

        // The worker forks its own parser and closing the document waits for it to finish.
        let source = ref .reader
        .regionCopy.task.submit(func|source, index, bounds, scale|()->Image fail
        {
            if Swag.isCancelled()
            {
                return {}
            }

            var reader = #move try source.fork()
            if Swag.isCancelled()
            {
                return {}
            }

            return try reader.renderPage(index, {sourceRect: bounds, scale, maxDimension: MaxDimension, maxPixels: MaxDimension * MaxDimension})
        },
                                .taskNotifier(ref .regionCopy.task),
                                priority: .Background)
    }

    mtd finishRegionCopy(evt: *TaskEvent)
    {
        .regionCopy.task.waitSubmission(evt.submission)
        if evt.submission != .regionCopy.task.currentSubmission() or not .regionCopy.task.isDone()
        {
            return
        }

        let stopped = .regionCopy.task.isCancelled() or not .isVisible()
        let image   = catch .regionCopy.task.take() orelse {}
        if stopped
        {
            return
        }

        if image.isValid() and Clipboard.addImage(image)
        {
            .showRegionCopyMessage(strings().pdf_RegionCopied, .Done)
        }
        else
        {
            .showRegionCopyMessage(strings().pdf_RegionCopyFailed, .Failure)
        }
    }
}

public impl PdfView
{
    // Lets the reader drag one rectangle on a page and copies its rendered pixels to the clipboard.
    //
    // The next primary-button drag within the paper starts the selection. Pressing Escape cancels
    // it. Copying renders the region in the background at the current display scale, reducing the
    // scale when needed to fit within 2048 pixels per dimension. Returns false for a view without
    // a surface or a document, or while a preceding copy is still finishing.
    #[Swag.Discardable]
    mtd beginRegionCopy()->bool
        where ends .children
    {
        if not .hasDocument or not .surface or .regionCopy.task.isPending() or .regionCopy.task.isDone()
        {
            return false
        }

        .setFocus()
        if .canvas.mouseCapture() == .canvas
        {
            .canvas.releaseMouse()
        }

        .endRegionDrag()
        .clearSelection()
        .isPanning         = false
        .linkPress         = {}
        .regionCopy.active = true
        .showRegionCopyMessage(strings().pdf_RegionCopyHint, .None)
        return true
    }
}
