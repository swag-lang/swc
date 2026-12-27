#global public

using Core, Pixel, Serialization

// Physical-pixel growth step: reserve room for a border drag without doubling large GPU buffers.
private const SurfaceRenderTargetStep = 256_s32

private struct AccessKeyCandidate
{
    wnd:  *Wnd
    menu: maybe *MenuCtrl = null
    menuItemIndex: u64    = Swag.U64.Max
}

// Serializable placement and display state of a surface.
//
// This is what an application persists through [[Gui.Application.saveState]], so a field
// declares one stable serialization key before its source name changes; see [[Pixel.Image]].
struct SurfaceState
{
    public
    {
        position: Math.Rectangle     // Current surface bounds in physical screen pixels.

        #[Serialization.Key("restoredPosition")]
        restoredPosition: Math.Rectangle     // Bounds restored after leaving a maximized state.

        isMaximized: bool     // Whether the surface is maximized.

        // Monitor scale the bounds were saved under, or zero for state written before
        // scales were recorded. Restoring on a monitor with another scale rescales the
        // sizes so the surface keeps its logical dimensions.
        savedDpiScale: f32
    }
}

// Top-level drawable window managed by an [[Gui.Application]].
struct Surface
{
    using native: NativeSurface     // Platform-specific window state.
    vulkanOutput: Gpu.VulkanWindow

    public
    {
        late app:  *Application     // Application that owns the surface.
        late wnd:  *SurfaceWnd      // Root window containing the surface view.
        userData:  maybe *void      // Optional caller-owned data.
        surfaceId: String           // Identifier used by cross-process custom messages.

        minSize: Math.Point     // Minimum allowed width and height in logical units; zero disables a dimension limit.
        maxSize: Math.Point     // Maximum allowed width and height in logical units; zero disables a dimension limit.

        // Window Enter stands for while no focused control claims it, or `null` for none.
        //
        // This and [[Gui.Surface.cancelButton]] are what make a form answerable without the pointer:
        // Enter runs the dominant action of the surface, Escape backs out of it. A focused button
        // always answers Enter itself, so these two only speak for a keyboard that is somewhere else —
        // in a field, in a list. Both are borrowed and never owned.
        defaultButton: maybe *Wnd

        cancelButton: maybe *Wnd     // Window Escape stands for, or `null` when the surface cannot be dismissed.

        flags:         SurfaceFlags = None     // Current presentation and window-manager flags.
        colorDisabled: Color     // Animated tint used while the surface is disabled.

        // What the surface is made of and where it stands. The application creates surfaces and
        // the event loop moves them between these states; reading them tells what is on screen.

        readonly
        {
            painter:       Painter          // Painter recording the surface's frame.
            rt:            RenderTarget     // Render target the frame is drawn into.
            renderFailure: String           // Latest failed painter submission; cleared after a successful repaint.

            // Physical device pixels per logical unit on the monitor showing this surface.
            // `position` is in physical screen pixels; the window tree, painting, and mouse
            // surface coordinates are logical and map through this factor.
            dpiScale: f32 = 1

            isHidden:          bool = true     // Whether the surface is not visible.
            accessKeysVisible: bool            // Whether access-key underlines are shown on this surface.
            opacity:           f32  = 1        // Opacity the desktop composites the whole surface at, from zero through one.
            isInitialized:     bool            // Whether the surface has received its one-time initialization event.
            isDisabled:        bool            // Whether the surface refuses input, for example during a modal operation.
            isMinimized:       bool            // Whether the surface is minimized.

            // Whether an interactive border resize of this surface is in progress.
            //
            // Backends that publish intermediate sizes let content defer costly reflow until
            // the gesture ends. Windows mouse drags preview the bounds and commit once.
            isSizing: bool

            // Seconds between the last two painted frames of this surface.
            //
            // A turn of the application loop is not a painted frame: a surface waiting for its
            // previous presentation skips painting while the loop keeps turning, much faster than
            // the display. Content that advances from its own paint — a spinner, a playing movie —
            // reads this through [[Gui.Wnd.paintDeltaSeconds]] rather than the loop's delta.
            paintDeltaSeconds: f32 = 1 / 60.0
        }
    }

    // Drawable and viewport of the surface, plus repaint bookkeeping. The platform layer and
    // the paint loop own them; callers reach the drawable with 'renderingContext'.
    rc:        RenderContext     // Drawable and viewport the frame targets.
    dirtyRect: Math.Rectangle = {Swag.F32.Max, Swag.F32.Max, 0, 0}     // Region to repaint.
    isDirty:   bool     // Whether a repaint is pending.

    unpaintedSeconds: f32     // Loop time accumulated while a repaint was pending.

    // Recording and drawing measurements for the frame being presented.
    paintRecordUs: u64
    paintTargetUs: u64
    paintArea:     u64
    paintVertices: u64
    paintBatches:  u64

    directPresentation:  bool     // Native back buffer instead of per-pixel desktop transparency.
    presentationTarget:  Pixel.RenderTarget
    presentedFrame:      bool
    needsPresent:        bool     // The desktop lost the pixels of a frame that is still complete.
    modalTintSuppressed: bool

    // What the last pass did with the window tree. A repaint covers one region, so most of a
    // tree is normally rejected before it records anything; these say how much.
    paintedWnds: u32     // Windows the last pass painted.
    skippedWnds: u32     // Windows the last pass rejected as unable to reach the repainted region.

    completePaints: u32     // Passes that covered the whole surface.

    focusWnd:         maybe *Wnd      // Last window that held the keyboard on this surface.
    savedFocusReason: FocusReason     // How the recipient was chosen before reactivation.
    focusAllowsNone:  bool            // Whether focus was set as a fallback keyboard receiver.

    public
    {
        using state: SurfaceState     // Serializable placement and maximized state.
    }
}

// Configures a surface's native chrome, resize behavior, and Z-order class.
#[Swag.EnumFlags]
enum SurfaceFlags
{
    None = 0           // Creates a frameless, non-resizable surface.
    LargeCaption       // Draws the top strip of an application window, floating over the view.
    SmallCaption       // Draws the compact strip of a dialog or a tool window, above the view.
    MinimizeButton     // Displays a minimize button in the title bar.
    MaximizeButton     // Displays a maximize button in the title bar.
    CloseButton        // Displays a close button in the title bar.
    Border             // Draws the themed window border.
    Resizable          // Allows the user to resize the surface by dragging its border.
    ToolWindow         // Creates a secondary tool window that does not appear in the taskbar.
    TopMost            // Keeps the surface above non-topmost windows.
    NoShadow           // Disables the themed shadow around the surface.

    // Draws the surface as a floating sheet, the way a dialog stands over its owner: the floating
    // corner and the floating shadow, and no strip. The body's own ground — the title, the inset
    // around the content — drags the surface.
    Sheet

    // Creates an opaque Windows surface that swaps its OpenGL back buffer directly. The desktop
    // supplies the corners and shadow. Select it at creation for a standard window, without a
    // floating sheet or tool window. Other platforms keep their usual presentation.
    DirectPresentation

