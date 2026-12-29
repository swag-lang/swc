#global public
#global namespace Canvas

using Core, Core.Math, Gpu.Canvas

// Steps of one image of a canvas, called between [[Gpu.Canvas.Context.begin]] and [[Gpu.Canvas.Context.finish]].
alias DrawImage = func||(canvas: *Gpu.Canvas.Context) fail

// A key or a gesture, and what it does.
struct Hint
{
    public
    {
        key:  string     // Key or gesture, drawn on a key cap, such as `Drag`.
        text: string     // What it does, in a few words.
    }
}

// Options of [[Gui.Canvas.View.create]].
struct ViewOptions
{
    public
    {
        resolution: f32 = 1     // Pixels computed for each pixel of the window along each side; `0.5` makes four times less work.
        hints:      [..] const Hint = []     // Keys and gestures told over the first seconds.
        software:   bool        // Whether to use the processor even when a graphics device is there.
    }
}

// Shows an animated image that the shaders of the program draw, at the size of the window and at its rate.
//
// The view opens its [[Gpu.Canvas.Context]] on its first paint and releases it with the window.
// When software rendering is disabled, a Vulkan application supplies the device and the painter
// samples the resulting target directly.
// When a step fails, the view writes the reason to the console and shows it in place of the image.
//
// While the compiler runs a script, the view draws with the shaders that were saved last: save the file, and the image changes
// where it is. When they do not compile, the view shows the errors over the image, which goes on with the former ones.
struct View
{
    public
    {
        using wnd:        Wnd        // Embedded window behavior and presentation.
        readonly failure: String     // Reason the animation stopped, empty while it runs.
    }

    context:  WindowContext
    options:  ViewOptions
    draw:     maybe DrawImage
    #[Swag.View]
    fragment: maybe *const Swag.ShaderCode
    clock:    Time.Stopwatch
    seconds:  f32     // Time of the previous image.
    images:   u32     // Images shown.
    hints:    Array!{HintLineItem}
    hintsAt:  f32            // Time the hints were first shown, negative before.
    pointer:  Math.Point     // Last place of the pointer in the view.
    isDown:   bool
    wheel:    f32

    offersFullScreen: bool     // Whether the window keys reach the view, so that the hints tell them.
    isFullScreen:     bool     // Whether the window fills its monitor.
    restoreBounds:    Math.Rectangle     // Bounds, flags and state of the window before it filled its monitor.
    restoreFlags:     SurfaceFlags
    wasMaximized:     bool
}

impl IWnd for View
{
    mtd impl onPaint(evt: *PaintEvent)
    {
        let painter = evt.paintContext.painter
        let rect    = .clientRect()
        if .failure.isEmpty()
        {
            catch .paintImage(painter, rect) as error
            {
                .failure = Format.toString("%", Errors.message(error))
                Console.println(.failure)
            }
        }

        if not .failure.isEmpty()
        {
            painter.fillRect(rect, .themeColors().view_Bk)
            let font = .theme().createDefaultFont(.themeMetrics().hintLine_FontSize)
            painter.drawStringCenter(rect.horzCenter(), rect.vertCenter(), .failure, font, .themeColors().label_Text)
            return
        }

        .paintHints(painter, rect)
        .paintLiveMessage(painter, rect)
        .invalidate()
    }

    mtd impl onMouseEvent(evt: *MouseEvent)
    {
        .pointer = .surfaceToLocal(evt.surfacePos)
        switch evt.kind
        {
        case .Pressed:
            if evt.button == .Left
            {
                .isDown = true
                .captureMouse()
            }

        case .Released:
            if evt.button == .Left
            {
                .isDown = false
                .releaseMouse()
            }

        case .Wheel:
            .wheel += evt.delta.y

        default:
            break
        }
    }

    mtd impl onDestroyEvent(_: *DestroyEvent)
    {
        .context.close()
    }
}

impl View
{
    // Creates in `parent` a view whose images are the steps of `draw`.
    #[Swag.Discardable]
    func create(parent: *Wnd, draw: DrawImage, options: ViewOptions = {}, id: maybe WndId = null)->*View
        where result keeps parent
        where ends parent.children
    {
        let result = Wnd.create!{View}(parent, null, parent.clientRect(), id)
        result.draw    = draw
        result.options = options
        result.setHints(options.hints)
        return result
    }

    // Creates in `parent` a view that one fragment shader fills.
    //
    // The push constants of the shader are a [[Gpu.Canvas.Frame]], and its input a [[Gpu.Canvas.Point]].
    #[Swag.Discardable]
    func create(parent: *Wnd, fragment: *const Swag.ShaderCode, options: ViewOptions = {}, id: maybe WndId = null)->*View
        where result keeps parent
        where ends parent.children
    {
        let result = Wnd.create!{View}(parent, null, parent.clientRect(), id)
        result.fragment = fragment
        result.options  = options
        result.setHints(options.hints)
        return result
    }

    // Tells other keys and gestures over the next seconds, such as those of another scene.
    mtd setHints(hints: [..] const Hint)
        where ends .hints
    {
        .hints.clear()
        for hint in hints
        {
            .hints.add(HintLineItem{hint.key, hint.text})
        }

        if .offersFullScreen
        {
            .hints.add(HintLineItem{"F11", "full screen"})
        }

        .hintsAt = -1
        .invalidate()
    }

    // Tells with the hints that F11 fills the monitor. The window then gives its key events to
    // [[Gui.Canvas.View.onWindowKey]].
    mtd offerFullScreen()
        where ends .hints
    {
        if .offersFullScreen
        {
            return
        }

        .offersFullScreen = true
        .hints.add(HintLineItem{"F11", "full screen"})
        .hintsAt = -1
        .invalidate()
    }

