#global public

using Core, Swag, Serialization

// Callback invoked with the application that is processing a frame.
alias FrameCallback = func||(*Application)

// Ground color of the Swag product mark: the ink tile its glyph is cut from.
//
// The window glyph and the About mark key this ground out of the application icon, so they need
// no second copy of the icon. The two mark colors are the identity colors and nothing else: a
// mark that drifts from them stops being one.
const MarkInk = Ink

// Glyph color of the Swag product mark, drawn over [[Gui.MarkInk]].
const MarkVoltage = Voltage

// Contrast ratio the glyph of a mark owes a ground before that ground may show it without its tile.
//
// Three is where a shape stops being separated from what it is drawn over.
const MarkGlyphContrast = 3.0_f32

// Returns whether `ground` can show a product mark in its own colors with its tile keyed out.
//
// It is the one question that decides which colored cut of the mark a ground takes, so it is
// named rather than written inside the paint: a dark ground shows the glyph alone, and a light
// one keeps the tile, because Voltage on paper is a mark nobody sees.
func markReadsOn(ground: Pixel.Color)->bool => MarkVoltage.contrastRatio(ground) >= MarkGlyphContrast

// Selects which of the two shipped themes an application wears.
//
// The values are the persisted numbers of an appearance choice, so a stored setting keeps its
// meaning across releases.
enum AppearanceTheme
{
    Dark     = 0     // Encre, the dark theme.
    Light    = 1     // Papier, the light theme.
    System   = 2     // Encre or Papier, following the light or dark setting of the operating system.
    Document = 3     // Encre or Papier, resolved by a document-aware [[Gui.AppearanceButton]].
}

// Themes in persisted index order: Dark, Light, System.
const AppearanceThemeValues: [3] AppearanceTheme = [.Dark, .Light, .System]

// Names a window that waits for the end of a task. The task knows the number and not the window, which can be gone first.
// One press or release of a mouse button, as the native queue gave it.
internal struct PendingMouseButton
{
    button:    Input.MouseButton
    pressed:   bool
    position:  Math.Point             // Where the pointer was, in physical screen pixels.
    modifiers: Input.KeyModifiers
    timeMs:    u32                    // Native message time, which wraps.
}

internal struct TaskTarget
{
    id:       u64
    #[Swag.View]
    late wnd: *Wnd
}

// Owns GUI resources, top-level surfaces, input state, and the event loop.
struct Application
{
    using native: ApplicationNative     // Platform-specific application state.

    public
    {
        sigFrame: SigArray!{FrameCallback}     // Emitted after each processed frame.

        options: ApplicationOptions     // Diagnostics and development options.
        appIcon: Pixel.Image            // Icon used for native windows created by the application.
    }

    // The cuts of `appIcon`, uploaded the first time a window asks for one, so the window shows
    // the same mark as the taskbar without the application saying so twice. Which of the two
    // colored cuts a ground takes is decided in [[Gui.Application.appIconAt]]; the window glyph
    // is [[Gui.Application.appGlyph]].
    appIconList:      ImageList     // The glyph alone, its ink ground keyed out.
    appIconTileList:  ImageList     // The mark as it ships: the glyph on its ink tile.
    appIconGlyphList: ImageList     // The glyph alone in white, tinted by whoever draws it.
    appIconLoaded:    bool

    public
    {
        // Named resources of the application: theme art, fonts, theme sheets, and language files.
        //
        // The embedded content of every loaded module registers itself as the fallback, so a
        // bare application needs no configuration; add a disk folder before creating the first
        // surface to let files override any of those names.
        resources: Resources.Bundle

        readonly
        {
            late renderer: Pixel.IRenderer     // Renderer selected before the first surface is created.
        }
    }

    #[Swag.View]
    rendererGpu:            maybe *Pixel.RenderGpu
    vulkanRequested:        bool
    vulkanOptions:          Gpu.VulkanDeviceOptions
    vulkanServices:         maybe Gpu.WindowDeviceServicesFactory
    #[Swag.View]
    vulkan:                 maybe *Gpu.VulkanDevice
    vulkanPresentPipelines: [2] Gpu.PipelineHandle
    deterministicStreaming: bool     // Headless hosts limit streaming turns by work alone.

    public
    {
        late theme:  *Theme             // Active application theme.
        style:       ThemeStyle         // Root style inherited by surface window trees.
        keyboard:    Input.Keyboard     // Keyboard state for the current and previous frames.
        mouse:       Input.Mouse        // Mouse state for the current and previous frames.
        #[Swag.View]
        mainSurface: maybe *Surface     // First surface, whose destruction requests application shutdown.

        // Surfaces of the application, in creation order.
        //
        // The list is maintained by the application: create and destroy surfaces through its own
        // API so the modal stack and the render loop stay consistent.
        readonly surfaces: Array!{*Surface}

        animator: Animator     // Shared finite-animation scheduler.

        // Frame and input bookkeeping. Reading it tells what the application is doing this frame;
        // writing it from outside would desynchronize the loop from the window tree.

        readonly
        {
            timing:           Time.FrameTiming               // Timing of the frame being run.
            motionPreference: MotionPreference = .System     // Application override of the platform motion preference.
            appearance:       AppearanceTheme  = .Dark       // Theme choice applied by [[Gui.Application.setAppearance]].
            isActivated:      bool     // Whether one of this application's native windows is the active one.
        }
    }

    // Keyboard recipient and pointer routing state.
    #[Swag.View]
    keyboardFocusWnd:     maybe *Wnd         // Window currently holding the keyboard focus.
    pointerFocusEpoch:    u64                // Detects a pointer press during a focus callback.
    focusRevision:        u64                // Changes whenever the keyboard recipient changes.
    #[Swag.View]
    mouseCaptureWnd:      maybe *Wnd         // Window currently holding the mouse capture.
    #[Swag.View]
    mouseEnterWnd:        maybe *Wnd         // Window the mouse last entered.
    #[Swag.View]
    mouseTargetWnd:       maybe *Wnd         // Window that receives the motion being dispatched.
    nativeMouseButtons:   bool               // The native adapter dispatches queued mouse-button transitions.
    nativeKeyboardEvents: bool               // The native adapter dispatches queued keyboard transitions.

    pendingMouseButtons: Array!{PendingMouseButton}      // Queued transitions not yet delivered.
    heldMouseButtons:    [Input.MouseButton]bool         // Buttons whose press was delivered, without the release.
    pressTimes:          [Input.MouseButton]u32          // Time of the last single press, for double clicks.
    pressPositions:      [Input.MouseButton]Math.Point   // Position of the last single press.
    #[Swag.View]
    nativeFocusSurface:   maybe *Surface     // Surface confirmed by the native keyboard-focus backend.

    #static if #os == Swag.TargetOs.Windows
    {
        borderResizeSurface: maybe *Surface
    }

    // Drag and drop tracking. A gesture carrying a payload gets no mouse events at all, so the
    // window it is over and the position it reached are followed apart from the pointer state.
    #[Swag.View]
    dragEnterWnd:  maybe *Wnd     // Window the drag last entered, or `null` outside a gesture.
    dragScreenPos: Math.Point     // Last position a drag reported, in physical screen pixels.

    public
    {
        // The application's tool tip, and the signal its links report through.
        //
        // The tool tip belongs here for the same reason the focus and the drag do: it is one
        // pointer's state over one window tree. Held per process instead, two applications in a
        // process share one tip, and a test that leaves one open hands it to the next test — which
        // then destroys a window whose surface has already gone.
        toolTip: ToolTip.State

        // Whether the keyboard focus must be shown.
        //
        // Keyboard traversal turns it on and a pointer press turns it off, so a control acted on
        // with the mouse keeps the focus without a ring around it while a surface being driven from
        // the keyboard always says where the keyboard is. Widgets read it through
        // [[Gui.Wnd.hasVisibleFocus]].
        readonly focusVisible: bool

        frameCursor: Cursor            // Cursor selected for the current frame.
        fadeDisabledSurface = true     // Whether modal-disabled surfaces fade toward the disabled theme color.
    }

    // Work a dialog runs on a task opens a progress box only once it has lasted this long. A
    // test host sets it out of reach, so the box never depends on the speed of the machine.
    workProgressDelayMs: u64 = 160
    workInFlight:        u32     // Tasks a dialog is waiting for.

    // What the desktop would answer, when a test host answers in its place so that no layout
    // depends on the machine: the drives a file browser lists and the area popups stay within.
    fixedDriveRoots: Array!{String}     // Empty lists the drives of the machine.
    fixedWorkArea:   Math.Rectangle     // Empty asks the monitor under the point.

    // Retired PDF jobs release their snapshots as soon as the worker exits. The callbacks
    // only join at application shutdown, when there is no frame left to keep responsive.
    retiredPdfWorkers: Array!{func||(bool)->bool}

    // Run-loop state. It only means something to the loop that owns it.
    postedEvents:             Array!{IEvent}                     // Events queued from any thread, drained each frame.
    postDestroy:              Array!{*Wnd}                       // Windows to destroy once the frame is over.
    pendingTaskNotifications: Swag.AtomicValue!{u32}             // Callbacks still able to post to this application.
    taskTargets:              Array!{TaskTarget}                 // Windows that wait for the end of a task, under 'mutexPostedEvents'.
    lastTaskTarget:           u64                                // Number given to the last of 'taskTargets'.
    hookOnEvent:              Array!{*Wnd}                       // Windows watching every event of the application.
    endModalExit:             maybe WndId                        // Result the innermost modal loop exits with.
    inModalLoop:              u32                                // Depth of the modal loop nesting.
    quitCode:                 s32                                // Exit code the run loop returns.
    mustQuit:                 bool                               // Whether the run loop stops at the end of the frame.
    endModal:                 bool                               // Whether the innermost modal loop stops.
    mutexPostedEvents:        Swag.Mutex                         // Guards 'postedEvents' and 'taskTargets' against other threads.
    timers:                   Array!{*Timer}                     // Active timers, and those of `timersToDelete`.
    timersToDelete:           Array!{*Timer}                     // Removed timers, released with `toDelete`.
    frameEvents:              Array!{*Wnd}                       // Windows asking for a per-frame event.
    modalSurfaces:            Array!{*Surface}                   // Surface stack of the nested modal loops.
    modalWatch:               maybe func||(*Surface)->String     // Set by a test host: why the modal `surface` must not wait any longer, or nothing.
    toDelete:                 Array!{struct { ptr: maybe *void, type: *const Swag.TypeInfo }}     // Deferred deletions.
    #[Swag.View]
    retiredThemes:            maybe *ThemeQueue                  // Themes that no style uses any more, released with `toDelete`.
    systemReducedMotion:      bool                               // Platform client-area-animation preference.
    systemPrefersLight:       bool                               // Whether the platform asks applications for a light theme.
    inClockFrame:             bool                               // Whether a clock frame runs inside a desktop loop.
    cursorHidden:             bool                               // Whether the application hides the native pointer until it moves.

    public
    {
        // Number of frames after which the run loop stops, or zero for no limit.
        //
        // A test or a scripted run sets it to bound the loop without a user closing the window;
        // [[Gui.Application.run]] takes the smoke-run budget of the process when it is zero.
        maxRunFrame: u32
    }

    frameTrace: FrameTrace     // Per-frame cost recorder, armed from the command line.
    nextCycleUs: u64           // The wait a window asked for the cycle that runs, zero without one.
    hostedRun: bool            // Whether an external loop runs the frames, at the priority of a frame.
    hostedPriority: s32        // The priority its thread takes back once the session closes.