    // On Windows, shows and places the surface without taking the foreground.
    NoActivate
    StandardWindow = LargeCaption | MinimizeButton | MaximizeButton | CloseButton | Border | Resizable     // Standard resizable application window.
}

impl Surface
{
    internal mtd const hasDisabledTint()->bool => .isDisabled and .app.fadeDisabledSurface and not .modalTintSuppressed

    // Reports whether `wnd` belongs to the reachable native tree or its hosted view.
    // Headless surfaces keep the hosted view outside SurfaceWnd.children.
    internal mtd containsWindow(wnd: *Wnd)->bool
    {
        let root = cast(*Wnd, .wnd)
        if FocusOrder.contains(root, wnd)
        {
            return true
        }

        if not FocusOrder.contains(root, .wnd.view)
        {
            return FocusOrder.contains(.wnd.view, wnd)
        }

        return false
    }

    // Enables or disables placement above ordinary windows.
    //
    // On Linux the window manager can refuse it.
    mtd setTopMost(enabled = true)
    {
        if enabled
        {
            .flags.add(.TopMost)
        }
        else
        {
            .flags.remove(.TopMost)
        }

        .applyNativeSurfaceFlags()
    }

    // Reports whether placement above ordinary windows was requested.
    mtd const isTopMost()->bool => .topMost

    // Shows or hides access-key underlines and repaints the surface when the state changes.
    internal mtd setAccessKeysVisible(visible: bool)
    {
        if .accessKeysVisible == visible
        {
            return
        }

        .accessKeysVisible = visible
        .wnd.invalidate()
    }

    // Activates the one enabled, visible target that owns `key`; ambiguity is a no-op.
    internal mtd activateAccessKey(key: rune)->bool
    {
        var candidates: Array!{AccessKeyCandidate}
        .collectAccessKeyCandidates(cast(*Wnd, .wnd), key, ref candidates)

        // A headless surface hosts its root view separately rather than as a child of SurfaceWnd.
        // Scan that view too, while keeping normal views (already parented to SurfaceWnd) single.
        if not FocusOrder.contains(cast(*Wnd, .wnd), .wnd.view)
        {
            .collectAccessKeyCandidates(.wnd.view, key, ref candidates)
        }

        var popupCandidates: Array!{AccessKeyCandidate}
        for candidate in candidates where candidate.menu and not candidate.menu.bar
        {
            popupCandidates.add(candidate)
        }

        if popupCandidates.count > 0
        {
            if popupCandidates.count != 1
            {
                return false
            }

            let candidate = popupCandidates[0]
            let menu      = unwrap candidate.menu
            return menu.activateAccessKey(menu.items[candidate.menuItemIndex]!.accessKey)
        }

        if candidates.count != 1
        {
            return false
        }

        let candidate = candidates[0]
        if candidate.menu
        {
            return candidate.menu.activateAccessKey(candidate.menu.items[candidate.menuItemIndex]!.accessKey)
        }

        var target    = candidate.wnd
        var focusOnly = false
        if target is Label as label
        {
            if label.accessKeyTarget
            {
                target    = label.accessKeyTarget
                focusOnly = true
            }
        }

        if target.surface != me or
           target.focusPolicy == .None or
           not target.isEnabled() or
           not target.isVisible()
        {
            return false
        }

        if not target.requestFocus(.Navigation)
        {
            return false
        }

        if focusOnly
        {
            return true
        }

        var evt = KeyEvent{kind: .Pressed, key: .Return}
        target.sendEvent(ref evt)
        return evt.accepted
    }

    private mtd collectAccessKeyCandidates(wnd: *Wnd, key: rune, candidates: *Array!{AccessKeyCandidate})
    {
        if not wnd.isVisible() or not wnd.isEnabled()
        {
            return
        }

        if wnd.accessKey != 0 and Unicode.toLower(wnd.accessKey) == Unicode.toLower(key)
        {
            candidates.add({wnd: wnd})
        }

        if wnd is MenuCtrl as menu
        {
            for item, index in menu.items
            {
                let entry = unwrap item
                if entry.hidden or entry.disabled or entry.separator or entry.note
                {
                    continue
                }

                if entry.accessKey != 0 and Unicode.toLower(entry.accessKey) == Unicode.toLower(key)
                {
                    candidates.add({wnd: wnd, menu: menu, menuItemIndex: index})
                }
            }
        }

        for child in wnd.children
        {
            .collectAccessKeyCandidates(child, key, candidates)
        }
    }

    internal mtd bindPainterToRenderer(renderer: IRenderer)
        where .painter keeps renderer
    {
        .painter.setRenderer(renderer)
    }

    // Returns the deepest window of this surface under a physical screen position.
    //
    // The surface is the one asking, so nothing is asked of the desktop: a caller that already
    // knows which surface a position belongs to must not go through
    // [[Gui.Application.windowAt]], whose first job is to find that surface again. It finds it
    // with `WindowFromPoint`, which answers about whatever window is topmost at that point — and
    // during a drag the topmost window there is the shell's drag image, not this one.
    //
    // The sizing border and the trailing ground of a caption path target the frame.
    // A position outside the surface and its sizing border answers `null`.
    internal mtd windowAt(screenPos: Math.Point)->maybe *Wnd
    {
        var surfacePos = screenPos
        .screenToSurface(ref surfacePos)
        if not .isMaximized and .wnd.hitTestBorders(surfacePos) != SizingBorder.None
        {
            return .wnd
        }

        let target = .wnd.windowAt(surfacePos.x, surfacePos.y)
        return .wnd.captionPathAt(surfacePos, target) ? .wnd : target
    }

    // Returns the logical client size of the surface.
    //
    // The window tree, painting, and mouse surface positions live in this space;
    // multiply by [[Gui.Surface.dpiScale]] to obtain physical pixels.
    mtd const size()->Math.Point => Math.Point{.position.width / .dpiScale, .position.height / .dpiScale}

    // Writes the notification-area icon bounds in physical screen pixels.
    //
    // Returns false when there is no icon or the tray manager does not provide its geometry.
    mtd trayIconBounds(bounds: *Math.Rectangle)->bool
    {
        discard bounds
        #static if #os == Swag.TargetOs.Windows
        {
            var rect: Win32.RECT
            if .trayIconScreenRect(ref rect)
            {
                deref bounds = {cast(f32, rect.left), cast(f32, rect.top),
                                cast(f32, rect.right - rect.left), cast(f32, rect.bottom - rect.top)}
                return true
            }
        }

        return false
    }

    // Sets the surface scale outside the native creation path.
    //
    // The native layer resolves the scale from the window's monitor; this exists for
    // the platform message handler and for the headless host, which simulates the
    // platform side in tests.
    internal mtd setDpiScaleRaw(scale: f32)
    {
        Swag.assert(scale > 0)
        .dpiScale = scale

        // A move to a denser monitor must resharpen the shared theme atlas.
        if .app.theme != null and .app.theme.initialized and (.app.renderer != null)
        {
            .app.ensureThemeAtlasScale(scale)
        }
    }

