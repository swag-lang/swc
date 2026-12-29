using Pixel

// Renders a callback into an owned offscreen image through the GUI renderer.
#[Swag.Opaque]
public struct PaintImage
{
    // Callback painting one image with the offscreen application and its painter; the only field a caller sets.
    public paint: maybe func||(app: *Application, painter: *Painter)

    private
    {
        app:          Application     // Headless application driving the offscreen paint.
        painter:      Painter         // Painter the callback draws into.
        #[Swag.View]
        late surface: *Surface        // Surface owning the render target.
        image:        Image           // Last painted result.
        w, h:         s32             // Size of the render target, in pixels.
    }
}

impl PaintImage
{
    private func onEvent(wnd: *Wnd, evt: IEvent)->bool
    {
        if not (evt is PaintEvent)
        {
            return false
        }

        let pt    = cast(*PaintImage, unwrap wnd.surface!.userData)
        let paint = pt.paint
        if not paint
        {
            return false
        }

        let painter = ref pt.painter
        painter.begin()
        painter.setParams(.Antialiased)
        painter.clear(Argb.Zero)
        paint(wnd.app(), painter)
        painter.end()

        let r  = wnd.app().renderer
        let rt = r.acquireRenderTarget(pt.w, pt.h)
        if not rt.colorBuffer.isValid()
        {
            r.releaseRenderTarget(rt)
            pt.image = {}
            return false
        }

        r.bindRenderTarget(rt)
        catch r.draw(painter)
        {
            r.unbindRenderTarget()
            r.end()
            r.releaseRenderTarget(rt)
            pt.image = {}
            return false
        }

        pt.image = r.unbindRenderTargetToImage(0, 0, pt.w, pt.h)
        r.end()
        r.releaseRenderTarget(rt)

        return false
    }

    // Destroys the offscreen surface.
    public mtd opDrop()
    {
        if .surface != null
        {
            .surface.destroy()
        }
    }

    // Initializes an offscreen target of `w` by `h` pixels.
    public mtd init(w, h: s32)
    {
        Swag.assert(w > 0 and h > 0, "paint image dimensions must be positive")
        .surface = expect .app.createSurface(0, 0, 1, 1, hook: ref onEvent)
        .surface.userData = me
        .w       = w
        .h       = h
    }

    // Renders one callback and returns the resulting image.
    public mtd draw(call: func||(*Application, *Painter))->Image
        where .paint keeps call
    {
        .paint = call
        .surface.invalidate()
        .app.runModalFrame()
        return .image
    }

    // Initializes, renders, and returns an image in one call.
    public func draw(w, h: s32, call: func||(*Application, *Painter))->Image
    {
        var pt: PaintImage
        pt.init(w, h)
        return pt.draw(call)
    }
}