    restartPath:        String                  // The program that run starts again as it returns.
    checkForUpdates:    bool = true             // Whether an updater looks for a release at startup.
    statePath:          String                  // File used by [[Gui.Application.saveState]] and [[Gui.Application.loadState]].
    stateWriteBlocked:  bool                    // Protects an existing file while reading it or after an incomplete read.
    hotKeys:            Array!{KeyShortcut}     // Registered system-wide keyboard shortcuts.
    defaultUserHotKeys: Array!{KeyShortcut}
    shortcutOverrides:  Array!{ShortcutOverride}

    public
    {
        readonly dirtyTheme: u32     // Revision incremented after each theme change.
    }
}

private impl Application
{
    // The area a popup opened near `point` must stay within, in physical screen pixels.
    internal mtd workAreaAt(point: Math.Point)->Math.Rectangle
    {
        return .fixedWorkArea.isEmpty() ? Env.monitorForPoint(point).physicalWorkArea : .fixedWorkArea
    }

    // Shows `evt` to every global hook. One may remove itself, another one, or add one on it: walk a
    // copy, and skip those that left meanwhile.
    internal mtd callHooks(evt: IEvent)
    {
        let hooks = .hookOnEvent
        for hook in hooks where .hookOnEvent.contains(hook)
        {
            hook.itf.onHookEvent(evt)
        }
    }

    // Delivers one node of an application-wide notification without routing it to an owner or
    // parent. The broadcast already walks every node, so bubbling would notify ancestors again
    // and could follow an ownership link invalidated by an earlier notification handler.
    internal mtd sendBroadcastNotifyEvent(wnd: *Wnd, kind: NotifyEvent.Kind)
    {
        var evt = NotifyEvent{}
        evt.kind   = kind
        evt.target = wnd

        .callHooks(ref evt)
        if not evt.target
        {
            return
        }

        evt.accepted = true
        evt.target.processEvent(ref evt)
    }

    mtd sendEventPrivate(evt: IEvent, stopAt: maybe *Wnd)
    {
        if evt is CommandEvent as command where command.id.count
        {
            let app       = me
            let arguments = CommandLine.argumentViews(command.arguments.toSlice())
            let operation = Commands.Binding{spec: {name: command.id},
                                             invoke: func|app, evt, stopAt|(_, _, _) fail { app.dispatchEvent(evt, stopAt) }}
            expect operation.run(arguments.toSlice())
            return
        }

        .dispatchEvent(evt, stopAt)
    }

    // Sends an event through the global hooks, its target, then the owners of the target until one accepts it.
    mtd dispatchEvent(evt: IEvent, stopAt: maybe *Wnd)
    {
        .callHooks(evt)

        if evt is QuitEvent as ptr
        {
            .mustQuit = true
            .quitCode = ptr.quitCode
            return
        }

        let event = assume cast (*Event, evt)

        // Be sure we have a target
        if not event.target
        {
            return
        }

        if evt is KeyEvent as key where key.kind == .Pressed and .modalSurfaces.isEmpty()
        {
            if .routeCustomizedShortcut(event.target, key)
            {
                event.accepted = true
                return
            }
        }

        // Parent hook events
        //
        // An ancestor that eats a child's event has handled it, so the event says so on its way
        // out: what follows an unaccepted key is a shortcut lookup and the keyboard navigation of
        // the surface, and neither may run over an ancestor that answered the key itself.
        var scan = event.target.ownerOrParent()
        while scan
        {
            if scan.hookOnChildEvent and scan.hookOnChildEvent(scan, evt)
            {
                event.accepted = true
                return
            }

            scan = scan.ownerOrParent()
        }

        // Send event to the target
        // If the target does not accept the event, then pass it to the parent
        event.accepted = true
        event.target.processEvent(evt)
        while not event.accepted
        {
            let target = unwrap event.target
            event.target = target.owner orelse target.parent
            if not event.target or event.target == stopAt
            {
                break
            }

            event.accepted = true
            event.target.processEvent(evt)
        }
    }

    mtd sendMouseEvents()
    {
        .mouse.update()
        let physicalMovement = .mouse.movement()
        if Math.abs(physicalMovement.x) >= 0.5 or Math.abs(physicalMovement.y) >= 0.5
        {
            .cursorHidden = false
        }

        // A renderer without native windows has no native pointer either: what the system mouse
        // reports belongs to whoever is using the desktop while the test runs. Headless hosts
        // drive the pointer through synthesized events, so the polled state must not reach the
        // window tree — a real cursor parked over a popup's rectangle was enough to light one of
        // its rows in a golden image.
        if not .usesNativeWindows()
        {
            return
        }

        #static if #os == Swag.TargetOs.Windows
        {
            if let surface = .borderResizeSurface
            {
                Cursor.activate(surface.borderResizeCursor())
                .frameCursor.clear()
                return
            }
        }

        // A drag in flight owns the pointer, and the gesture is already being delivered as its
        // own event to the window under it. The pointer state polled here would only tell a
        // second, contradictory story: a control lighting up as the payload passes over it, a
        // release fired when the payload is dropped, and — the visible one — a cursor set at
        // frame rate over the copy, move and refuse shapes the source is drawing, which takes
        // the pointer back to an arrow the moment it stops moving.
        if .dragEnterWnd
        {
            .frameCursor.clear()
            return
        }

        let mousePos = .mouse.position()

        // Wnd that will receive the message
        var targetWnd: maybe *Wnd
        if .mouseCaptureWnd
        {
            targetWnd = .mouseCaptureWnd
        }
        else
        {
            targetWnd = .windowAtMouse()
        }

        targetWnd = skipDisabled(targetWnd)

        // If no target window, but one target surface, then we will send
        // to the surfaceWnd (we probably are in the shadow area)
        if not targetWnd
        {
            let targetSurface = .surfaceAt(mousePos.x, mousePos.y)
            if targetSurface
            {
                targetWnd = targetSurface.wnd
                targetWnd = skipDisabled(targetWnd)
            }
        }

        var evt = MouseEvent{}

        // Accept
        if targetWnd
        {
            evt.kind       = .Accept
            evt.surfacePos = targetWnd.screenToSurface(mousePos)
            evt.target     = targetWnd
            .sendEventPrivate(ref evt, .mouseEnterWnd)
            targetWnd = evt.target
        }

        // A handler of the events below can detach or destroy the target: what is left of it is read
        // back from here, where the teardown of a window clears it.
        .mouseTargetWnd = targetWnd
        defer .mouseTargetWnd = null

        // Mouse enter/leave
        if not targetWnd or targetWnd != .mouseEnterWnd
        {
            // Enter
            if targetWnd
            {
                evt.kind       = .Enter
                evt.surfacePos = targetWnd.screenToSurface(mousePos)
                evt.target     = targetWnd
                .sendEventPrivate(ref evt, .mouseEnterWnd)

                targetWnd = .mouseTargetWnd
                if targetWnd and not targetWnd.toolTip.isEmpty()
                {
                    .toolTip.show(targetWnd, evt.surfacePos, targetWnd.toolTip, shortcut: targetWnd.toolTipShortcut, hints: targetWnd.toolTipHints.toSlice())
                }
            }

            // Leave
            if .mouseEnterWnd and targetWnd != .mouseEnterWnd
            {
                evt.kind       = .Leave
                evt.surfacePos = .mouseEnterWnd.screenToSurface(mousePos)
                evt.target     = .mouseEnterWnd
                .sendEventPrivate(ref evt, .mouseCaptureWnd)
            }

            targetWnd = .mouseTargetWnd

            // The tip decides for itself whether this move ends it: one carrying a link has to
            // survive the pointer reaching it, or the link could never be clicked.
            .toolTip.pointerMoved(.mouseEnterWnd, targetWnd)

            .mouseEnterWnd = targetWnd
        }

        evt.modifiers = .keyboard.pressedModifiers()

        // Move
        if targetWnd
        {
            // The raw movement is in physical screen pixels; deliver it in the
            // logical units of the target surface, like `surfacePos`.
            let scale = targetWnd.surface!.dpiScale
            let move  = .mouse.movement() / scale
            evt.surfacePos = targetWnd.screenToSurface(mousePos)
            evt.kind       = .Move
            evt.delta      = move
            targetWnd.sendEvent(ref evt)
            targetWnd = .mouseTargetWnd
            if Math.abs(move.x) >= 0.5 or Math.abs(move.y) >= 0.5
            {
                .toolTip.resetTimer(evt.surfacePos)
            }
        }

        Cursor.activate(.pointerCursor(targetWnd))
        .frameCursor.clear()
        if not targetWnd
        {
            return
        }

        // Queued native button packets have already delivered their transitions.
        if .nativeMouseButtons
        {
            return
        }

        // Detect changes
        for i in (.mouse.previousState.pressed).count
        {
            let lastP = .mouse.previousState.pressed[i]
            let curP  = .mouse.currentState.pressed[i]
            if not lastP and curP
            {
                let button = Input.mouseButtonFromStorageIndex(i)
                if .mouse.isButtonDoubleClick(button)
                {
                    evt.kind = .DoubleClick
                }
                else
                {
                    evt.kind = .Pressed

                    targetWnd.surface?.setAccessKeysVisible(false)
                    .focusPointerTarget(targetWnd)
                }

                evt.button = button
                targetWnd.sendEvent(ref evt)
                .toolTip.hide()
            }
            else if lastP and not curP
            {
                let button = Input.mouseButtonFromStorageIndex(i)
                evt.kind   = .Released
                evt.button = button
                targetWnd.sendEvent(ref evt)
            }
        }
    }

    // Delivers the button transitions the native adapter queued, in their order. Reading the
    // button states once per cycle instead loses a click that starts and ends within one slow frame.
    //
    // They are taken one at a time: a handler can open a modal loop, whose cycles deliver the rest.
    internal mtd deliverMouseButtons()
    {
        if .dragEnterWnd
        {
            // The drag owns the pointer and its gesture.
            .pendingMouseButtons.clear()
            return
        }

        while not .pendingMouseButtons.isEmpty()
        {
            let pending = .pendingMouseButtons[0]
            .pendingMouseButtons.removeAt(0)
            .deliverMouseButton(pending)
        }
    }

    mtd deliverMouseButton(pending: PendingMouseButton)
    {
        let button = pending.button

        // A release whose press the system kept, for a border or a title bar, is nobody's.
        if not pending.pressed and not .heldMouseButtons[button]
        {
            return
        }

        .heldMouseButtons[button] = pending.pressed
        .mouse.setCurrentButtonState(button, pending.pressed)
        .mouse.setPositions(.mouse.position(), pending.position)

        var target = .mouseCaptureWnd
        if not target
        {
            target = .windowAt(pending.position)
        }

        if not target
        {
            if let surface = .surfaceAt(pending.position.x, pending.position.y)
            {
                target = surface.wnd
            }
        }

        target = skipDisabled(target)
        if not target
        {
            return
        }

        var evt = MouseEvent{kind: .Accept, surfacePos: target.screenToSurface(pending.position)}
        evt.target = target
        .sendEventPrivate(ref evt, .mouseEnterWnd)
        target = evt.target
        if not target
        {
            return
        }

        evt.button    = button
        evt.modifiers = pending.modifiers
        evt.kind      = pending.pressed ? .Pressed : .Released
        if pending.pressed
        {
            // Unsigned subtraction keeps a short interval right when the clock wraps.
            let delta = cast(u32, (cast(u64, pending.timeMs) + 0x100000000 - .pressTimes[button]) & 0xFFFFFFFF)
            if .pressTimes[button] != 0 and
               delta < .mouse.doubleClickTimeMs and
               .pressPositions[button] == pending.position
            {
                evt.kind            = .DoubleClick
                .pressTimes[button] = 0
            }
            else
            {
                .pressTimes[button]     = pending.timeMs
                .pressPositions[button] = pending.position
                target.surface?.setAccessKeysVisible(false)
                .focusPointerTarget(target)
            }
        }

        target.sendEvent(ref evt)
        if pending.pressed
        {
            .toolTip.hide()
        }
    }