    // Returns the drawable and viewport of this surface.
    //
    // Pass it to [[Pixel.IRenderer.begin]] to draw into this surface with an own painter,
    // as a capture or an export pass does.
    mtd const renderingContext()->Pixel.RenderContext => .rc

    // Adds and removes runtime-changeable surface flags.
    //
    // [[Gui.SurfaceFlags.ToolWindow]] and [[Gui.SurfaceFlags.DirectPresentation]] are fixed at
    // creation.
    mtd updateFlags(add: SurfaceFlags = .None, remove = SurfaceFlags.None)
    {
        let fixed = SurfaceFlags.ToolWindow | .DirectPresentation
        Swag.assert(not ((add | remove) & fixed), "native window flags are chosen at creation")

        let strip = .wnd.stripHeight()
        .flags.add(add)
        .flags.remove(remove)
        .applySurfaceFlags()

        // A layout that keeps clear of the strip reads it again when the strip appears or goes,
        // even when the view keeps its size and would otherwise not hear of it.
        if .wnd.stripHeight() != strip and .wnd.view != null
        {
            .wnd.view.sendResizeEvent()
            .wnd.view.applyLayout()
        }
    }

    internal mtd applySurfaceFlags()
    {
        // The strip of an application window floats over its view, so it takes no room from it;
        // only the compact strip of a dialog or a tool window still sits above the content.
        if .flags.has(.SmallCaption) and not .flags.has(.LargeCaption)
        {
            .wnd.padding.y = .app.theme.metrics.wnd_SmallCaptionCY
        }
        else
        {
            .wnd.padding.y = 0
        }

        if .flags.has(.Border)
        {
            let size = .app.theme.metrics.wnd_BorderSize
            .wnd.padding.x = size
            .wnd.padding.y = Math.max(.wnd.padding.y, size)
            .wnd.padding.z = size
            .wnd.padding.w = size
        }
        else
        {
            .wnd.padding.x = 0
            .wnd.padding.z = 0
            .wnd.padding.w = 0
        }

        .applyNativeSurfaceFlags()
        .wnd.applySurfaceFlags()
        .wnd.sendResizeEvent()
    }

    internal func create(surface: *Surface, x, y, width, height: s32, flags: SurfaceFlags, mainSurface: maybe *Surface) fail
        where ends surface
    {
        #static if #os == Swag.TargetOs.Windows
        {
            surface.directPresentation = flags.has(.DirectPresentation) and
                                         not flags.has(.Sheet) and
                                         not flags.has(.ToolWindow) and
                                         not surface.app.vulkanRequested and
                                         surface.app.renderer is Pixel.RenderOgl
        }

        with surface
        {
            .flags             = flags
            .wnd               = Memory.new!{SurfaceWnd}()
            .wnd.allocation    = .wnd
            .wnd.allocatedType = SurfaceWnd
            .wnd.itf           = .wnd
            .wnd.surface       = surface
            .wnd.computeStyle()
            .applySurfaceFlags()
        }

        // `width` and `height` are the visible window the caller asked for. The margin the drop
        // shadow is cast into is chrome around that, not room taken out of it: counted inside, a
        // window would silently lose twice the margin the day the theme starts casting a shadow,
        // and every layout tuned against its size would come up short — which is exactly what
        // clipped the last field of a form off the bottom of its card.
        let margin = surface.shadowMargin()
        let outerW = width + 2 * cast(s32, margin)
        let outerH = height + 2 * cast(s32, margin)

        // These are logical units. The native layer resolves the monitor's scale and sizes the
        // window in physical pixels; everything after this point that touches the screen is
        // physical.
        let app = surface.app
        if app.usesNativeWindows()
        {
            try createNative(app, surface, x, y, outerW, outerH, flags)
        }

        if app.vulkanRequested
        {
            try surface.openVulkanOutput()
        }

        let physWidth    = cast(s32, Math.round(outerW * surface.dpiScale))
        let physHeight   = cast(s32, Math.round(outerH * surface.dpiScale))
        let renderHandle = app.vulkanRequested ? null : surface.nativeRenderHandle()
        surface.rc      = try app.renderer.createContext(renderHandle, physWidth, physHeight, mainSurface ? ref mainSurface.rc : null)
        surface.painter = Painter.create(app.renderer)

        surface.minSize = {128, 128}
        let w = Math.max(surface.minSize.x * surface.dpiScale, cast(f32, physWidth))
        let h = Math.max(surface.minSize.y * surface.dpiScale, cast(f32, physHeight))

        surface.sendResizeEvent(w, h)
    }

    internal mtd destroyRendering()
    {
        .vulkanOutput.close()
        if .app.renderer != null
        {
            .releasePictures()
            .app.renderer.deleteContext(ref .rc)
            .giveBackContext()
        }
    }

    // Releases the pictures of a surface that nobody sees any more. Its windows can wait for their release much longer.
    internal mtd releasePictures()
    {
        if .rt.colorBuffer.isValid() or .presentationTarget.colorBuffer.isValid()
        {
            if .rc.data
            {
                .app.renderer.setCurrentContext(.rc)
            }

            .app.renderer.deleteRenderTarget(ref .rt)
            .app.renderer.deleteRenderTarget(ref .presentationTarget)
            .giveBackContext()
        }
    }

    // Textures are created and released between frames, through whichever drawable is current:
    // without one, OpenGL drops the request. Hand over to the surface that stays.
    private mtd giveBackContext()
    {
        let main = .app.mainSurface
        if main and main != me and main.rc.data
        {
            .app.renderer.setCurrentContext(main.rc)
        }
    }

    // Schedules the surface and its complete window tree for destruction.
    mtd destroy()
    {
        .wnd.destroy()
        .hide()
    }

    // Copies a rectangle of the most recently painted frame in physical pixels. The rectangle
    // is clipped to the surface. Returns an empty image before painting or outside its bounds.
    mtd captureFrame(x, y, width, height: s32)->Image
    {
        if not .rt.colorBuffer.isValid() or width <= 0 or height <= 0
        {
            return {}
        }

        let left   = Math.max(x, 0)
        let top    = Math.max(y, 0)
        let right  = Math.min(cast(s64, x) + width, Math.min(.rt.colorBuffer.width, .rc.width))
        let bottom = Math.min(cast(s64, y) + height, Math.min(.rt.colorBuffer.height, .rc.height))
        if right <= left or bottom <= top
        {
            return {}
        }

        .app.renderer.setCurrentContext(.rc)
        return .app.renderer.readRenderTarget(ref .rt, left, top, cast(s32, right - left), cast(s32, bottom - top))
    }

    // Returns the root user view displayed by the surface.
    mtd const view()->*Wnd => .wnd.view

    // Changes the icon displayed in the surface title bar.
    mtd setIcon(icon: Icon)
        where .wnd.icon.imageList keeps icon
    {
        .wnd.icon = icon
        .invalidate()
    }

    // Sets the surface title, or clears it when `name` is `null`.
    //
    // The title strip displays it, and the task bar and window switcher use it to name the
    // window.
    mtd setTitle(name: maybe string)
        where ends any SurfaceWnd.name
    {
        .wnd.name.set(name)
        .applyNativeTitle()
        .invalidate()
    }

