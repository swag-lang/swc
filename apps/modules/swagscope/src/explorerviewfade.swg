#global internal

using Core, Gui, Pixel

// The picture of a view of the Explorer that has just been replaced. It fades out over the new
// one, above the listing and under the header. The pointer goes through it.
struct ExplorerViewPicture
{
    using wnd: Wnd
    picture:   RenderTarget     // Pixels of the former page, one for one.
    opacity:   f32
    run:       AnimationHandle
}

impl ExplorerViewPicture
{
    // Copies what the surface last showed in the place of this window, the picture that was still
    // fading included. Returns false when nothing was shown there.
    mtd take()->bool
    {
        let surface = unwrap .surface
        let scale   = .deviceScale()
        let shown   = .surfaceRect()
        var pixels  = Math.Rectangle{shown.x * scale, shown.y * scale, shown.width * scale, shown.height * scale}
        pixels.round()
        let source = surface.rt.colorBuffer
        if pixels.isEmpty() or
           not source.isValid() or
           not (Math.Rectangle{0, 0, source.width, source.height}).contains(pixels)
        {
            return false
        }

        let renderer = .app().renderer
        renderer.begin(surface.renderingContext())
        defer renderer.end()

        let width  = cast(s32, pixels.width)
        let height = cast(s32, pixels.height)
        if .picture.colorBuffer.width != width or .picture.colorBuffer.height != height
        {
            renderer.deleteRenderTarget(ref .picture)
            .picture = renderer.createRenderTarget(width, height)
            if not .picture.colorBuffer.isValid()
            {
                return false
            }
        }

        // The surface leaves its alpha channel unset, so only the colors are taken.
        var painter = Painter.create(renderer)
        painter.begin()
        painter.bindRenderTarget(ref .picture, false)
        painter.setColorMaskFull()
        painter.clear(.themeColors().view_Bk)
        painter.setBlendingMode(.Copy)
        painter.setColorMaskColor()
        painter.drawTexture({0, 0, pixels.width, pixels.height}, pixels, source)
        painter.unbindRenderTarget()
        painter.end()
        catch painter.render() as error
        {
            discard error
            return false
        }

        return true
    }

    mtd release() => .app().renderer.deleteRenderTarget(ref .picture)
}

impl IWnd for ExplorerViewPicture
{
    mtd impl onPaint(evt: *PaintEvent)
    {
        if .opacity <= 0 or not .picture.colorBuffer.isValid()
        {
            return
        }

        let scale  = .deviceScale()
        let width  = cast(f32, .picture.colorBuffer.width)
        let height = cast(f32, .picture.colorBuffer.height)
        evt.paintContext.painter.drawTexture({0, 0, width / scale, height / scale},
                                             {0, 0, width, height},
                                             .picture.colorBuffer,
                                             Color.fromArgb(Argb.White).withAlphaF32(.opacity))
    }

    mtd impl onDestroyEvent(_: *DestroyEvent)
    {
        .release()
    }
}

impl Explorer
{
    // Applies `change` at once, and lets the picture of the former page fade out over the new one.
    mtd changeView(change: func||(*Explorer))
    {
        let fades = not .app().isReducedMotion() and .isVisible() and .takeViewPicture()
        change(me)
        if fades
        {
            .fadeViewPicture()
        }
    }

    private mtd takeViewPicture()->bool
    {
        if not .viewPicture
        {
            with let picture = Wnd.create!{ExplorerViewPicture}(me, "scope.explorer.viewPicture")
            {
                .backgroundStyle = .Transparent
                .wndFlags        |= WndFlags.TopMost | WndFlags.Disabled
                .hide()
            }

            .viewPicture = picture
        }

        let picture = .viewPicture
        var area    = .clientRect()
        if .header.isLocallyVisible()
        {
            area.y      = .header.position.bottom()
            area.height = Math.max(area.height - area.y, 0)
        }

        picture.setPosition(area)
        return picture.take()
    }

    private mtd fadeViewPicture()
    {
        let picture = unwrap .viewPicture
        if not .isVisible()
        {
            picture.hide()
            return
        }

        // A fade on the same channel would go on from the strength of the one it replaces.
        .app().animator.cancel(picture.run)
        picture.show()
        picture.bringToFront()
        picture.opacity = 1
        let seconds = .themeMetrics().motion_PageSeconds
        picture.run = .app().animator.animateF32(picture,
                                                 AnimationChannel.from("Scope.View.Fade"),
                                                 1,
                                                 0,
                                                 func(picture, value) { picture.opacity = value },
                                                 {duration: Time.Duration.fromSeconds(seconds), easing: .EaseInOut},
                                                 func|picture|(result)
                                                 {
                                                     if result == .Completed and not picture.isPendingDestroy
                                                     {
                                                         picture.hide()
                                                         picture.release()
                                                     }
                                                 })
    }
}