    // Handles a key of the window: F11 enters and leaves full screen, and Escape leaves it. Returns whether the event
    // was one of these keys.
    mtd onWindowKey(evt: IEvent)->bool
    {
        let key = catch cast(maybe *KeyEvent, evt) orelse null
        if not key or key.kind != .Pressed
        {
            return false
        }

        if key.key == .F11
        {
            .setFullScreen(not .isFullScreen)
            return true
        }

        if key.key == .Escape and .isFullScreen
        {
            .setFullScreen(false)
            return true
        }

        return false
    }

    // Fills the monitor of the window without a frame, or returns to the window as it was.
    mtd setFullScreen(enabled: bool)
    {
        let surface = .surface
        if not surface or .isFullScreen == enabled
        {
            return
        }

        const Chrome = SurfaceFlags.LargeCaption |
                       .SmallCaption |
                       .MinimizeButton |
                       .MaximizeButton |
                       .CloseButton |
                       .Border |
                       .Resizable
        const Covering = SurfaceFlags.NoShadow | .TopMost

        .isFullScreen = enabled
        if enabled
        {
            .restoreBounds = surface.isMaximized ? surface.restoredPosition : surface.position
            .restoreFlags  = surface.flags
            .wasMaximized  = surface.isMaximized
            surface.updateFlags(add: Covering, remove: Chrome)
            surface.showNormalAt(Env.monitorForRectangle(.restoreBounds).physicalBounds)
        }
        else
        {
            const Changed = Chrome | Covering
            surface.updateFlags(add: .restoreFlags & Changed, remove: Changed & ~.restoreFlags)
            if .wasMaximized
            {
                surface.showMaximized(.restoreBounds)
            }
            else
            {
                surface.showNormalAt(.restoreBounds)
            }
        }

        .invalidate()
    }
}

private impl View
{
    // Draws the hints over their own ground, since an image can have any color under them.
    mtd paintHints(painter: *Pixel.Painter, rect: Math.Rectangle)
    {
        const HintSeconds = 8_f32
        if .hintsAt < 0
        {
            .hintsAt = .seconds
        }

        if .hints.isEmpty() or .seconds - .hintsAt >= HintSeconds
        {
            return
        }

        let metrics = .themeMetrics()
        let font    = .theme().createDefaultFont(metrics.hintLine_FontSize)
        var width   = metrics.hintLine_GroupGap
        for ref hint in .hints
        {
            width += keyCapsWidth(me, hint.key) + metrics.hintLine_KeyGap
            width += Pixel.Painter.measureString(hint.text, font).width + metrics.hintLine_GroupGap
        }

        let ground = Math.Rectangle{rect.x + 16, rect.bottom() - 12 - 36, Math.min(width, rect.width - 32), 36}
        painter.fillRoundRect(ground, 6, 6, Pixel.Color.fromArgb(200, 18, 19, 24))
        let inset = metrics.hintLine_GroupGap
        HintLabel.paint(me, painter, {ground.x + inset, ground.y, ground.width - inset, ground.height}, .hints.toSlice(), Pixel.Color.fromArgb(Pixel.Argb.White))
    }

    // Shows over the image why the shaders that were just saved are not those that draw it.
    mtd paintLiveMessage(painter: *Pixel.Painter, rect: Math.Rectangle)
    {
        if .context.liveMessage.isEmpty()
        {
            return
        }

        const MaxLines = 12_u64
        const Top      = 48_f32     // Under the caption buttons of the window
        let lines  = Tokenize.splitLines(.context.liveMessage)
        let count  = Math.min(lines.count, MaxLines)
        let font   = .theme().createDefaultFont(.themeMetrics().hintLine_FontSize)
        let height = font.height + 4
        let ground = Math.Rectangle{rect.x + 16, rect.y + Top, rect.width - 32, height * cast(f32, count) + 24}
        painter.fillRoundRect(ground, 6, 6, Pixel.Color.fromArgb(225, 18, 19, 24))
        painter.pushClippingRect(ground)
        for line, i in lines[until count]
        {
            painter.drawString(ground.x + 14, ground.y + 12 + height * cast(f32, i), line, font, Pixel.Color.fromArgb(i == 0 ? 0xFFFF9A8A : 0xFFE6E6EA))
        }

        painter.popClippingRect()
    }

    mtd paintImage(painter: *Pixel.Painter, rect: Math.Rectangle) fail
    {
        let app = .app()
        if not .images
        {
            let software = .options.software or app.renderer is Pixel.RenderCpu
            try .context.open({software: software, live: true}, app.vulkanDevice())
            .clock.start()
        }

        let scale  = (.surface ? .surface.dpiScale : 1) * .options.resolution
        let width  = Math.max(rect.width * scale, 1)
        let height = Math.max(rect.height * scale, 1)
        let now    = cast(f32, .clock.elapsedMicroseconds()) * 1e-6
        try .context.begin(app.renderer, cast(u32, width), cast(u32, height), {pointer: [.pointer.x * scale, height - .pointer.y * scale, .isDown ? 1.0_f32 : 0, .wheel],
                                                                               time: now,
                                                                               delta: now - .seconds,
                                                                               index: .images})
        if let draw = .draw
        {
            try draw(ref .context.drawing)
        }
        else if let fragment = .fragment
        {
            try .context.drawing.drawCode({fragment: fragment}, .context.drawing.frame)
        }

        painter.drawTexture(rect, try .context.present())
        .seconds = now
        .images  += 1
    }
}