    // Forgets what a reset of the graphics device took from this surface, and repaints it whole.
    //
    // Its render targets now read as invalid and the next paint creates them again; a pending
    // presentation is dropped, because its pixels will never arrive.
    internal mtd recoverLostRendering()
    {
        #static if #os == Swag.TargetOs.Windows
        {
            .composition.close(glAvailable: false)
        }

        .presentedFrame = false
        .renderFailure.clear()
        .invalidate()
    }

    // Schedules the complete surface for repainting.
    mtd invalidate()
    {
        let sz = .size()
        .invalidateRect(Math.Rectangle{0, 0, sz.x, sz.y})
    }

    // Adds a rectangle in surface coordinates to the pending repaint region.
    mtd invalidateRect(rect: Math.Rectangle)
    {
        // Layout and hidden controls can invalidate an empty extent while their bounds change.
        // It owns no pixels and must not become a native scissor on an otherwise clean surface.
        if rect.width <= 0 or rect.height <= 0
        {
            return
        }

        if not .isDirty
        {
            .dirtyRect = rect
            .isDirty   = true
            return
        }

        let r = .dirtyRect.right()
        let b = .dirtyRect.bottom()
        .dirtyRect.x = Math.min(.dirtyRect.x, rect.x)
        .dirtyRect.y = Math.min(.dirtyRect.y, rect.y)
        .dirtyRect.setRight(Math.max(r, rect.right()))
        .dirtyRect.setBottom(Math.max(b, rect.bottom()))
    }

    // Schedules the last frame for presentation without painting it again.
    //
    // The desktop asks for it when a window appears or comes out from under another one. The
    // render target keeps the frame, so its content does not have to be drawn a second time.
    // Pending repaints are presented as usual.
    internal mtd invalidatePresentation()
    {
        .needsPresent = true
    }

    // Centers this surface over `from` without changing its size.
    mtd center(from: *Surface)
    {
        var pos = .position
        pos.x = from.position.horzCenter()
        pos.y = from.position.vertCenter()
        pos.x -= .position.width * 0.5
        pos.y -= .position.height * 0.5
        .setPosition(pos)
    }

    // Moves the selected surface edges inside the closest monitor's bounds.
    //
    // `topLeft` and `bottomRight` select which corners are constrained. `margin` keeps the
    // selected edges that many physical pixels away from the monitor boundary. If both corners
    // are selected and the surface is too large, the top left takes priority.
    mtd constrainPositionToScreen(topLeft = true, bottomRight = true, margin = 0_f32)
    {
        if .isMaximized or .isMinimized
        {
            return
        }

        // The surface position and the constraint work in physical desktop pixels.
        let monitor = Env.monitorForPoint(Math.Point{.position.x, .position.y})
        if monitor.physicalBounds.width <= 0 or monitor.physicalBounds.height <= 0
        {
            return
        }

        var np = .position

        if bottomRight
        {
            np.x = Math.min(np.x, monitor.physicalBounds.right() - margin - .position.width)
            np.y = Math.min(np.y, monitor.physicalBounds.bottom() - margin - .position.height)
        }

        if topLeft
        {
            np.x = Math.max(np.x, monitor.physicalBounds.x + margin)
            np.x = Math.min(np.x, monitor.physicalBounds.right() - margin)
            np.y = Math.max(np.y, monitor.physicalBounds.y + margin)
            np.y = Math.min(np.y, monitor.physicalBounds.bottom() - margin)
        }

        .setPosition(np)
    }

    private mtd createRT()->bool
    {
        if not .rt.colorBuffer.isValid() or
           .rt.colorBuffer.width < .rc.width or
           .rt.colorBuffer.height < .rc.height
        {
            // Grow each axis independently. Recomputing both from the current client size would
            // shrink one axis while growing the other, then allocate again when the drag reverses.
            let width       = Math.max(.rt.colorBuffer.width, .rc.width)
            let height      = Math.max(.rt.colorBuffer.height, .rc.height)
            let w           = (width + SurfaceRenderTargetStep - 1) / SurfaceRenderTargetStep * SurfaceRenderTargetStep
            let h           = (height + SurfaceRenderTargetStep - 1) / SurfaceRenderTargetStep * SurfaceRenderTargetStep
            let replacement = .app.renderer.createRenderTarget(w, h)
            if not replacement.colorBuffer.isValid()
            {
                return false
            }

            .app.renderer.deleteRenderTarget(ref .rt)
            .rt = replacement
            .invalidate()
        }

        return true
    }

    internal mtd paint()
    {
        // Keep the pending repaint until the native window has a drawable again.
        if .isMinimized
        {
            return
        }

        #static if #os == Swag.TargetOs.Windows
        {
            .applyPendingNativeResize()
        }

        .paintWnd(.wnd)
    }

    // Records whether the desktop is running a live border drag of this surface.
    //
    // The platform layer owns this state: the gesture belongs to the window manager and the
    // window tree only ever learns of it through the surface. A headless test stands in for that
    // layer to exercise content that holds work back for the duration of a drag.
    internal mtd setSizing(sizing: bool)
    {
        .isSizing = sizing
    }

    // Paints an explicit root through the surface pipeline. Headless tests use their detached
    // deterministic root; native surfaces use the SurfaceWnd selected by paint().
    internal mtd paintWnd(root: *Wnd)
    {
        if .app.renderingSuspended
        {
            return
        }

        if .paintToRenderTarget(root)
        {
            .needsPresent = not .presentRenderTarget()
        }
        else if .needsPresent and not .isDirty
        {
            // The render target still holds the whole frame: only its copy on the desktop is gone.
            .paintRecordUs, .paintTargetUs = 0
            .paintArea, .paintVertices, .paintBatches = 0
            .app.renderer.begin(.rc)
            .needsPresent = not .presentRenderTarget()
        }
    }