    // Gives a focusless surface's root view a keyboard receiver when its first key arrives.
    //
    // Gives input from a native surface only to that surface. The software host can omit the
    // source because it has no window system to supply one.
    internal mtd keyboardTarget(source: maybe *Surface = null, seed = false)->maybe *Wnd
    {
        if source and not .acceptsNativeKeyboard(source)
        {
            return null
        }

        let modal        = .modalSurfaces.isEmpty() ? null : .modalSurfaces.back()
        let scopeSurface = source orelse modal
        var target       = .keyboardFocusWnd

        // An open popup menu holds the keys as it holds the pointer: its arrows choose, Enter runs
        // and Esc closes it. A control set in one of its rows keeps the focus it was given.
        if .mouseCaptureWnd is MenuCtrl as menu where not menu.bar and
                                                      menu.surface and
                                                      (not scopeSurface or menu.surface == scopeSurface)
        {
            return target and menu.isAncestorOf(target) ? skipDisabled(target) : menu
        }

        if target and
           target.surface and
           not target.surface.isDisabled and
           (not scopeSurface or target.surface == scopeSurface)
        {
            return skipDisabled(target)
        }

        if not seed
        {
            return null
        }

        let surface = scopeSurface orelse .mainSurface
        if surface
        {
            surface.wnd.view.setSurfaceFallbackFocus()
        }

        target = .keyboardFocusWnd
        return target and target.surface == surface ? skipDisabled(target) : null
    }

    internal mtd acceptsNativeKeyboard(source: *Surface)->bool
    {
        return source == .nativeFocusSurface and
               not source.isHidden and
               not source.isDisabled and
               (.modalSurfaces.isEmpty() or .modalSurfaces.back() == source)
    }

    // Publishes the confirmation before notifying controls. A Lost callback may change the
    // native focus again, so only restore the requested surface if it still owns the keyboard.
    internal mtd updateNativeFocus(surface: maybe *Surface)
        where .nativeFocusSurface keeps surface
    {
        if .nativeFocusSurface == surface
        {
            return
        }

        .nativeFocusSurface?.setAccessKeysVisible(false)
        .nativeFocusSurface = surface
        .keyboardFocusWnd?.surface?.loseKeyboardFocus()
        if surface and surface == .nativeFocusSurface and not .keyboardFocusWnd
        {
            discard surface.restoreFocus()
        }
    }

    // An action pressed by the pointer does not become a keyboard selection.
    //
    // Fields and canvases still take focus for typing and direct input. Buttons stay in Tab
    // traversal, but a click clears the prior keyboard owner rather than marking the button.
    internal mtd focusPointerTarget(target: *Wnd)
    {
        .pointerFocusEpoch += 1
        .setFocusVisible(false)
        if target.wndFlags.has(.NoPointerFocus)
        {
            return
        }

        if target.wndFlags.has(.ActivatesOnKey)
        {
            target.surface?.clearFocus()
            return
        }

        if target.focusPolicy != .None
        {
            discard target.requestFocus(.Pointer)
        }
    }

    internal mtd sendMouseWheelEvent(sourceSurface: *Surface, screenPos: Math.Point, z: s32)
    {
        var targetWnd = .mouseEnterWnd

        // A progressive view can destroy the hovered child while the pointer stays still.
        if not targetWnd
        {
            targetWnd = .windowAt(screenPos) orelse sourceSurface.windowAt(screenPos)
        }

        targetWnd = skipDisabled(targetWnd)
        if not targetWnd
        {
            return
        }

        var evt = MouseEvent{kind: .Wheel}
        evt.surfacePos = targetWnd.screenToSurface(screenPos)
        evt.delta.y    = z
        evt.modifiers  = .keyboard.pressedModifiers()
        targetWnd.sendEvent(ref evt)
    }

    mtd sendKeyboardEvents()
    {
        .keyboard.update()
        if not .nativeKeyboardEvents
        {
            .dispatchKeyboardChanges()
        }
    }

    internal mtd dispatchKeyboardChanges()
    {
        // Polling sees other applications' keys as well. Only the confirmed native surface may
        // receive physical transitions from this snapshot.
        let source = .nativeFocusSurface
        if not source or not .acceptsNativeKeyboard(source)
        {
            .keyboard.releaseAllKeys()
            return
        }

        // Modifiers
        let modifiers = .keyboard.pressedModifiers()

        // A key handler can enter a modal loop, which updates the shared states before this scan finishes.
        let previous = .keyboard.previousState
        let current  = .keyboard.currentState

        // Detect changes
        for i in previous.pressed.count
        {
            let lastP = previous.pressed[i]
            let curP  = current.pressed[i]

            if lastP == curP
            {
                continue
            }

            let targetWnd = .keyboardTarget(source, seed: curP)
            if not targetWnd
            {
                continue
            }

            if not lastP and curP
            {
                let key = Input.keyFromStorageIndex(i)
                .updateAccessKeyVisibility(key, true)
                var evt = KeyEvent{kind: .Pressed}
                evt.key       = key
                evt.modifiers = modifiers
                targetWnd.sendEvent(ref evt)
                if not evt.accepted
                {
                    .routeUnhandledKey(targetWnd, key, modifiers)
                }
            }
            else if lastP and not curP
            {
                let key = Input.keyFromStorageIndex(i)
                .updateAccessKeyVisibility(key, false)
                var evt = KeyEvent{kind: .Released}
                evt.key       = key
                evt.modifiers = modifiers
                targetWnd.sendEvent(ref evt)
            }
        }
    }

    internal mtd sendRuneEvent(key: Input.Key, r: rune, modifiers: Input.KeyModifiers, source: maybe *Surface = null)
    {
        let targetWnd = .keyboardTarget(source, seed: source != null)
        if not targetWnd
        {
            return
        }

        var evt = KeyEvent{kind: .Character}
        evt.character = r
        evt.key       = key
        evt.modifiers = modifiers

        if modifiers.has(.Alt) and not modifiers.has(.Control)
        {
            var menu: maybe *Wnd = targetWnd
            while menu and not (menu is MenuCtrl)
            {
                menu = menu.parent
            }

            if menu
            {
                targetWnd.sendEvent(ref evt)
                if not evt.accepted
                {
                    if let surface = targetWnd.surface
                    {
                        discard surface.activateAccessKey(r)
                    }
                }
            }
            else
            {
                if let surface = targetWnd.surface
                {
                    discard surface.activateAccessKey(r)
                }
            }

            return
        }

        targetWnd.sendEvent(ref evt)
    }

    internal mtd sendPostedEvents()
        where ends .toDelete
    {
        // Dispatch a snapshot: a posted event can open a modal loop, which drains the queue again,
        // and the lock must not be held while handlers run.
        var copy: Array!{IEvent}
        scope
        {
            Sync.scopedLock(ref .mutexPostedEvents)
            copy = .postedEvents
            .postedEvents.clear()
        }

        var needUpdateState = false
        for it in copy
        {
            let evt = assume cast (*Event, it)

            // A window destroyed after the event was posted left it without a target.
            if it is InvalidateEvent
            {
                evt.target?.invalidate()
            }
            else
            {
                .sendEvent(it)
            }

            // Special event post process
            if it is CommandEvent
            {
                needUpdateState = true
            }

            .toDelete.add({ptr: it.buffer, type: Swag.kindOf(it)})
        }

        if needUpdateState
        {
            .updateCommandState()
        }
    }

    internal mtd sendDestroyEvents()
        where ends .toDelete
    {
        for w in .postDestroy
        {
            .destroyWnd(w)
        }

        .postDestroy.clear()
    }

    // Updates the command state of every surface.
    mtd updateCommandState()
    {
        for s in .surfaces
        {
            s.wnd.updateCommandState()
        }
    }