    private mtd paintToRenderTarget(root: *Wnd)->bool
    {
        root.flushLayout()
        if not .createRT()
        {
            return false
        }

        if not .isDirty
        {
            return false
        }

        // Round the dirty rectangle once, on the logical grid the painter clip uses:
        // deriving the physical clear scissor from the raw edges instead would put
        // the two on grids that disagree by one device pixel, leaving a cleared but
        // never-repainted seam along the dirty edge.
        var clipRect = .dirtyRect

        // A backdrop reads neighbouring pixels from this frame. Reconstruct the scene first,
        // including on caret/hover invalidations, instead of sampling last frame's material.
        if root.hasBackdrop()
        {
            clipRect = {0, 0, .position.width / .dpiScale, .position.height / .dpiScale}
        }

        clipRect.round()

        // The whole surface is rounded the same way: at a fractional density its logical size
        // is not a whole number, and a full pass must still be counted as one.
        var whole = Math.Rectangle{0, 0, .size().x, .size().y}
        whole.round()
        if clipRect.x <= 0 and
           clipRect.y <= 0 and
           clipRect.right() >= whole.right() and
           clipRect.bottom() >= whole.bottom()
        {
            .completePaints += 1
        }

        .paintedWnds = 0
        .skippedWnds = 0
        .dirtyRect   = {Swag.F32.Max, Swag.F32.Max, 0, 0}
        .isDirty     = false

        // A host that never runs the application loop accumulates nothing and keeps the
        // loop's delta, which is what makes a headless frame deterministic.
        let timing = ref .app.timing
        .paintDeltaSeconds = .unpaintedSeconds > 0 ? Math.min(.unpaintedSeconds, timing.maximumDeltaSeconds) : timing.deltaSeconds
        .unpaintedSeconds  = 0

        var traceWatch: Time.Stopwatch
        let tracing = .app.frameTrace.enabled
        if tracing
        {
            traceWatch.restart()

            // The counters belong to the built-in OpenGL renderer. An application drawing through
            // another one leaves them at zero, which is what it painted through this path.
            .app.rendererOgl.resetScratchCounters()
        }

        var cxt = PaintContext{painter: ref .painter, renderer: .app.renderer}
        cxt.renderer.begin(.rc)
        cxt.painter.begin()

        // The window hierarchy records logical units; the renderer maps them to the
        // physical render target through the surface scale.
        .painter.setContentScale(.dpiScale)

        var myRect = Math.Rectangle{0, 0, .position.width, .position.height}
        .painter.pushClippingRect(clipRect)
        .painter.setColorMaskFull()

        // Hierarchy paint
        .painter.pushClippingRect(root.surfaceRect())
        .painter.setColorMaskColor()
        root.paint(ref cxt)
        .painter.resetTransform()
        .painter.popClippingRect()

        if .app.options.showClipRect
        {
            var dbgColor = Random.shared().nextU32() & 0x00FFFFFF
            dbgColor |= 0x55000000
            .painter.fillRect(clipRect, Color.fromArgb(dbgColor))
        }

        // Order matters. An antialiased pen stroke replays through the renderer's no-overlap
        // path, which clears the destination alpha of the whole scissor region to use it as a
        // scratch channel and leaves it at zero — so the outline must come first, before any
        // pass whose alpha has to survive to the compositor. The silhouette then premultiplies
        // the body ink and stamps its coverage, and the shadow pass erases the margin before
        // laying the shadow down, so it relies on the silhouette's fringe being in place.
        let body   = .bodyShape()
        let radius = .cornerRadius()
        .paintBorder(body, radius)
        if .clipInsideOpaqueBody(body, radius)
        {
            .painter.setColorMaskAlpha()
            .painter.setBlendingMode(.Copy)
            .painter.fillRect(body, Argb.Black)
        }
        else
        {
            let bands = .bodyEdgeBands(body, radius)
            .paintSilhouette(body, radius, bands)
            .paintShadowOutsideBody(body, radius, bands)
        }

        .painter.end()

        .paintRecordUs = 0
        .paintVertices = 0
        .paintBatches  = 0
        if tracing
        {
            .paintRecordUs = traceWatch.elapsedMicroseconds()
            .paintVertices = .painter.vertexBuffer.count
            .paintBatches  = .painter.commandBuffer.count
            traceWatch.restart()
        }

        // Paint to surface render target. The direct scissor works in physical
        // render-target pixels, unlike painter clip rectangles which stay logical.
        var physClip = clipRect
        physClip.x      = Math.round(clipRect.x * .dpiScale)
        physClip.y      = Math.round(clipRect.y * .dpiScale)
        physClip.width  = Math.round(clipRect.right() * .dpiScale) - physClip.x
        physClip.height = Math.round(clipRect.bottom() * .dpiScale) - physClip.y

        with cxt
        {
            .renderer.bindRenderTarget(ref me.rt, vp: ref myRect)
            .renderer.setScissorRect(physClip)
            .renderer.clear()
            catch .renderer.draw(ref me.painter) as e
            {
                me.renderFailure = Errors.message(e)
                .renderer.unbindRenderTarget()
                me.finishFrameWithoutPresent()
                me.invalidate()
                return false
            }

            .renderer.unbindRenderTarget()
        }

        .renderFailure.clear()

        .paintTargetUs = 0
        .paintArea     = 0
        if tracing
        {
            .paintTargetUs = traceWatch.elapsedMicroseconds()
            .paintArea     = cast(u64, (physClip.width * physClip.height))
        }

        return true
    }

    private mtd finishFrameWithoutPresent()
    {
        if .app.renderer is Pixel.RenderOgl as ogl
        {
            ogl.finishFrameWithoutPresent()
        }
        else
        {
            .app.renderer.end()
        }
    }

    private mtd presentRenderTarget()->bool
    {
        var traceWatch: Time.Stopwatch
        let tracing = .app.frameTrace.enabled
        if tracing
        {
            traceWatch.restart()
        }

        let native = .app.usesNativeWindows()

        // Offscreen consumers read the painted target directly.
        if native
        {
            var target  = ref .rt
            let dimmed  = .hasDisabledTint()
            let opacity = .frameOpacity()
            if dimmed or opacity < 1
            {
                if not .tintRenderTargetForPresentation(dimmed, opacity)
                {
                    .finishFrameWithoutPresent()
                    .invalidate()
                    return false
                }

                target = ref .presentationTarget
            }
            else
            {
                .colorDisabled = Argb.White
            }

            if .app.vulkanRequested
            {
                var presented = false
                catch { presented = try .presentVulkanTarget(target) } as error
                {
                    .renderFailure = Errors.message(error)
                }

                if not presented
                {
                    .finishFrameWithoutPresent()
                    return false
                }

                .renderFailure.clear()
            }
            else if not (catch .presentNativeTarget(target) orelse false)
            {
                if .renderFailure.isEmpty()
                {
                    .renderFailure = "OpenGL could not copy the window presentation target"
                }

                .finishFrameWithoutPresent()
                .invalidate()
                return false
            }
        }

        var presentUs = 0_u64
        if tracing
        {
            presentUs = traceWatch.elapsedMicroseconds()
        }

        .app.renderer.end()
        if native
        {
            .presentedFrame = true
        }

        if tracing
        {
            let swapUs = traceWatch.elapsedMicroseconds() - presentUs
            .app.frameTrace.addSurface(.paintRecordUs, .paintTargetUs, presentUs, swapUs, .paintArea, .paintVertices, .paintBatches)
            .app.frameTrace.addSavings(.app.rendererOgl.scratchClearedPixels, .app.rendererOgl.scratchFullPixels)
        }

        return true
    }

    // Applies the disabled tint and window opacity to the GPU presentation target.
    private mtd tintRenderTargetForPresentation(dimmed: bool, opacity: f32)->bool
    {
        // Tint one texel per pixel at the native drawable's device scale.
        .painter.begin()
        .painter.setContentScale(1)
        .painter.setDefaultShader(.Simple)
        .painter.setColorMaskFull()
        .painter.setInterpolationMode(.Pixel)
        .painter.setBlendingMode(.Copy)

        if dimmed
        {
            let destination = .app.theme.colors.surfaceDisabled
            let next        = Color.lerp(.colorDisabled, destination, .paintDeltaSeconds)
            .colorDisabled = next == .colorDisabled ? destination : next
            if .colorDisabled != destination
            {
                .isDirty = true
                .dirtyRect.clear()
            }
        }
        else
        {
            .colorDisabled = Argb.White
        }

        let dstRect = Math.Rectangle{0, 0, cast(f32, .rc.width), cast(f32, .rc.height)}
        let tint    = Color.lerp(Color{}, .colorDisabled, opacity)

        .painter.drawTexture(dstRect, dstRect, .rt.colorBuffer, tint)
        .painter.end()

        if not .presentationTarget.colorBuffer.isValid() or
           .presentationTarget.colorBuffer.width != .rc.width or
           .presentationTarget.colorBuffer.height != .rc.height
        {
            let replacement = .app.renderer.createRenderTarget(.rc.width, .rc.height)
            if not replacement.colorBuffer.isValid()
            {
                return false
            }

            .app.renderer.deleteRenderTarget(ref .presentationTarget)
            .presentationTarget = replacement
        }

        .app.renderer.bindRenderTarget(ref .presentationTarget)
        defer .app.renderer.unbindRenderTarget()
        catch .app.renderer.draw(ref .painter) as e
        {
            .renderFailure = Errors.message(e)
            return false
        }

        return true
    }

    // `width` and `height` are in physical pixels; the window tree receives the
    // logical size derived through the surface scale.
    private mtd sendResizeEvent(width, height: f32)
    {
        .rc.width        = cast(s32, width)
        .rc.height       = cast(s32, height)
        .position.width  = width
        .position.height = height

        let sz  = .size()
        let sdw = .shadowMargin()
        .wnd.setPosition(Math.Rectangle{sdw, sdw, sz.x - 2 * sdw, sz.y - 2 * sdw})

        // All pixels in the new extent need repainting. Damage outside it would
        // waste work clearing the retained target when the window shrinks.
        .dirtyRect = {0, 0, sz.x, sz.y}
        .isDirty   = width > 0 and height > 0
    }

    // Returns the transparent margin, in logical units, the surface keeps around its body.
    //
    // The drop shadow is cast into it, so a surface that takes no shadow keeps none of it and its
    // body fills the window. A maximized surface keeps its margin: the window is made that much
    // larger than the work area, so the body still covers the screen and the margin is what hangs
    // off the edges — see the maximized placement in the platform layer.
    //
    // A [[Gui.SurfaceFlags.Sheet]] keeps the reach of the floating shadow, the widest of its four
    // sides; any other surface keeps [[Gui.ThemeMetrics.surfaceWnd_ShadowSize]].
    mtd const shadowMargin()->f32
    {
        if .directPresentation or .flags.has(.NoShadow)
        {
            return 0
        }

        if .flags.has(.Sheet)
        {
            return .app.theme.floatingShadowMargin()
        }

        return .app.theme.metrics.surfaceWnd_ShadowSize
    }

    // Returns the themed corner radius, or zero when rounding is disabled by the surface state.
    mtd const cornerRadius()->f32
    {
        if .directPresentation or .isMaximized or .flags.has(.NoShadow)
        {
            return 0
        }

        if .flags.has(.Sheet)
        {
            return .app.theme.metrics.corner_Floating
        }

        return .app.theme.metrics.surfaceWnd_CornerRadius
    }

    // Returns the rectangle the outline, the silhouette and the shadow all work from.
    //
    // The three are passes over one shape and have to agree to the pixel, so the rounding
    // happens once, here — and on the DEVICE grid, not the logical one. A whole logical
    // coordinate lands between two device pixels at any fractional display scale whenever the
    // window's physical size makes it so, and the edge then reads as a half-covered column
    // whose look changes with the size parity — the same window came back crisp or soft
    // depending on the size the last session saved.
    private mtd const bodyShape()->Math.Rectangle
    {
        let k    = .dpiScale
        let body = .wnd.surfaceRect()
        let l    = Math.round(body.x * k) / k
        let t    = Math.round(body.y * k) / k
        let r    = Math.round(body.right() * k) / k
        let b    = Math.round(body.bottom() * k) / k
        return Math.Rectangle{l, t, r - l, b - t}
    }

    // A rounded body is solid across its middle in either axis. Leave room for the
    // antialiased fringe and pixel snapping at the flat edges and the start of each arc.
    private mtd const clipInsideOpaqueBody(body: Math.Rectangle, radius: f32)->bool
    {
        let clip = .painter.clippingRect()
        if radius <= 0
        {
            return body.contains(clip)
        }

        let fringe = Math.ceil(1 / .dpiScale) + 1
        var center = body
        center.inflate(-fringe)
        if not center.contains(clip)
        {
            return false
        }

        return (clip.y >= center.y + radius and clip.bottom() <= center.bottom() - radius) or
               (clip.x >= center.x + radius and clip.right() <= center.right() - radius)
    }

    // Partition the clip outside the known opaque center. Rounded corners, antialiasing
    // and the transparent margin all lie in these disjoint bands.
    private mtd const bodyEdgeBands(body: Math.Rectangle, radius: f32)->[4] Math.Rectangle
    {
        var interior = body
        interior.inflate(-Math.max(radius, 0) - Math.ceil(1 / .dpiScale) - 1)
        interior.round()

        let clip = .painter.clippingRect()
        if interior.isEmpty()
        {
            return [clip, Math.Rectangle{}, Math.Rectangle{}, Math.Rectangle{}]
        }

        let top    = Math.clamp(interior.y, clip.y, clip.bottom())
        let bottom = Math.clamp(interior.bottom(), top, clip.bottom())
        let left   = Math.clamp(interior.x, clip.x, clip.right())
        let right  = Math.clamp(interior.right(), left, clip.right())
        return [Math.Rectangle{clip.x, clip.y, clip.width, top - clip.y},
                Math.Rectangle{clip.x, bottom, clip.width, clip.bottom() - bottom},
                Math.Rectangle{clip.x, top, left - clip.x, bottom - top},
                Math.Rectangle{right, top, clip.right() - right, bottom - top}]
    }

    // Strokes the outline of the surface, above everything the hierarchy painted.
    //
    // The outline is chrome and belongs on top. Drawn with the caption instead, it was covered by
    // whatever docked against an edge: the stroke snaps to whole device pixels, so past 100% it
    // is wider than the room the caption reserves for it, and the line read at full strength
    // beside the caption, which nothing covers, and at half strength down the sides.
    private mtd paintBorder(body: Math.Rectangle, radius: f32)
    {
        if not .flags.has(.Border)
        {
            return
        }

        var pen = Pen.createSolid(.wnd.themeColors().wnd_Border, .painter.hairline(.app.theme.metrics.wnd_BorderSize))
        pen.borderPos = .Inside

        // A scrolling viewport lies inside the outline. Reject it before recording a stroke:
        // the overlap-safe renderer would otherwise clear alpha across its whole bounding box
        // even when every edge of that stroke is clipped away.
        var interior = body
        interior.inflate(-Math.max(radius, pen.size) - Math.ceil(1 / .dpiScale) - 1)
        if not interior.isEmpty() and interior.contains(.painter.clippingRect())
        {
            return
        }

        .painter.resetTransform()
        .painter.setColorMaskColor()
        if interior.isEmpty()
        {
            .paintBorderShape(body, radius, pen)
            return
        }

        // An outline is sparse even when its bounding box covers the whole window. Keep its
        // overlap-safe alpha clears on four disjoint edge strips, rather than clearing the
        // document's entire viewport just to draw the two visible side edges.
        let size = .size()
        let strips: [4] Math.Rectangle = [
            Math.Rectangle{0, 0, size.x, interior.y},
            Math.Rectangle{0, interior.bottom(), size.x, size.y - interior.bottom()},
            Math.Rectangle{0, interior.y, interior.x, interior.height},
            Math.Rectangle{interior.right(), interior.y, size.x - interior.right(), interior.height}]
        for strip in strips where strip.intersects(.painter.clippingRect())
        {
            .painter.pushClippingRect(strip)
            .paintBorderShape(body, radius, pen)
            .painter.popClippingRect()
        }
    }