    // Unregisters and releases `surface`. Callers close a surface with `Surface.destroy`, which
    // reaches this through the destroy event of its root window.
    internal mtd destroySurface(surface: *Surface)
        where .toDelete keeps surface
        where ends .postedEvents
        where ends .toDelete
    {
        if surface == .mainSurface
        {
            .postQuitEvent()
        }

        .unregisterSurface(surface)

        if not .modalSurfaces.isEmpty() and surface == .modalSurfaces.back()
        {
            .endModal = true
        }

        surface.destroyNative()
        .toDelete.add({ptr: surface, type: #typeof(deref surface)})
    }

    internal mtd unregisterWnd(wnd: *Wnd, keepActivities = false)
    {
        .animator.cancelTarget(wnd)
        .toolTip.forget(wnd)
        .clearWndInputState(wnd)

        if not keepActivities
        {
            .unregisterWndTimers(wnd)
        }

        // Remove from various lists
        .frameEvents.remove(wnd)
        .hookOnEvent.remove(wnd)

        // A global shortcut must never retain a target after its window is destroyed.
        for hotKeyIndex in reversed(.hotKeys.count)
        {
            let shortcut = .hotKeys[hotKeyIndex]
            if shortcut.target == wnd
            {
                if not .hotKeysDisabled
                {
                    unregisterNativeHotKey(shortcut.modifiers, shortcut.key)
                }

                .hotKeys.removeAtOrdered(hotKeyIndex)
            }
        }

        if keepActivities
        {
            return
        }

        // Be sure there's no posted event for that window. Other threads can post meanwhile.
        Sync.scopedLock(ref .mutexPostedEvents)
        for e in .postedEvents
        {
            let ptr = assume cast (*Event, e)
            if ptr.target == wnd
            {
                ptr.target = null
            }
        }
    }

    // Retires a window's timers before deferred destruction releases its storage.
    internal mtd unregisterWndTimers(wnd: *Wnd)
        where ends .timersToDelete
    {
        for t in .timers
        {
            if t.target == wnd and not t.isPendingRemoval
            {
                .timersToDelete.add(t)
                t.isPendingRemoval = true
            }
        }
    }

    internal mtd sendTimerEvents()
    {
        // A callback can add timers, which wait for the next pass. None leaves the list before
        // the end of the event.
        for index in .timers.count
        {
            let t = .timers[index]
            if t.isPendingRemoval
            {
                continue
            }

            if not t.stopwatch.isRunning()
            {
                t.stopwatch.start()
            }

            if t.stopwatch.elapsedMilliseconds() >= t.periodMilliseconds
            {
                var evt = TimerEvent{}
                evt.timer = t
                t.target.sendEvent(ref evt)
                t.stopwatch.restart()
            }
        }
    }

    internal mtd sendFrameEvents()
    {
        // What a window defers to the next frame is often a rebuild, and a rebuild destroys
        // windows — `destroyWnd` then takes them out of this very list. So the walk re-reads the
        // count and the element at each step instead of holding an iterator over it, and only
        // advances when the element it just handed the event to is still where it was.
        var index = 0_u64
        while index < .frameEvents.count
        {
            let target = .frameEvents[index]

            var evt = FrameEvent{}
            target.sendEvent(ref evt)

            if index < .frameEvents.count and .frameEvents[index] == target
            {
                index += 1
            }
        }
    }

    // Releases what closed or was replaced during an event. Call it between two events only: the
    // code that runs in one can still read all of it.
    internal mtd deletePointers()
    {
        .releaseTimers()
        for p in .toDelete
        {
            Memory.delete(p.ptr, p.type)
        }

        .toDelete.clear()

        // The windows released just above were the last ones to use some of the themes.
        .releaseThemes()
    }

    // Releases the timers that were removed. Call it between two events only.
    internal mtd releaseTimers()
        where drops Timer
    {
        for t in .timersToDelete
        {
            .timers.remove(t)
            Memory.delete(t)
        }

        .timersToDelete.clear()
    }

    // Releases the themes that no style uses any more. Call it between two events only.
    internal mtd releaseThemes()
        where drops Theme
    {
        .retiredThemes?.flush()
    }

    // Returns where the styles of this application leave the themes that they no longer use.
    internal mtd themeQueue()->*ThemeQueue
    {
        if not .retiredThemes
        {
            .retiredThemes = Memory.new!{ThemeQueue}()
        }

        return .retiredThemes
    }

    // Repaints every surface that has something to repaint, and does nothing else.
    //
    // This is what a modal loop belonging to someone else calls to keep the application drawing:
    // the desktop's own drag loop is the case that exists, and it runs for as long as the gesture
    // does. Nothing else of [[Gui.Application.runFrame]] is safe from inside such a loop, since the owner is
    // already dispatching input and a window destroyed there would be the ground the loop stands
    // on.
    internal mtd paintSurfaces()
    {
        // A stress run measures what a complete repaint of a full-screen window costs, so it
        // maximizes what it is about to measure and asks for a complete repaint every frame
        // instead of depending on what the user happened to move.
        if .frameTrace.stressing
        {
            for s in .surfaces
            {
                s.showMaximized()
                if .frameTrace.boxSide > 0
                {
                    s.invalidateRect(.frameTrace.movingBox(s.size()))
                }
                else
                {
                    s.invalidate()
                }
            }
        }

        for surface in .surfaces
        {
            // A modal loop can keep a closed surface for hours, but not its picture of a whole screen.
            if surface.wnd.isPendingDestroy
            {
                surface.releasePictures()
                continue
            }

            // Nobody sees a hidden window, and showing it paints it: it keeps its pending
            // repaint and only settles its layout.
            if .usesNativeWindows() and surface.isOffDesktop()
            {
                surface.wnd.flushLayout()
                continue
            }

            surface.paint()
        }
    }

    // Advances the clock, and the time each surface with a pending repaint has waited for it.
    mtd advanceClock()
    {
        .timing.update()
        for surface in .surfaces where surface.isDirty
        {
            surface.unpaintedSeconds += .timing.deltaSeconds
        }
    }

    // Advances everything that runs on its own clock, repaints, and does nothing else.
    //
    // This is what the desktop's move and size loop calls while it holds the application loop.
    // Playback, animations, and polls are frame events, animations, and timers: a window that
    // keeps them waiting for the length of the gesture freezes a video whose sound goes on. None
    // of them dispatches input, and a window they destroy is only queued, so they are safe here
    // in a way the rest of [[Gui.Application.runFrame]] is not. Temporary allocations are kept,
    // since the frame that entered the gesture is still on the stack.
    internal mtd runClockFrame()
    {
        if .inClockFrame
        {
            return
        }

        .inClockFrame = true
        defer .inClockFrame = false

        .advanceClock()
        .animator.advance(.timing.deltaSeconds)
        .sendFrameEvents()
        .sendTimerEvents()
        .paintSurfaces()
    }

    // Processes one complete input, event, paint, and frame-callback cycle.
    //
    // Native surfaces yield after idle turns, waking for queued native input. Headless
    // applications process the cycle without waiting.
    //
    // What closed during the cycle is released at the end of it, except inside a modal loop: the
    // event that opened the loop can still read it, and the outer cycle releases it. An event
    // handler that waits calls [[Gui.Application.runModalFrame]].
    public mtd runFrame()
    {
        if .inModalLoop
        {
            .runModalFrame()
            return
        }

        let startedAt = Time.monotonicMicroseconds()
        .sendEvents()
        .sendDestroyEvents()
        .paintSurfaces()
        .deletePointers()
        .finishFrame(startedAt)
    }

    // Asks for the next cycle within `microseconds`, instead of after the turn of a quiet window.
    //
    // A window that waits for work it does not run, such as an image that the GPU still draws, calls it at
    // each cycle until that work is over: only the cycle that runs is concerned. The shortest wait is one
    // microsecond, and the earliest request of a cycle wins.
    public mtd wakeWithin(microseconds: u64)
    {
        let wait = Math.max(microseconds, 1)
        .nextCycleUs = .nextCycleUs ? Math.min(.nextCycleUs, wait) : wait
    }

    // Processes one cycle for code that waits inside an event, and releases nothing.
    //
    // Call it, and not [[Gui.Application.runFrame]], in a loop that a command or another event
    // handler runs until something is over. The handler, and what called it, can still read a window
    // that closes meanwhile. Closed windows, removed timers, replaced themes and sent events stay in
    // memory until the cycle that sent the event ends, however long the loop runs. A closed surface
    // is hidden at once, gives up its picture, and stays in [[Gui.Application.surfaces]] until then.
    //
    // It opens no modal loop: every surface keeps its input, and [[Gui.Application.isInModalLoop]]
    // does not change. Use [[Gui.Application.doModalLoop]] to wait for one surface.
    public mtd runModalFrame()
    {
        let startedAt = Time.monotonicMicroseconds()
        .sendEvents()
        .paintSurfaces()
        .finishFrame(startedAt)
    }

    // Sends everything that waits to the windows.
    mtd sendEvents()
    {
        .frameTrace.beginFrame()
        .advanceClock()
        Memory.releaseTemporaryAllocations()

        .animator.advance(.timing.deltaSeconds)
        .toolTip.update(.deltaSeconds())
        .sendFrameEvents()
        .sendTimerEvents()
        .sendSystemEvents()
        .sendKeyboardEvents()
        .sendMouseEvents()
        .deliverMouseButtons()
        .sendPostedEvents()
    }

    // Ends a cycle once its surfaces are painted.
    mtd finishFrame(startedAt: u64)
    {
        .collectRetiredPdfWorkers(false)

        .sigFrame.call(me)
        if .usesNativeWindows() and not .mustQuit
        {
            .waitForNativeFrame(startedAt)
        }

        .nextCycleUs = 0

        .frameTrace.endFrame()

        if .maxRunFrame and .timing.frameCount >= .maxRunFrame
        {
            .mustQuit = true
            .quitCode = 0
        }

        if .frameTrace.isComplete()
        {
            .mustQuit = true
            .quitCode = 0
        }
    }

    // Reports whether a dialog or captured popup is running a nested input loop.
    public mtd const isInModalLoop()->bool => .inModalLoop != 0

    // Runs a nested event loop for `surface` and returns the identifier passed to [[Gui.Application.exitModal]].
    //
    // Other enabled surfaces are disabled for the duration of the loop and restored to their
    // previous state afterwards. The modal surface is destroyed when the loop ends. `cb` runs
    // after every frame of the loop, and the result is empty when the loop ends without an
    // identifier, for example on application shutdown.
    //
    // `restoreTo` is the surface the keyboard belongs to once the box is gone — the one that
    // raised it. It is asked for its own focus rather than being handed a position captured here,
    // because a box that opens ready for the keyboard has already moved it onto itself by the
    // time this runs.
    public mtd doModalLoop(surface: maybe *Surface, cb: maybe FrameCallback = null, restoreTo: maybe *Surface = null)->WndId
    {
        return .runModalLoop(surface, cb, restoreTo, dim: true)
    }

    // Reports whether nothing destroyed a surface, which leaves the list only at the end of the outer cycle.
    mtd isOpen(surface: *Surface)->bool => .surfaces.contains(surface) and not surface.wnd.isPendingDestroy

    // A short wait can reserve input without tinting the newly disabled surfaces.
    internal mtd runModalLoop(surface: maybe *Surface, cb: maybe FrameCallback, restoreTo: maybe *Surface, dim: bool)->WndId
    {
        .endModal     = false
        .endModalExit = null
        .inModalLoop  += 1

        var disabledSurfaces: Array!{*Surface}
        for s in .surfaces
        {
            if s != surface and not s.isDisabled
            {
                s.modalTintSuppressed = not dim
                s.disable()
                disabledSurfaces.add(s)
            }
        }

        if surface
        {
            surface.enable()
            .modalSurfaces.add(surface)
            let previous = .keyboardFocusWnd?.surface
            if previous and previous != surface
            {
                previous.loseKeyboardFocus()
                if not .keyboardFocusWnd
                {
                    discard surface.restoreFocus()
                }
            }
        }

        // A test host refuses a box nobody is going to answer: the loop ends at once, and the
        // failure is raised once the application stands where it stood before the box. A loop
        // given its own frame callback is driven by it, and is left alone.
        var refused: String
        while not .mustQuit and not .endModal
        {
            if surface and not .isOpen(surface)
            {
                break
            }

            .runModalFrame()
            if cb
            {
                cb(me)
            }

            // A frame callback can destroy the modal surface while its loop is running. The outer cycle
            // releases it, so that it is still one of the surfaces here.
            if surface and not .isOpen(surface)
            {
                break
            }

            // A frame that answered the box has asked the loop to end: the box is leaving, not
            // waiting, so it is not watched any more.
            let watch = .modalWatch
            if surface and watch and not cb and not .endModal and not .mustQuit
            {
                refused = watch(surface)
                if not refused.isEmpty()
                {
                    break
                }
            }
        }

        if surface
        {
            .modalSurfaces.removeBack()
        }

        // A surface disabled on the way in can be destroyed while the loop runs, and this list
        // still holds it. Keep only the survivors: nothing gives the keyboard to the others.
        for index in reversed(disabledSurfaces.count)
        {
            if not .isOpen(disabledSurfaces[index])
            {
                disabledSurfaces.removeAtOrdered(index)
            }
        }

        for s in disabledSurfaces
        {
            s.modalTintSuppressed = false
            s.enable()
        }

        // The keyboard is given back only when the box took it: a loop run without a surface of
        // its own — a captured pop-up, a colour picker — never moved it, and moving it now would
        // be the box choosing for a form that was never left.
        let focus       = .keyboardFocusWnd
        var mustRestore = not focus
        if focus and surface and focus.surface == surface
        {
            mustRestore = true
        }

        // A box opened over another box gives the keyboard back to that one; otherwise it goes to
        // the surface that raised it. The last surface re-enabled is only a last resort: it is the
        // end of the application's list, which is not necessarily where the reader was.
        var restoreSurface: maybe *Surface
        for candidate in .modalSurfaces.reversed() where .isOpen(candidate)
        {
            restoreSurface = candidate
            break
        }

        if not restoreSurface and restoreTo and restoreTo != surface and .isOpen(restoreTo)
        {
            restoreSurface = restoreTo
        }

        if not restoreSurface and not disabledSurfaces.isEmpty()
        {
            restoreSurface = disabledSurfaces.back()
        }

        if mustRestore and restoreSurface and .isOpen(restoreSurface)
        {
            if .usesNativeWindows() and restoreSurface != .nativeFocusSurface
            {
                restoreSurface.requestNativeFocus()
            }
            else
            {
                discard restoreSurface.restoreFocus()
            }
        }

        if surface and .surfaces.contains(surface)
        {
            surface.destroy()
        }

        // The depth comes down by hand, not in a `defer`: a panic leaves the frame without
        // running it, and the refusal below must leave the application out of every loop.
        let result = .endModalExit orelse ""
        .endModal     = false
        .endModalExit = null
        .inModalLoop  -= 1
        if not refused.isEmpty()
        {
            Swag.panic(refused.toString(), #curlocation)
        }

        return result
    }
}

internal impl Application
{
    // Reveals access keys while either Alt key is held and hides them after both are released.
    mtd updateAccessKeyVisibility(key: Input.Key, pressed: bool)
    {
        if key != .LMenu and key != .RMenu and key != .MenuCtrl
        {
            return
        }

        if pressed
        {
            if .keyboard.pressedModifiers().has(.Alt)
            {
                .keyboardTarget(.nativeFocusSurface, seed: true)?.surface?.setAccessKeysVisible(true)
            }

            return
        }

        if .keyboard.isKeyPressed(.LMenu) or
           .keyboard.isKeyPressed(.RMenu) or
           .keyboard.isKeyPressed(.MenuCtrl)
        {
            return
        }

        for surface in .surfaces
        {
            surface.setAccessKeysVisible(false)
        }
    }

    // Registers a surface with initialized renderer state; its creator owns its lifetime.
    mtd registerSurface(surface: *Surface)
        where .surfaces keeps surface
        where ends .surfaces
    {
        Swag.assert(not .surfaces.contains(surface), "surface is already registered")
        .surfaces.add(surface)
    }

    // Unregisters a surface before its creator releases its storage.
    mtd unregisterSurface(surface: *Surface)
    {
        .surfaces.remove(surface)
        if .nativeFocusSurface == surface
        {
            .updateNativeFocus(null)
        }

        if .mainSurface == surface
        {
            .mainSurface = null
        }
    }

    mtd dispatchHotKey(modifiers: Input.KeyModifiers, key: Input.Key)
    {
        let {id, wnd: target} = .hotKeyShortcut(modifiers, key)
        if id and target
        {
            target.sendCommandEvent(id)
        }
    }

    // Finds the visible surface at a screen position.
    mtd surfaceAt(x, y: f32)->maybe *Surface
    {
        if .usesNativeWindows()
        {
            return .surfaceAtNative(x, y)
        }

        for surface in .surfaces
        {
            if surface.isHidden
            {
                continue
            }

            if not .modalSurfaces.isEmpty() and surface != .modalSurfaces.back()
            {
                continue
            }

            if surface.position.contains(Math.Point{x, y})
            {
                return surface
            }
        }

        return null
    }
}

impl Application
{
    // Releases resources owned by this value.
    mtd opDrop()
    {
        defer .closeVulkan()
        .releaseNativeApplication()
        .animator.cancelAll()
        .setGlobalHotKeysEnabled(false)

        for it in .surfaces
        {
            it.destroy()
        }

        .sendDestroyEvents()
        .collectRetiredPdfWorkers(true)

        for it in .postedEvents
        {
            .toDelete.add({ptr: it.buffer, type: Swag.kindOf(it)})
        }

        // A window waits here for the tasks that it holds.
        .deletePointers()
        Swag.assert(.pendingTaskNotifications.load() == 0, "task notification outlived its application")

        // A window that nothing owns any more can still have timers.
        for timer in .timers
        {
            Memory.delete(timer)
        }

        .timers.clear()
        .releaseRenderResources()

        // A style can outlive the application: it then releases its own theme.
        .style.release()
        if let queue = .retiredThemes
        {
            .retiredThemes = null
            queue.close()
        }
    }

    internal mtd retirePdfWorker(release: func||(bool)->bool)
        where ends .retiredPdfWorkers
    {
        if not release(false)
        {
            .retiredPdfWorkers.add(release)
        }
    }

    private mtd collectRetiredPdfWorkers(join: bool)
    {
        var index = .retiredPdfWorkers.count
        while index
        {
            index -= 1
            if .retiredPdfWorkers[index](join)
            {
                .retiredPdfWorkers.removeAt(index)
            }
        }
    }

    // Hosts call this before deleting their final context. Repeated cleanup is harmless.
    internal mtd releaseRenderResources()
        where ends any ThemeImages
    {
        if .appIconLoaded
        {
            if .appIconList.isValid()
            {
                .appIconList.release(.renderer)
            }

            if .appIconTileList.isValid()
            {
                .appIconTileList.release(.renderer)
            }

            .appIconLoaded = false
        }

        if .theme != null
        {
            .theme.freeDefault()
        }
    }

    // Publishes the accepted recipient and presentation before sending focus events.
    internal mtd updateKeyboardFocus(wnd: maybe *Wnd, visible: bool)
        where .keyboardFocusWnd keeps wnd
    {
        if .keyboardFocusWnd != wnd
        {
            .focusRevision += 1
        }

        .keyboardFocusWnd = wnd
        .focusVisible     = visible
    }

    internal mtd forgetKeyboardFocus(wnd: *Wnd)
    {
        wnd.surface?.forgetFocus(wnd)
        if wnd == .keyboardFocusWnd or wnd.isAncestorOf(.keyboardFocusWnd)
        {
            .updateKeyboardFocus(null, false)
        }
    }

    // Turns the keyboard-focus ring on or off, and repaints what showed it.
    //
    // Use this when a gesture changes the presentation of the current recipient without moving
    // focus.
    internal mtd setFocusVisible(visible: bool)
    {
        if .focusVisible == visible
        {
            return
        }

        .focusVisible = visible
        .keyboardFocusWnd?.invalidateFocusDecoration()
    }

    // Routes a pressed key that the focused window and its parents all declined.
    //
    // Explicit intent comes first: a shortcut registered anywhere on the routing chain outranks
    // every default. What is left goes to the keyboard navigation of the surface, which is why a
    // widget wanting Tab, Enter, or Escape for itself only has to accept the event —
    // [[Gui.RichEditCtrl]] keeps its tabulation and the property grid keeps its row-to-row Tab
    // without either of them knowing that a traversal exists.
    internal mtd routeUnhandledKey(from: *Wnd, key: Input.Key, modifiers: Input.KeyModifiers)
    {
        let surface = from.surface
        let current = .keyboardFocusWnd?.surface
        if not surface or from.isPendingDestroy or (current and current != surface)
        {
            return
        }

        if .usesNativeWindows() and not .acceptsNativeKeyboard(surface)
        {
            return
        }

        let id = from.keyShortcut(modifiers, key)
        if id != null
        {
            from.sendCommandEvent(id)
            return
        }

        discard surface.navigateKey(from, key, modifiers)
    }

    // Frequently queried application services and per-frame input state.
    #[Swag.Inline]
    {
        // Returns a mutable borrow of the keyboard state.
        mtd keyboardRef()->*Input.Keyboard => ref .keyboard

        // Returns a mutable borrow of the mouse state.
        mtd mouseRef()->*Input.Mouse => ref .mouse

        // Returns the duration of the current frame, in seconds.
        mtd const deltaSeconds()->f32 => .timing.deltaSeconds
    }

    // Sets the lower and upper bounds applied to measured frame durations, in seconds.
    //
    // Bounds apply from the next timing update. Equal bounds produce a fixed frame duration;
    // `minimum` must be nonnegative and `maximum` must be at least `minimum`.
    mtd setFrameDeltaRange(minimum, maximum: f32)
    {
        Swag.assert(minimum >= 0 and maximum >= minimum, "frame delta range must be nonnegative and ordered")
        .timing.minimumDeltaSeconds = minimum
        .timing.maximumDeltaSeconds = maximum
    }

    // Returns whether pictures must be complete in one pass, as a headless test host asks: no
    // streaming or upload budget measured in time applies.
    mtd const isDeterministicStreaming()->bool => .deterministicStreaming

    // Selects an offscreen renderer borrowed by every painter and surface of this application.
    //
    // Call this before [[Gui.Application.createSurface]]. The concrete renderer must outlive the
    // application. When omitted, the first surface opens the application Vulkan renderer.
    mtd setRenderer(renderer: Pixel.IRenderer)
        where .renderer keeps renderer
    {
        Swag.assert(not .mainSurface and not .vulkanRequested, "renderer must be selected before creating a surface")
        .renderer = renderer
    }

    internal mtd clearWndInputState(wnd: *Wnd)
    {
        if wnd == .mouseEnterWnd or wnd.isOwnerOf(.mouseEnterWnd)
        {
            .mouseEnterWnd = null
        }

        if wnd == .mouseTargetWnd or wnd.isOwnerOf(.mouseTargetWnd)
        {
            .mouseTargetWnd = null
        }

        if wnd == .mouseCaptureWnd or wnd.isOwnerOf(.mouseCaptureWnd)
        {
            .releaseMouse()
        }

        .forgetKeyboardFocus(wnd)
        if wnd == .dragEnterWnd or wnd.isOwnerOf(.dragEnterWnd)
        {
            .dragEnterWnd = null
        }
    }

    // Creates a main surface and runs its application until shutdown.
    //
    // Clearing `borders` or `canSize` removes the themed border or the resizing from the standard
    // window, `hook` intercepts the events of the surface view, and `init` runs once the surface
    // exists, before it is shown. A smoke run stops on its own after the frame budget its
    // launcher set, so an example written with this needs nothing special to be exercised by the
    // test suite; `testFrames` is ignored. A startup error is reported to the user and exits the program.
    func runSurface(x, y, width, height: s32, title: maybe string = null, view: maybe *Wnd = null, borders = true, canSize = true, hook: maybe HookEvent = null, init: maybe func(*Application) = null, testFrames: u32 = 50)
    {
        discard testFrames
        var app: Application

        var flags = SurfaceFlags.StandardWindow
        if not canSize
        {
            flags &= ~.Resizable
        }

        if not borders
        {
            flags &= ~.Border
        }

        let surface = app.createStartupSurface(x, y, width, height, title, flags, view, hook)
        surface.setTitle(title)
        if init
        {
            init(ref app)
        }

        surface.show()
        app.run()
    }

    // Creates an initially hidden top-level surface.
    //
    // The first surface initializes the shared renderer and theme and becomes
    // [[Gui.Application.mainSurface]]. `width` and `height` are logical units: on a scaled
    // display the native window is created proportionally larger, in physical pixels. `x` and
    // `y` are physical desktop pixels.
    //
    // `view` becomes the root view of the surface, or a plain [[Gui.Wnd]] is created when it is
    // `null`; `hook` intercepts the events of that view. `surfaceId` names the native window, so
    // another process can reach it through [[Gui.Surface.sendCustomMessage]]. Fails when the
    // native window or its rendering context cannot be created. Returns a non-null surface
    // owned by the application; the pointer remains valid until that surface is destroyed.
    mtd createSurface(x, y, width, height: s32, flags = SurfaceFlags.StandardWindow, view: maybe *Wnd = null, hook: maybe HookEvent = null, surfaceId: maybe string = null)->*Surface fail
    {
        let surface = Memory.new!{Surface}()
        var surfaceCreated: bool
        defer if not surfaceCreated
        {
            surface.destroyNative()
            Memory.delete(surface.wnd)
            Memory.delete(surface)
        }

        surface.app       = me
        surface.position  = {x, y, width, height}
        surface.surfaceId = surfaceId

        if not .mainSurface
        {
            .refreshSystemMotionPreference()
            .refreshSystemAppearance()
            if .renderer == null and not .vulkanRequested
            {
                try .useVulkan({rayQueries: false})
            }

            if .theme == null
            {
                .theme = Memory.new!{Theme}()
            }

            .style.own(.theme, me)
            registerDefaultThemeResources(ref .resources)
            registerDefaultStrings(ref .resources)
        }

        try Surface.create(surface, x, y, width, height, flags, .mainSurface)
        surfaceCreated = true

        if not .mainSurface
        {
            .renderer.setCurrentContext(surface.rc)
            .renderer.init()

            .theme.setupDefault(.renderer, ref .resources, surface.dpiScale)
            .mainSurface = surface
        }

        // A surface on a scaled display needs the theme atlas at least at its density.
        .ensureThemeAtlasScale(surface.dpiScale)

        // The first surface initializes the theme only just above, so the caption and
        // border paddings computed during Surface.create were still zero. Apply them
        // again now: the view created below must see its final client rectangle in its
        // create event, because callers legitimately lay out their content there.
        surface.applySurfaceFlags()

        .registerSurface(surface)

        with surface
        {
            .wnd.create(view, hook)
            .wnd.surface = surface
            .wnd.itf     = surface.wnd
            .wnd.computeStyle()
            .wnd.view.computeStyle()
            .wnd.sendResizeEvent()
        }

        return surface
    }

    // Selects the file used to persist surface placement with [[Gui.Application.saveState]] and [[Gui.Application.loadState]].
    //
    // The folders above `path` need not exist: the first save creates them.
    mtd setStatePath(path: string)
    {
        if .statePath != path
        {
            .stateWriteBlocked = false
        }

        .statePath = path
    }

    // Selects the application icon before the first surface is created.
    //
    // The image becomes the native window icon — taskbar, task switcher, native caption —
    // and the mark a drawn caption shows beside its title. A surface that wants another one
    // there overrides it with [[Gui.Surface.setIcon]].
    mtd setAppIcon(img: Pixel.Image)
        where ends .appIcon
    {
        .appIcon       = img
        .appIconLoaded = false
    }

    // Returns the application mark at `size` logical pixels, cut to sit on `ground`, or an invalid icon when the application declares none.
    //
    // This is the mark in its own two colors, for a place that shows the brand, such as the About
    // box. Window captions use [[Gui.Application.appGlyph]] instead. The mark ships
    // flattened — one glyph over one ink tile — because that is what a taskbar, a file list and
    // an installer need. On a dark ground the tile is keyed out and the glyph floats free, where
    // the tile would have read as a black square around it.
    //
    // On a light ground it cannot be, and this is the whole reason `ground` is asked for: the
    // glyph is Voltage, and Voltage on paper is a mark nobody sees, so the tile stays.
    //
    // The cuts are uploaded once, on the first call, so this can be asked for from inside a
    // paint without costing anything after the first frame.
    mtd appIconAt(size: f32, ground: Pixel.Color)->Icon
    {
        var result: #returntype
        if not .appIcon.isValid()
        {
            return result
        }

        .loadAppIconCuts()
        let list = markReadsOn(ground) ? ref .appIconList : ref .appIconTileList
        if not list.isValid()
        {
            return result
        }

        result = Icon.from(list, 0, size, size)

        // The mark carries its own two colors; drawn through the caption tint it would
        // collapse to one. An explicit white leaves the raster alone.
        result.color = Pixel.Argb.White
        return result
    }

    // Returns the application glyph at `size` logical pixels, monochrome, or an invalid icon when the application declares none.
    //
    // A window signs its corner with the glyph alone, in one ink taken from the theme, so it reads
    // the same on Encre and on Papier where a Voltage glyph would vanish. The icon carries no
    // tint of its own: whoever draws it chooses the ink.
    mtd appGlyph(size: f32)->Icon
    {
        var result: #returntype
        if not .appIcon.isValid()
        {
            return result
        }

        .loadAppIconCuts()
        if .appIconGlyphList.isValid()
        {
            result = Icon.from(ref .appIconGlyphList, 0, size, size)
        }

        return result
    }

    // Uploads the cuts of the application icon, once.
    //
    // The two colors are the ones the chart declares for every product mark, so the derivation
    // follows the same rule as the art. They are uploaded on the first call, so a paint can ask
    // for a cut without costing anything after the first frame.
    private mtd loadAppIconCuts()
    {
        // Initial surface layout asks for the glyph before a rendering context exists. The
        // first surface repeats layout after renderer initialization; upload on that pass.
        if not .mainSurface or .appIconLoaded
        {
            return
        }

        var mark = .appIcon.convertedTo(.RGBA8)
        var tile = .renderer.addImage(mark)
        if not tile.isValid()
        {
            return
        }

        mark.keyOutGround(MarkInk, MarkVoltage)
        var icon = .renderer.addImage(mark)
        if not icon.isValid()
        {
            .renderer.removeTexture(ref tile)
            return
        }

        // The window glyph keeps the coverage of the keyed-out mark and takes white for its ink,
        // so a tint gives it any one color. `mark` is straight RGBA8 here.
        mark.transformPixels()
        {
            pix[0], pix[1], pix[2] = 0xFF
        }

        let glyph = .renderer.addImage(mark)
        if not glyph.isValid()
        {
            .renderer.removeTexture(ref tile)
            .renderer.removeTexture(ref icon)
            return
        }

        .appIconTileList.set(tile)
        .appIconList.set(icon)
        .appIconGlyphList.set(glyph)
        .appIconLoaded = true
    }

    // Applies the theme sheet resource `themes/<name>.tweak` and refreshes every surface.
    //
    // The sheet is resolved through [[Gui.Application.resources]], so it can come from a disk
    // folder or from embedded bytes. Values not named by the sheet keep the current theme, which
    // makes a sheet a delta over whatever palette is already applied. Call it once the first
    // surface exists; it fails when the resource is missing or the sheet is malformed.
    mtd loadTheme(name: string) fail
    {
        Swag.assert(.theme != null, "the theme exists once the first surface is created")
        try .theme.loadSheet(ref .resources, Format.toString("themes/%.tweak", name).toString())
        .notifyThemeChanged()
    }

    // Applies the language `tag` to every registered string table and refreshes every surface.
    //
    // [[Gui.ReferenceLanguage]] restores the built-in reference strings. Any other tag
    // resets the tables to their reference values, then applies the
    // `lang/<tag>/<file>.tweak` resource of each registered table; a table without a file
    // for that tag keeps its reference strings. Fails when the tag is not registered
    // through [[Gui.registerLanguage]] or has no language file for any registered table,
    // so a mistyped tag cannot silently present itself as applied. Menus and
    // command-driven controls pick the new strings up on their next update. A [[Gui.Label]]
    // bound with [[Gui.Label.setLocalizedText]] refreshes itself when notified; other text set
    // once at construction keeps its wording until the window is created again, so a window
    // that must follow the switch listens for the [[Gui.NotifyEvent.Kind.LanguageChanged]]
    // notification or rebuilds itself.
    mtd setLanguage(tag: string) fail
    {
        try applyLanguage(ref .resources, tag)
        .notifyLanguageChanged()
    }

    // Applies the registered language that best matches the language of the user account.
    //
    // [[Gui.systemLanguage]] falls back to [[Gui.ReferenceLanguage]], so this only fails
    // on an installation whose language resources are missing.
    mtd setSystemLanguage() fail
    {
        try .setLanguage(systemLanguage())
    }

    // Returns the active language tag, `"en"` by default.
    func language()->string => activeLanguage()

    // Applies the theme `appearance` names and repaints every surface in it.
    //
    // [[Gui.AppearanceTheme.System]] follows the light or dark setting of the operating system,
    // and keeps following it: when the user changes that setting while the application runs, the
    // theme changes with it. A theme sheet applied afterwards stays in force until the next call
    // or, under `System`, until the setting changes. Use [[Gui.AppearanceButton]] to resolve
    // `Document` for a specific document. A direct call treats it as `System`.
    mtd setAppearance(appearance: AppearanceTheme)
    {
        .appearance = appearance
        .applyAppearance()
    }

    // Reports whether the current appearance resolves to Papier, the light theme.
    mtd const usesLightTheme()->bool
    {
        switch #complete .appearance
        {
        case .Dark:  return false
        case .Light: return true
        case .System, .Document: return .systemPrefersLight
        }
    }

    // Applies the theme the current appearance resolves to.
    internal mtd applyAppearance()
    {
        if .usesLightTheme()
        {
            .theme.setLight()
        }
        else
        {
            .theme.setDark()
        }

        .notifyThemeChanged()
    }

    // Records the platform light or dark setting, and follows it when the appearance says so.
    internal mtd setSystemPrefersLight(light: bool)
    {
        if .systemPrefersLight == light
        {
            return
        }

        .systemPrefersLight = light
        if .appearance == .System or .appearance == .Document
        {
            .applyAppearance()
        }
    }

    // Overrides or restores the platform reduced-motion preference.
    mtd setMotionPreference(preference: MotionPreference)
    {
        let wasReduced = .isReducedMotion()
        .motionPreference = preference
        if not wasReduced and .isReducedMotion()
        {
            .animator.finishDecorative()
        }
    }

    // Reports whether decorative finite transitions complete immediately.
    mtd const isReducedMotion()->bool
    {
        switch #complete .motionPreference
        {
        case .System:  return .systemReducedMotion
        case .Full:    return false
        case .Reduced: return true
        }
    }

    // Emits a language-change notification throughout every surface tree.
    //
    // Rebuilding its own content is the supported answer to this notification — a panel
    // generated from reflection has no other way to change language — so the walk is written
    // to survive a handler that restructures the tree under it: children are taken as a
    // snapshot, and a window that left the tree meanwhile is skipped rather than sent to.
    private mtd notifyLanguageChanged()
    {
        func updateLanguage(app: *Application, wnd: *Wnd)
        {
            if not wnd.surface
            {
                return
            }

            wnd.invalidate()

            var children: Array!{*Wnd}
            children.add(wnd.children.toSlice())
            for c in children
            {
                updateLanguage(app, c)
            }

            if not wnd.surface
            {
                return
            }

            app.sendBroadcastNotifyEvent(wnd, .LanguageChanged)
        }

        for s in .surfaces
        {
            updateLanguage(me, s.wnd)
            if not s.wnd.children.contains(s.wnd.view)
            {
                updateLanguage(me, s.wnd.view)
            }
        }
    }

    // Sharpens the shared theme atlas for a surface at `scale`, and resolves every style again when it changed.
    //
    // A window with local style overrides draws from a private copy of the theme, and that copy
    // still names the texture the sharper atlas has just replaced and released.
    internal mtd ensureThemeAtlasScale(scale: f32)
    {
        let previous = .theme.res.atlasScale
        .theme.ensureAtlasScale(.renderer, scale)
        if .theme.res.atlasScale != previous
        {
            .notifyThemeChanged()
        }
    }

    // A native input-layout update is distinct from changing Gui.strings. Only the affected
    // surface tree is notified, so Windows can forward one window message without duplicating
    // notifications for the application's other top-level windows.
    internal mtd notifyKeyboardLayoutChanged(root: *Wnd)
    {
        func updateLayout(app: *Application, wnd: *Wnd)
        {
            if not wnd.surface
            {
                return
            }

            wnd.invalidate()
            var children: Array!{*Wnd}
            children.add(wnd.children.toSlice())
            for child in children
            {
                updateLayout(app, child)
            }

            if wnd.surface
            {
                app.sendBroadcastNotifyEvent(wnd, .KeyboardLayoutChanged)
            }
        }

        updateLayout(me, root)
    }

    // Recomputes styles and emits a theme-change notification throughout every surface tree.
    mtd notifyThemeChanged()
    {
        func updateTheme(app: *Application, wnd: *Wnd)
        {
            wnd.style.dirty = true
            wnd.computeStyle()
            wnd.invalidate()

            // A handler can rebuild its content: walk a snapshot, and skip what left the tree.
            var children: Array!{*Wnd}
            children.add(wnd.children.toSlice())
            for c in children where c.surface != null
            {
                updateTheme(app, c)
            }

            app.sendBroadcastNotifyEvent(wnd, .ThemeChanged)
        }

        .dirtyTheme += 1
        for s in .surfaces
        {
            s.applyNativeSurfaceFlags()
            updateTheme(me, s.wnd)
        }
    }

    private mtd serializeState(ser: *Serializer) fail
    {
        try ser.beginSection(.Unordered)
        if ser.isWrite
        {
            try ser.serialize("keyboardShortcuts", ref .shortcutOverrides)
        }
        else
        {
            var bindings: Array!{ShortcutOverride}
            try ser.serialize("keyboardShortcuts", ref bindings)
            .restoreShortcuts(#move bindings)
        }

        try ser.serialize("checkForUpdates", ref .checkForUpdates)

        for s in .surfaces
        {
            try s.serializeState(ser)
        }

        try ser.endSection()
    }

    private func stateId(text: string)->Guid128
    {
        var result: Guid128
        let valid = Guid128.tryParse(text, ref result)
        Swag.assert(valid)
        return result
    }

    private func stateContainerKind()->Guid128 => stateId("89c98d18-11dc-42a0-910c-4bb64b3e2776")
    private func stateChunkRole()->Guid128     => stateId("a37d3af6-2ba5-4bc4-b796-48878fd09fe4")
    private func tagBinStateType()->Guid128    => stateId("9a780698-6217-4a14-8420-bbb0ab07172a")
    private func stateImageRole()->Guid128     => stateId("dd9d7c83-3664-4a2d-b1ef-85340b418706")

    // Saves serializable surface placement to the configured SCC file using TagBin.
    mtd saveState() fail
    {
        if .statePath.isEmpty()
        {
            return
        }

        if .stateWriteBlocked
        {
            fail Errors.InvalidFormatError{"Saving GUI state would replace a file that could not be fully read"}
        }

        var writer: Scc.Writer
        writer.initialize(stateContainerKind())

        let role    = stateImageRole()
        let replace = func|writer = ref writer, role|(data: *const void, type: typeinfo, value: *Value)->bool fail
        {
            if type != Pixel.Image
            {
                return false
            }

            let image = cast(*const Pixel.Image, data)
            if not image.pixels.count
            {
                return false
            }

            let options = Scc.ChunkOptions{roleId: role, codecId: Scc.deflateCodecId(), flags: .Required}
            let id      = try Pixel.SccImage.add(writer, image, options)
            deref value = Value.fromBytes(id.bytes)
            return true
        }

        var fields: Value
        var ser:    Serializer
        try ser.startNamed(ref fields, true, encode: replace)
        try .serializeState(ref ser)
        try ser.end()

        var document = try Value.record(tagBinStateType(), 1)
        try document.addField(1, fields)
        let stateBytes = try TagBin.encode(ref document)

        var manifest: Scc.Manifest
        manifest.name       = String.from(Path.fileName(.statePath) orelse "")
        manifest.modifiedAt = Time.DateTime.now()

        deref writer.manifest() = #move manifest
        let stateId = try writer.addChunk(stateBytes.toSlice(),
                                          {typeId: tagBinStateType(), roleId: stateChunkRole(), flags: .Required | .Metadata})

        var entry: Scc.Entry
        entry.id           = Guid128.random()
        entry.kind         = .File
        entry.name         = "state"
        entry.primaryChunk = stateId
        writer.manifest().entries.add(#move entry)
        if let folder = Path.directoryName(.statePath)
        {
            try Directory.create(folder, recurse: true)
        }

        try writer.saveAtomic(.statePath)
    }

    // Loads serializable surface placement from the configured SCC file.
    mtd loadState() fail
    {
        if .statePath.isEmpty()
        {
            return
        }

        .stateWriteBlocked = File.exists(.statePath)
        var reader: Scc.Reader
        try reader.initialize(.statePath)
        if reader.kind() != stateContainerKind()
        {
            fail Errors.InvalidFormatError{"GUI state file has a different SCC profile"}
        }

        let state = reader.findRole(stateChunkRole())
        if not state or state.typeId != tagBinStateType()
        {
            fail Errors.InvalidFormatError{"GUI state file has no TagBin state chunk"}
        }

        let bytes    = try reader.readChunk(state.id)
        var document = try TagBin.decode(bytes.toSlice())
        if try document.getTypeId() != tagBinStateType() or try document.getSchemaVersion() != 1
        {
            fail Errors.InvalidFormatError{"GUI state file has a different TagBin schema"}
        }

        var fields = try document.field(0)
        if fields.id != 1 or document.count() != 1
        {
            fail Errors.InvalidFormatError{"GUI state file is missing its named state"}
        }

        let role    = stateImageRole()
        let restore = func|reader = ref reader, role|(data: *void, type: typeinfo, value: *const Value)->bool fail
        {
            if type != Pixel.Image or value.valueKind() != .Bytes
            {
                return false
            }

            let bytes = try value.asBytes()
            if bytes.count != #sizeof(Guid128)
            {
                fail Errors.InvalidFormatError{"GUI state has an invalid image reference"}
            }

            var id: Guid128
            Memory.copy(ref id, bytes.storage(), bytes.count)
            let chunk = reader.findChunk(id)
            if not chunk or chunk.roleId != role
            {
                fail Errors.InvalidFormatError{"GUI state references a missing image"}
            }

            deref cast(*Pixel.Image, data) = try Pixel.SccImage.read(reader, id)
            return true
        }

        var serializer: Serializer
        try serializer.startNamed(ref fields.value, false, decode: restore)
        try .serializeState(ref serializer)
        try serializer.end()
        .stateWriteBlocked = false
    }

    // Returns the window currently holding mouse capture.
    mtd const mouseCapture()->maybe *Wnd => .mouseCaptureWnd

    // Sets the captured window without asking the platform for a real capture.
    //
    // 'captureMouse' is the way a window takes the mouse; this one exists for the headless
    // host and its tests, which simulate the platform side themselves.
    internal mtd setMouseCaptureRaw(wnd: maybe *Wnd)
        where .mouseCaptureWnd keeps wnd
    {
        .mouseCaptureWnd = wnd
    }

    // Sends the destroy event to `wnd`, unregisters it, and queues its storage for release.
    // Callers close a window with `Wnd.destroy`, which defers this to the end of the frame.
    internal mtd destroyWnd(wnd: *Wnd)
        where .toDelete keeps wnd.allocation
        where ends .toDelete
    {
        .retireUserHotKeys(wnd)
        var evt = DestroyEvent{}
        wnd.sendEvent(ref evt)

        // A child that came after the destruction of its parent was decided leaves with it.
        var at = 0_u64
        while at < wnd.children.count
        {
            let child = wnd.children[at]
            if child.isPendingDestroy
            {
                at += 1
                continue
            }

            child.destroyNow()
            if at < wnd.children.count and wnd.children[at] == child
            {
                at += 1
            }
        }

        if wnd.parent is SurfaceWnd as frame where frame.view != null and frame.view == wnd
        {
            frame.view = null
        }

        .forgetTaskTargets(wnd)
        .unregisterWnd(wnd)

        // Remove from parent
        if wnd.parent and not wnd.parent.isPendingDestroy
        {
            let detached = wnd.parent.detachChild(wnd)
            Swag.assert(detached)
        }

        if wnd.allocation
        {
            .toDelete.add({ptr: wnd.allocation, type: unwrap wnd.allocatedType})
        }
    }

    internal mtd windowAtMouse()->maybe *Wnd => .windowAt(.mouse.position())

    // Returns the deepest window under a physical screen position, or `null` when none is there.
    //
    // Which surface the position falls on is asked of the desktop, so this is for a caller that
    // has only a position — the pointer. A caller that already knows the surface asks it
    // directly through [[Gui.Surface.windowAt]]: the desktop's answer is about whatever window
    // happens to be topmost there, which during a drag is the shell's own drag image.
    internal mtd windowAt(screenPos: Math.Point)->maybe *Wnd
    {
        let targetSurface = .surfaceAt(screenPos.x, screenPos.y)
        if not targetSurface
        {
            return null
        }

        return targetSurface.windowAt(screenPos)
    }

    // Returns `wnd` or its closest enabled ancestor, or `null` when nothing there takes input.
    internal func skipDisabled(wnd: maybe *Wnd)->maybe *Wnd
    {
        if not wnd
        {
            return null
        }

        if wnd.surface!.isDisabled
        {
            return null
        }

        var scan = wnd
        while scan
        {
            let cur = scan
            if cur.isEnabled()
            {
                break
            }

            scan = cur.parent
        }

        return scan
    }

    // Records whether the application owns the active native window, keeps its modal surfaces
    // in front, and repaints every surface.
    internal mtd setActivated(activated: bool)
    {
        if .isActivated == activated
        {
            return
        }

        .isActivated = activated
        for s in .modalSurfaces
        {
            s.bringToFront()
        }

        // A click in another application reaches none of these windows.
        if not activated
        {
            .notifyPressedElsewhere()
        }

        // No window looks different while another application is active.
        for s in .surfaces
        {
            s.invalidatePresentation()
        }
    }

    // Tells the global hooks that a press went where no window of the application hears it, so
    // that a transient popup closing on a click outside it closes then too.
    internal mtd notifyPressedElsewhere()
    {
        var evt = NotifyEvent{kind: .PressedElsewhere}
        .callHooks(ref evt)
    }

    // Schedules every surface for a complete repaint.
    mtd invalidate()
    {
        for s in .surfaces
        {
            s.invalidate()
        }
    }

    // Posts a thread-safe request to leave the event loop with `quitCode`.
    mtd postQuitEvent(quitCode: s32 = 0)
        where ends .postedEvents
    {
        let evt = Event.create!{QuitEvent}()
        evt.quitCode = quitCode
        .postEvent(evt)
    }

    // Queues an event from any thread for delivery during the next frame.
    //
    // Allocate the event with [[Gui.Event.create]]: the queue owns it and releases it after
    // dispatch. A [[Gui.CommandEvent]] retains a copy of its identifier when it is posted.
    mtd postEvent(event: IEvent)
        where .postedEvents keeps event
        where ends .postedEvents
    {
        if event is CommandEvent as command
        {
            command.retainId()
        }

        Sync.scopedLock(ref .mutexPostedEvents)
        .postedEvents.add(event)
    }

    // Lists `wnd` as the receiver of the end of a task, and returns the number that names it for [[Gui.Application.postTaskEvent]].
    internal mtd addTaskTarget(wnd: *Wnd)->u64
        where .taskTargets keeps wnd
        where ends .taskTargets
    {
        Sync.scopedLock(ref .mutexPostedEvents)
        .lastTaskTarget += 1
        .taskTargets.add(TaskTarget{.lastTaskTarget, wnd})
        return .lastTaskTarget
    }

    // Takes a window that ends out of the receivers. A hidden one stays: it still learns that its tasks ended.
    private mtd forgetTaskTargets(wnd: *Wnd)
        where ends .taskTargets
    {
        Sync.scopedLock(ref .mutexPostedEvents)
        for index in reversed(.taskTargets.count) where .taskTargets[index].wnd == wnd
        {
            .taskTargets.removeAt(index)
        }
    }

    // Tells the window that `id` names that `task` ended, from any thread. A window that is gone has no number any more: the lock is held
    // until the event is in the queue, where the end of the window finds it.
    internal mtd postTaskEvent(id: u64, task: *const Swag.TaskState)
        where .postedEvents keeps task
        where ends .postedEvents
        where ends .taskTargets
    {
        Sync.scopedLock(ref .mutexPostedEvents)
        for target, index in .taskTargets where target.id == id
        {
            let evt = Event.create!{TaskEvent}()
            evt.target     = target.wnd
            evt.task       = task
            evt.submission = task.currentSubmission()
            .postedEvents.add(evt)
            .taskTargets.removeAt(index)
            return
        }
    }

    // Delivers an event synchronously through the GUI routing chain.
    mtd sendEvent(event: IEvent)
    {
        .sendEventPrivate(event, null)
    }

    // Creates a repeating timer that sends [[Gui.TimerEvent]] values to `target`.
    //
    // `time` is the period and must be positive. The application owns the timer: release it
    // with [[Gui.Application.removeTimer]], or let the destruction of `target` retire it.
    mtd addTimer(time: Time.Duration, target: *Wnd)->*Timer
        where ends .timers
        where .timers keeps target
        where result keeps target
    {
        let timer = Memory.new!{Timer}()
        Swag.assert(time.milliseconds() > 0, "timer period must be positive")
        timer.periodMilliseconds = time.milliseconds()
        timer.target = target
        .timers.add(timer)
        return timer
    }

    // Removes a timer created by [[Gui.Application.addTimer]].
    //
    // The timer sends no event from here on. The application releases it once the current event is
    // over, so that the code which runs during the event can still read it.
    //
    // Scheduling a target window for destruction retires its timers, so a window that still names
    // one from its own cleanup lands here on a timer this application no longer owns. The registry
    // is what answers that: once a retirement has been flushed the timer is released, and reading
    // its own fields to recognize the duplicate request would read freed memory.
    mtd removeTimer(timer: *Timer)
        where ends .timersToDelete
    {
        for own in .timers where own == timer and not own.isPendingRemoval
        {
            own.isPendingRemoval = true
            .timersToDelete.add(own)
            break
        }
    }

    // Reports whether this application still owns `timer`, without reading through it.
    internal mtd const ownsTimer(timer: *const Timer)->bool
    {
        for t in .timers where t == timer
        {
            return true
        }

        return false
    }

    // Asks for [[Gui.IWnd.onFrameEvent]] on `target` at the start of every rendered frame.
    //
    // A surface view is sent one `FrameEvent` before the loop starts, carrying `firstFrame`; that
    // is a startup hook. This is the per-frame half, and it is how a window defers work to the
    // next frame — a rebuild asked for from inside a change notification, where rebuilding on the
    // spot would destroy the control that is reporting.
    //
    // Register a window once. Destroying it drops it from the list, so a normal teardown needs
    // no [[Gui.Application.unregisterFrameEvent]].
    mtd registerFrameEvent(target: *Wnd)
        where .frameEvents keeps target
        where ends .frameEvents
    {
        Swag.assert(not .frameEvents.contains(target))
        .frameEvents.add(target)
    }

    // Stops sending the per-frame event to `target`.
    //
    // Unregistering a window that is not registered does nothing.
    mtd unregisterFrameEvent(target: *Wnd)
    {
        .frameEvents.remove(target)
    }

    internal mtd registerHookEvents(target: *Wnd)
        where .hookOnEvent keeps target
        where ends .hookOnEvent
    {
        Swag.assert(not .hookOnEvent.contains(target))
        .hookOnEvent.add(target)
    }

    internal mtd unregisterHookEvents(target: *Wnd)
    {
        .hookOnEvent.remove(target)
    }

    // Selects the cursor for the current frame; the next frame restores automatic selection.
    mtd setFrameCursor(cursor: Cursor)
        where .frameCursor.cursor keeps cursor
    {
        .frameCursor = cursor
    }

    internal mtd pointerCursor(target: maybe *Wnd)->Cursor
        where result from me or target
    {
        if .cursorHidden
        {
            return Cursor.from(.Hidden)
        }

        if .frameCursor.isValid()
        {
            return .frameCursor
        }

        if target and target.cursor.isValid()
        {
            return target.cursor
        }

        return Cursor.from(.Arrow)
    }

    // Hides the native pointer until the next physical pointer movement.
    //
    // A movement restores automatic cursor selection from the window under the pointer.
    mtd setCursorHidden(hidden: bool)
    {
        if .cursorHidden == hidden
        {
            return
        }

        .cursorHidden = hidden

        // Revealing the pointer must preserve the cursor of the captured or hovered control.
        if .renderer != null and .usesNativeWindows()
        {
            Cursor.activate(.pointerCursor(.mouseCaptureWnd orelse .mouseEnterWnd))
        }
    }

    // Whether the native pointer is hidden until it moves.
    mtd isCursorHidden()->bool => .cursorHidden

    // Starts a GUI session whose frames are driven by an external loop.
    //
    // Call after creating the main surface, then use [[Gui.Application.runHostedFrame]].
    mtd beginHostedRun()
    {
        .mustQuit = false
        .quitCode = 0
        if not .hostedRun
        {
            .hostedRun      = true
            .hostedPriority = enterFramePriority()
        }

        .sendStartupFrames()
    }

    // Processes a frame and returns whether the hosted GUI session is still open.
    //
    // Closing the main surface or requesting quit destroys the remaining surfaces before this
    // returns false. The host may create a new main surface and start another session.
    //
    // Inside a modal loop, it releases nothing and only reports whether the session is still open.
    mtd runHostedFrame()->bool
        where ends .toDelete
    {
        .runFrame()
        let isOpen = .mainSurface != null and not .mustQuit
        if isOpen or .inModalLoop != 0
        {
            return isOpen
        }

        if .hostedRun
        {
            .hostedRun = false
            leaveFramePriority(.hostedPriority)
        }

        for surface in .surfaces
        {
            surface.destroy()
        }

        .sendDestroyEvents()
        .sendPostedEvents()
        .deletePointers()
        return false
    }

    private mtd sendStartupFrames()
    {
        for surface in .surfaces
        {
            var evt = FrameEvent{firstFrame: true}
            surface.wnd.view.sendEvent(ref evt)
        }
    }

    // Processes frames until a quit event is received and returns its exit code.
    //
    // A nonzero [[Gui.Application.maxRunFrame]] also ends the loop after that many frames, with
    // exit code zero.
    #[Swag.Discardable]
    mtd run()->s32
    {
        // A smoke run is bounded by whoever launched it. Applying it here means no
        // application, example or script has to recognize that it is being exercised.
        if not .maxRunFrame
        {
            .maxRunFrame = Env.smokeFrames()
        }

        .frameTrace.setup()

        // The thread that draws waits for nothing but its turn: a machine busy with other programs, or with the
        // workers of this one, must not take it away in the middle of a frame.
        let previous = enterFramePriority()
        defer leaveFramePriority(previous)

        .sendStartupFrames()
        while not .mustQuit
        {
            .runFrame()
        }

        .frameTrace.report()
        if not .restartPath.isEmpty()
        {
            discard catch Env.startProcess(.restartPath.toString())
        }

        return .quitCode
    }

    // Ends the innermost modal loop with `exitId` as its result.
    mtd exitModal(exitId: string = "")
        where .endModalExit keeps exitId
    {
        .endModal     = true
        .endModalExit = exitId
    }

    // Returns the native shell icon for a file name or extension.
    mtd fileIcon(name: string, small = true)->Icon => .fileOrDirectoryIcon(name, false, small)

    // Returns the native shell icon for a directory.
    mtd directoryIcon(name: string, small = true)->Icon => .fileOrDirectoryIcon(name, true, small)

    // Enables or disables native delivery of the application's system-wide shortcuts.
    mtd setGlobalHotKeysEnabled(enabled = true)
    {
        if .hotKeysDisabled == not enabled
        {
            return
        }

        .hotKeysDisabled = not enabled
        var lost: bool
        for index in reversed(.hotKeys.count)
        {
            let shortcut = .hotKeys[index]
            if enabled
            {
                catch registerNativeHotKey(shortcut.modifiers, shortcut.key)
                {
                    .hotKeys.removeAtOrdered(index)
                    lost = true
                }
            }
            else
            {
                unregisterNativeHotKey(shortcut.modifiers, shortcut.key)
            }
        }

        if lost
        {
            .notifyShortcutsChanged()
        }
    }

    // Registers or replaces a system-wide keyboard shortcut routed to `target` as `wndId`.
    mtd registerHotKey(modifiers: Input.KeyModifiers, key: Input.Key, wndId: WndId, target: *Wnd) fail
        where .hotKeys keeps target
        where .hotKeys keeps wndId
        where ends .hotKeys
    {
        for ref c in .hotKeys
        {
            if c.modifiers == modifiers and c.key == key
            {
                c.id     = wndId
                c.target = target
                return
            }
        }

        if not .hotKeysDisabled
        {
            try registerNativeHotKey(modifiers, key)
        }

        .hotKeys.add(KeyShortcut{modifiers, key, wndId, target})
    }

    // Unregisters a system-wide keyboard shortcut and returns whether it existed.
    mtd unregisterHotKey(modifiers: Input.KeyModifiers, key: Input.Key)->bool
    {
        for shortcut, idx in .hotKeys
        {
            if shortcut.modifiers == modifiers and shortcut.key == key
            {
                if not .hotKeysDisabled
                {
                    unregisterNativeHotKey(modifiers, key)
                }

                .hotKeys.removeAtOrdered(idx)
                return true
            }
        }

        return false
    }

    // Unregisters every system-wide keyboard shortcut owned by this application.
    mtd unregisterAllHotKeys()
    {
        if not .hotKeysDisabled
        {
            for shortcut in .hotKeys
            {
                unregisterNativeHotKey(shortcut.modifiers, shortcut.key)
            }
        }

        .hotKeys.clear()
    }

    internal mtd hotKeyShortcut(modifiers: Input.KeyModifiers, key: Input.Key)->struct { id: maybe WndId, wnd: maybe *Wnd }
    {
        for c in .hotKeys
        {
            if c.modifiers == modifiers and c.key == key
            {
                return {id: c.id, wnd: c.target}
            }
        }

        return {id: null, wnd: null}
    }

    internal mtd hotKeyShortcutName(wndId: WndId)->String
    {
        var result: #returntype
        for c in .hotKeys
        {
            if c.id == wndId
            {
                result = Input.formatKeyShortcut(c.modifiers, c.key)
                return result
            }
        }

        return result
    }
}