    private mtd paintBorderShape(body: Math.Rectangle, radius: f32, pen: Pen)
    {
        if radius > 0
        {
            .painter.drawRoundRect(body, radius, radius, pen)
        }
        else
        {
            .painter.drawRect(body, pen)
        }
    }

    // Casts the themed drop shadow into the transparent margin, outside the body.
    //
    // The compositor reads this window premultiplied, so a margin pixel must carry ink times
    // coverage — and the hierarchy leaves it carrying full-strength ground ink under no
    // coverage at all, because it paints the body as a square through a colour-only mask. The
    // pass therefore first erases its whole region to premultiplied nothing with a transparent
    // 'Copy' fill, then blends the shadow onto that clean ground: alpha-compositing shadow ink
    // over transparent black accumulates exactly ink times coverage in the colour channels and
    // coverage in alpha, which is the premultiplied value the compositor expects. The region
    // excludes the body and the silhouette's antialiased fringe, so the arc pixels the
    // silhouette premultiplied stay untouched.
    private mtd paintShadowOutsideBody(body: Math.Rectangle, radius: f32, bands: [..] const Math.Rectangle)
    {
        if .isMaximized or .shadowMargin() <= 0
        {
            return
        }

        .painter.startClippingRegion()
        for band in bands where not band.isEmpty()
        {
            .painter.fillRect(band, Argb.White)
        }

        .painter.setClippingRegionMode(.Clear)
        for band in bands where not band.isEmpty()
        {
            .painter.pushClippingRect(band)
            if radius > 0
            {
                .painter.fillRoundRect(body, radius, radius, Argb.White)
            }
            else
            {
                .painter.fillRect(body, Argb.White)
            }

            .painter.popClippingRect()
        }

        .painter.endClippingRegion()

        .painter.setColorMaskFull()
        for band in bands where not band.isEmpty()
        {
            .painter.pushClippingRect(band)
            .painter.setBlendingMode(.Copy)
            .painter.fillRect(band, Color.fromArgb(Argb.Zero))
            .painter.setBlendingMode(.Alpha)
            .castShadow(body, radius)
            .painter.popClippingRect()
        }

        .painter.resetClippingRegion()
    }

    // Draws the shadow `body` casts: a window's drop shadow, or the floating shadow of a sheet.
    private mtd castShadow(body: Math.Rectangle, radius: f32)
    {
        // A sheet floats over its owner the way the lens and the inspector float over the work.
        let theme = .app.theme
        if .flags.has(.Sheet)
        {
            theme.drawFloatingShadow(ref .painter, body, radius)
            return
        }

        let metrics = ref theme.metrics
        var lifted  = body
        lifted.offset(metrics.surfaceWnd_ShadowOffsetX, metrics.surfaceWnd_ShadowOffsetY)
        .painter.fillShadow(lifted, radius, metrics.surfaceWnd_ShadowSpread, theme.colors.wnd_Shadow)
    }

    // Presses one of the two standard buttons of the surface, when there is one to press.
    //
    // The button receives Enter the way a focused widget does. A hidden or disabled button, or
    // one detached from this surface, does not answer.
    private mtd pressStandardButton(button: maybe *Wnd)->bool
    {
        if not button or button.surface != me
        {
            return false
        }

        if not button.isVisible() or not button.isEnabled()
        {
            return false
        }

        return button.sendKeyPress(Input.Key.Return)
    }

    // Stamps the silhouette of the surface: its coverage into the alpha channel, and that
    // same coverage multiplied into the body ink.
    //
    // The compositor reads this window premultiplied, so the alpha channel — and not the
    // window rectangle — is what the user sees the surface as, and every pixel's colour must
    // carry its coverage. Inside the body the coverage is one and the ink is untouched; along
    // the antialiased edge of the arc it is fractional, and multiplying the ink by it
    // ([[Pixel.BlendingMode.DstIn]]) is what keeps the corner from compositing brighter than
    // both the window and the desktop behind it.
    private mtd paintSilhouette(rect: Math.Rectangle, radius: f32, bands: [..] const Math.Rectangle)
    {
        .painter.resetTransform()

        // A rectangular silhouette has unit coverage, so multiplying its ink would be
        // an identity pass over every pixel of a maximized window.
        if radius > 0
        {
            .painter.setColorMaskColor()
            .painter.setBlendingMode(.DstIn)
            for band in bands where not band.isEmpty()
            {
                .painter.pushClippingRect(band)
                .painter.fillRoundRect(rect, radius, radius, Argb.White)
                .painter.popClippingRect()
            }
        }

        .painter.setBlendingMode(.Alpha)

        // Stamp the same coverage into the alpha channel.
        .painter.setColorMaskAlpha()
        if radius > 0
        {
            .painter.fillRoundRect(rect, radius, radius, Argb.Black)
        }
        else
        {
            .painter.fillRect(rect, Argb.Black)
        }
    }

    // Remembers the accepted focus for the next activation of this surface.
    internal mtd noteFocus(wnd: *Wnd, reason: FocusReason, allowNone: bool)
        where .focusWnd keeps wnd
    {
        .focusWnd        = wnd
        .focusAllowsNone = allowNone
        if reason != .Restore
        {
            .savedFocusReason = reason
        }
    }

    internal mtd forgetFocus(wnd: *Wnd)
    {
        if .focusWnd == wnd or wnd.isAncestorOf(.focusWnd)
        {
            .focusWnd = null
        }
    }

    // Removes the logical keyboard focus when the native surface loses it, while retaining the
    // recorded stop for [[Gui.Surface.restoreFocus]]. The native transition cannot be vetoed, so
    // it emits `Lost` directly after publishing that no window currently owns the keyboard.
    internal mtd loseKeyboardFocus()
    {
        let focused = .app.keyboardFocusWnd
        if not focused or focused.surface != me
        {
            return
        }

        .app.updateKeyboardFocus(null, false)
        focused.invalidateFocusDecoration()

        var evt = FocusEvent{kind: FocusEvent.Kind.Lost}
        focused.sendEvent(ref evt)
        if focused.surface
        {
            focused.ownerNotifyEvent(.ChildFocusChanged)
        }

        // A Lost callback may deliberately put the keyboard somewhere else. That transition
        // owns the resulting focus and the surfaces it already invalidated.
        if .app.keyboardFocusWnd
        {
            return
        }

        .defaultButton?.invalidate()
        .wnd.ownerNotifyEvent(.ChildFocusChanged)
    }

    // Clears the keyboard focus and its saved return point on this surface.
    //
    // Use this when replacing a page: the next page starts without a chosen control, while its
    // first Tab can still enter the traversal. A temporary native deactivation keeps the return
    // point instead, and the surface goes back to the control the reader was using.
    mtd clearFocus()
    {
        if .app.keyboardFocusWnd and .app.keyboardFocusWnd.surface == me
        {
            .loseKeyboardFocus()
        }

        // A Lost callback can deliberately choose another control. Its transition owns the
        // new saved point; clearing it here would make the next native activation forget it.
        if .app.keyboardFocusWnd and .app.keyboardFocusWnd.surface == me
        {
            return
        }

        .focusWnd = null
    }

    // Restores a remembered recipient that is still reachable on this surface. A missing
    // recipient leaves the surface ready for its next explicit keyboard or pointer action.
    internal mtd restoreFocus()->bool
    {
        let focused = .focusWnd
        if not focused or focused.surface != me
        {
            return false
        }

        return focused.requestFocus(.Restore, .focusAllowsNone)
    }

    // Applies the surface-wide keyboard navigation to a key nobody claimed, and reports whether
    // it was used.
    //
    // Tab and Shift+Tab walk the whole ring of [[Gui.FocusOrder]]; the four arrows walk the group
    // the focus stands in, so an action bar answers Left and Right by choosing between its own
    // actions. Enter and Escape press [[Gui.Surface.defaultButton]] and
    // [[Gui.Surface.cancelButton]]. In a dialog, Escape first moves focus out of a text editor
    // to the dialog itself, preserving its text. Every other key belongs to whatever holds the focus, which is
    // why this runs only once the focused window and its parents have all declined the event —
    // a field keeps its caret arrows and a list keeps its rows without knowing a traversal exists.
    //
    // The arrows navigate bare only. Shift, Control, and Alt turn an arrow into a gesture of its
    // own — extend a selection, jump by word, reach a drop-down — and a surface that answered
    // those would take them from the control that declined this press but means to claim the next.
    internal mtd navigateKey(from: *Wnd, key: Input.Key, modifiers: Input.KeyModifiers)->bool
    {
        switch key
        {
        case .Tab:
            if modifiers != .None and modifiers != .Shift
            {
                return false
            }

            return from.traverseFocus(modifiers == .None, inGroup: false, reason: .Navigation)

        case .Left, .Up, .Right, .Down:
            if modifiers != .None
            {
                return false
            }

            let forward = key == .Right or key == .Down
            return from.traverseFocus(forward, inGroup: true, reason: .Navigation)

        case .Return:
            if modifiers != .None
            {
                return false
            }

            return .pressStandardButton(.defaultButton)

        case .Escape:
            if modifiers != .None
            {
                return false
            }

            if .view() is Dialog
            {
                var field: maybe *Wnd = from
                while field and field != .view()
                {
                    if field is EditBox or field is RichEditCtrl
                    {
                        .view().setSurfaceFallbackFocus()
                        return true
                    }

                    field = field.parent
                }
            }

            return .pressStandardButton(.cancelButton)

        default:
            break
        }

        return false
    }

    // Replaces and destroys the current user view, then attaches `view` to this surface.
    mtd setView(view: *Wnd)
        where .wnd.view keeps view
        where me keeps view
        where view.parent keeps me
        where ends any Wnd.children
    {
        if .wnd.view != null
        {
            if .wnd.view == view
            {
                return
            }

            .wnd.view.destroy()
        }

        view.setParent(.wnd)
        view.sendToBack()
        .wnd.view = view
        .wnd.sendResizeEvent()
    }

    internal mtd serializeState(ser: *Serializer) fail
    {
        // Save position and surface state
        if .wnd.view != null and .wnd.view.id != null
        {
            // What is persisted is the window the user sized, with the transparent margin taken
            // back out of it. The margin is chrome the theme owns: left in the stored rectangle,
            // an application would come back that much smaller every time the theme reached
            // further with its shadow, and a form tuned to its card would lose its last row.
            let margin = .shadowMargin() * .dpiScale

            if not ser.isReading()
            {
                .savedDpiScale = .dpiScale
                .position.inflate(-margin)
                .restoredPosition.inflate(-margin)
            }

            defer if not ser.isReading()
            {
                .position.inflate(margin)
                .restoredPosition.inflate(margin)
            }

            // The size the application asked for, kept across the read below so a surface that
            // cannot be resized can put it back.
            let declaredSize = Math.Point{.position.width, .position.height}

            var errOutcome: Swag.Error
            catch ser.serialize(.wnd.view.id, .wnd.view.id ? Hash.Crc32.compute(.wnd.view.id) : 0, ref .state) into errOutcome
            let err = errOutcome.value()
            if err == null and ser.isReading()
            {
                // Bounds were saved in physical pixels of the monitor of that
                // session. When the target monitor uses another scale, rescale the
                // sizes so the surface keeps its logical dimensions. The monitor
                // scale is derived from DPI-virtualized integer widths and is a
                // fraction of a percent off the exact window scale, so an exact
                // comparison would rescale by ~0.9998 on every launch and shrink
                // the window forever; a real scale change is at least 25%.
                if .savedDpiScale > 0
                {
                    let target = Env.monitorForPoint(Math.Point{.position.x, .position.y})
                    if target.scaleFactor > 0 and Math.abs(target.scaleFactor - .savedDpiScale) > 0.02 * .savedDpiScale
                    {
                        let factor = target.scaleFactor / .savedDpiScale
                        .position.width          *= factor
                        .position.height         *= factor
                        .restoredPosition.width  *= factor
                        .restoredPosition.height *= factor
                    }
                }

                // The margin goes back on at the scale of this session, after any rescale above.
                .position.inflate(margin)
                .restoredPosition.inflate(margin)

                // A surface the user cannot resize comes back where it was, not how big it was.
                // Its size belongs to the application: a stored one was written by a build whose
                // layout may since have changed, and there is no grip to correct it with — so a
                // window redesigned to be smaller would open at its old size forever, holding
                // content arranged for neither. The top left is still the reader's to keep.
                if not .flags.has(.Resizable)
                {
                    .position.width          = declaredSize.x
                    .position.height         = declaredSize.y
                    .restoredPosition.width  = declaredSize.x
                    .restoredPosition.height = declaredSize.y
                    .isMaximized             = false
                }

                if .isMaximized
                {
                    .setPosition(.restoredPosition)
                    .isMaximized = false
                    .showMaximized()
                }
                else
                {
                    // setPosition overwrites `.position`, which its argument would otherwise borrow.
                    .setPosition(#copy .position)
                }
            }
        }

        try .wnd.serializeState(ser)
    }
}
