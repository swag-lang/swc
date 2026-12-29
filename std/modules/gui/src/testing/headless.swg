#global public
#global namespace Testing

using Swag, Core, Pixel

// One labelled edit box of a modal to fill before accepting it.
struct AutoEdit
{
    public
    {
        label: String     // Label of the edit box to fill.
        text:  String     // Text typed into it.
    }
}

// Selects one action performed by the deterministic modal UI driver.
enum AutoStageKind
{
    ModalButton      // Fills staged inputs, then activates a modal button.
    PopupSubMenu     // Opens a submenu by label.
    PopupItem        // Activates a popup item by identifier.
    OptionRow        // Activates a row of an option sheet by its wording.
}

// One step of the auto UI driver armed by [[Gui.Testing.HeadlessHost.clickModalButtonWhenShown]] and its siblings.
struct AutoStage
{
    public
    {
        kind:   AutoStageKind = ModalButton     // Action the stage performs.
        folder: String                 // Folder a file-dialog stage browses to first; empty keeps the current one.
        file:   String                 // File name a file-dialog stage types; empty for any other modal.
        label:  String                 // Label of the submenu a `PopupSubMenu` stage opens, or of the row an `OptionRow` stage activates.
        step:   s32                    // Direction an `OptionRow` stage steps a stepper row in.
        edits:  Array!{AutoEdit}       // Edit boxes a `ModalButton` stage fills before its click.
        button: WndId         = ""     // Modal button a `ModalButton` stage clicks, or item a `PopupItem` stage activates.
    }
}

// Hosts deterministic GUI trees, input, timers, modal dialogs, and rendering without visible windows.
//
// After [[Gui.Testing.HeadlessHost.setup]], keep the host at the same address until it is
// dropped: its windows, surfaces, renderer, and callbacks borrow the host's storage.
// Dropping the host shuts it down automatically. Data borrowed by its windows and callbacks
// must outlive the host, including destruction of its window tree.
#[Swag.NoCopy]
struct HeadlessHost
{
    public
    {
        app:          Application     // Application driven by the host.
        renderer:     RenderCpu       // Software renderer exposed by `app.renderer`.
        surface:      Surface         // Offscreen surface the host renders through.
        surfaceWnd:   SurfaceWnd      // Root window of that surface.
        root:         Wnd             // Root view a test builds its tree under.
        late theme:   *Theme          // Theme created by `setup` and shared with the application.
        mousePos:     Math.Point      // Last simulated pointer position, in physical screen pixels.
        closed:       bool            // Whether `close` ran, directly or through `closeOnCommand`.
        commandCount: u32             // Commands that reached the root since `recordCommands` or `closeOnCommand`.
        lastCommand:  maybe WndId     // Last command identifier, borrowed from this host until the next recorded command.

        // Auto UI driver state, armed by `clickModalButtonWhenShown` and its siblings.
        autoHandled:          bool       // Whether every armed stage has completed.
        autoArmed:            bool       // Whether stages are still waiting to run.
        autoHookInstalled:    bool       // Whether the driver runs on every application frame.
        autoFrames:           u32        // Frames the current stage has waited so far.
        autoMaxFrames:        u32        // Frames a stage may wait before the driver gives up.
        autoStages:           Array!{AutoStage}     // Armed stages, in the order they run.
        autoStage:            u32        // Index of the stage the driver runs next.
        readonly autoFailure: String     // Timeout explanation, empty until an armed stage fails.

        // Payload the simulated drag helpers hand to the routing, reused across one gesture the
        // way the platform layer reuses the one it reads from the source.
        dragData: DragData
    }

    initialized:        bool
    modalWaited:        u32     // Frames the dialog on top has waited with nobody to answer it.
    #[Swag.View]
    modalWaitedOn:      maybe *Surface     // Surface `modalWaited` counts for.
    autoSawModal:       bool
    autoSawButton:      bool
    autoButtonIds:      Array!{String}
    lastCommandStorage: String
}

impl HeadlessHost
{
    // Shuts down any initialized host before releasing its owned fields.
    mtd opDrop() { .shutdown() }

    // Initializes a headless application, theme, surface, and root window of the requested size.
    //
    // `width` and `height` are logical units. `dpiScale` above one renders the same
    // logical tree into a proportionally larger physical target, like a surface on a
    // scaled display; the window tree and input stay logical either way.
    // The host renders through [[Pixel.RenderCpu]] without initializing a graphics device.
    //
    // What the host draws does not depend on fonts installed on the machine. Its fallback is the
    // regular face embedded by the GUI theme; unsupported characters use its stable missing glyph.
    // A test that needs a specific real-world face supplies it with [[Pixel.FontCache.setFallbackTypeFaces]].
    mtd setup(width, height: f32, dpiScale = 1.0_f32)
    {
        // The clipboard is already faked by the sandbox; start each host from an empty one so
        // a previous test cannot leak content into this one.
        discard catch Clipboard.resetFake()

        // The language is process-wide for the same reason, and a test that switches it restores
        // it on the way out — which a failing assertion never reaches. One test left mid-switch
        // would then reword every window built after it, so a host starts from the reference
        // strings rather than from whatever the last one was doing.
        discard catch applyLanguage(ref .app.resources, ReferenceLanguage)

        .app.setRenderer(ref .renderer)
        .app.setMotionPreference(.Reduced)
        .app.deterministicStreaming = true

        // A modal loop runs the real frame loop: every frame lasts the same, so what it shows
        // counts frames rather than the time the machine took. No progress box appears unless a
        // test asks for one.
        .app.setFrameDeltaRange(1.0 / 60.0, 1.0 / 60.0)
        .app.workProgressDelayMs = Swag.U64.Max

        // Neither the drives of the machine nor the size of its screen reach a picture.
        .app.fixedDriveRoots.clear()
        .app.fixedDriveRoots.add(#os == Swag.TargetOs.Windows ? "C:/" : "/")
        .app.fixedWorkArea = Math.Rectangle{0, 0, 1920, 1080}

        .surface.rc = expect .app.renderer.createContext(cast(s32, (width * dpiScale)), cast(s32, (height * dpiScale)))
        .surface.bindPainterToRenderer(.app.renderer)
        .app.renderer.setCurrentContext(.surface.rc)
        .app.renderer.init()

        // Keep installed fonts out of every picture; the shared GUI theme provides the fallback.
        let fallback = expect Gui.embeddedTypeFace(false, .Regular)
        .app.renderer.fontCache().setFallbackTypeFaces([fallback], false)

        // Spin up the shared worker pool, the way `Application.createSurface` does for a real
        // window. A host builds its surface by hand and never goes through that path, so without
        // this every rasterization a test performs — the theme atlas below first, then every
        // painted frame — bands itself across a pool that does not exist and stays serial.
        Swag.startWorkers()

        .theme = Memory.new!{Theme}()
        .theme.colors.setDark()
        registerDefaultThemeResources(ref .app.resources)
        registerDefaultStrings(ref .app.resources)
        .theme.setupDefault(.app.renderer, ref .app.resources, dpiScale)

        // A headless surface renders into an image, with no desktop under it: a drop shadow has
        // nothing to fall on and a rounded corner would only punch holes in the corners of every
        // captured pixel. Square the surface so a test reads the tree it built, not the chrome of
        // a window that is not there; a test about the chrome sets these back itself.
        .theme.metrics.surfaceWnd_ShadowSize   = 0
        .theme.metrics.surfaceWnd_CornerRadius = 0

        .app.theme = .theme
        .app.style.own(.theme, ref .app)

        .surface.app = ref .app
        .surface.setDpiScaleRaw(dpiScale)
        .surface.position = Math.Rectangle{0, 0, width * dpiScale, height * dpiScale}
        .app.mainSurface  = ref .surface
        .app.modalWatch   = func|host = me|(surface: *Surface)->String => host.refuseUnansweredDialog(surface)

        let root = ref .root
        root.itf     = deref root
        root.surface = ref .surface
        root.style.share(ref .app.style)
        root.position        = Math.Rectangle{0, 0, width, height}
        root.backgroundStyle = .Dialog
        root.sendCreateEvent()
        root.sendResizeEvent()

        // Wire the surface root window so `topView()` and `topWindow()` resolve to the
        // root view. This enables popup-based widgets (combobox, menus, tabs)
        // which anchor their popups to the top view.
        .surfaceWnd.itf     = ref .surfaceWnd
        .surfaceWnd.surface = ref .surface
        .surfaceWnd.style.share(ref .app.style)
        .surfaceWnd.position = Math.Rectangle{0, 0, width, height}
        .surface.wnd         = ref .surfaceWnd
        .surfaceWnd.view     = root
        .app.registerSurface(ref .surface)
        .initialized = true
    }

    // Delivers an application-wide notification to the hosted tree.
    //
    // The host registers its software surface with the application. A test can also build a
    // tree directly under the standalone root, which is not a child of the surface window;
    // this helper reaches both forms, including trees outside application-wide broadcasts.
    mtd notify(kind: NotifyEvent.Kind)
    {
        // Tolerant of a handler that rebuilds its own content, the way the application's own
        // broadcast is: children are taken as a snapshot, and a window that left the tree
        // meanwhile is skipped rather than sent to.
        func send(wnd: *Wnd, kind: NotifyEvent.Kind)
        {
            if not wnd.surface
            {
                return
            }

            // A theme change is not only an event: a style that carries a font or a sheet keeps a
            // private copy of the theme it was computed against, and only a recompute replaces it.
            // Without this the tree goes on painting the palette it was built under — which reads
            // as a palette that does nothing, and is the whole of what a test here is looking at.
            if kind == .ThemeChanged
            {
                wnd.style.dirty = true
                wnd.computeStyle()
            }

            wnd.invalidate()

            var children: Array!{*Wnd}
            children.add(wnd.children.toSlice())
            for c in children
            {
                send(c, kind)
            }

            if not wnd.surface
            {
                return
            }

            wnd.surface.app.sendBroadcastNotifyEvent(wnd, kind)
        }

        // Walk the surface, the way the application's own broadcast does: a view installed with
        // `Surface.setView` is reparented under it and is no longer a child of the host's root.
        // The root is still walked when nothing adopted it, which is the plain-tree case.
        send(ref .surfaceWnd, kind)
        if not .root.parent
        {
            send(ref .root, kind)
        }
    }

    // Returns the number of surfaces open besides the host's own.
    //
    // This is what a test means when it checks that a dialog closed. The host's surface is on the
    // application's list from `setup` to `shutdown`, exactly like a real one, so the raw count
    // never returns to zero while the host is alive.
    mtd openedSurfaceCount()->u64
    {
        var result = 0_u64
        for s in .app.surfaces where s != ref .surface
        {
            result += 1
        }

        return result
    }

    // Destroys the hosted window tree, drains queued work, and releases the rendering context.
    //
    // Called automatically when the host is dropped. Does nothing before setup or after shutdown.
    mtd shutdown()
    {
        if not .initialized
        {
            return
        }

        .initialized = false

        // Work a test started may still be running, and it reports its end by posting to this
        // application through the window that started it. It ends here, and its report is
        // delivered, while that window and the application are alive: run later, it would post
        // into the freed application of a host that no longer exists.
        Swag.drainWork()
        .pump()
        .app.renderer.setCurrentContext(.surface.rc)

        // A tip hangs off the surface window rather than the root view, so destroying the tree
        // would leave it behind. The host built the surface, so the host takes it down; a test
        // that showed a tip therefore needs no teardown of its own.
        .app.toolTip.hide()
        .app.unregisterSurface(ref .surface)

        // Dialogs and popups own additional contexts. Close them while the renderer and
        // main drawable are still alive, even when a layout-only test never showed them.
        for surface in .app.surfaces
        {
            surface.destroy()
        }

        // Applications replace the standalone root with their own view, and floating controls
        // can be siblings of that view. Retire every hosted child before releasing the renderer.
        // The embedded surface window must enter teardown too: caption buttons must not lay
        // out a view already destroyed by an earlier child event. Its native destroy handler
        // cannot run here because the host, rather than the application heap, owns the surface.
        discard .surfaceWnd.beginDestruction()
        for child in .surfaceWnd.children
        {
            child.destroy()
        }

        if not .root.isPendingDestroy
        {
            .root.destroy()
        }

        .pump()
        .app.releaseRenderResources()
        .surface.destroyRendering()
    }

    // Makes `app` borrow the renderer, theme, and style of this host.
    //
    // The code under test may read its own module-global Application (theme, renderer,
    // options) while events flow through the host; both applications then share the host's
    // CPU renderer, theme, and style instead of rebuilding resources.
    mtd bindApplication(app: *Application)
        where app.renderer keeps .app.renderer
        where app.style keeps .app.style.refr
        where app.theme keeps .theme
    {
        app.setRenderer(.app.renderer)
        app.theme = .theme

        app.style.share(ref .app.style)
    }

    // Says why the dialog on `surface` must not wait any longer, or nothing.
    //
    // A dialog ends only on an answer, and a test host has no reader to give one: unless the test
    // armed the auto UI driver or hooks the frames of the application itself, a dialog the code
    // under test opens would spin until the run times out. The host refuses it after a frame or
    // two instead, with its title and its message; the trace of the panic leads to the test.
    internal mtd refuseUnansweredDialog(surface: *Surface)->String
        where .modalWaitedOn keeps surface
    {
        var result: #returntype
        let view = surface.view()
        if not (view is Dialog)
        {
            .modalWaitedOn = null
            return result
        }

        // The driver hooks the frames too: a hook beyond its own is the test answering by hand.
        let ownHooks = .autoHookInstalled ? 1_u64 : 0
        if .autoArmed or .app.sigFrame.count() > ownHooks
        {
            .modalWaitedOn = null
            return result
        }

        if .modalWaitedOn != surface
        {
            .modalWaitedOn = surface
            .modalWaited   = 0
        }

        // One frame lays the box out; the second one it still stands, nobody is coming.
        .modalWaited += 1
        if .modalWaited < 2
        {
            return result
        }

        .modalWaitedOn = null
        let dialog = assume cast(*Dialog, view)
        result = "a dialog opened with nothing to answer it; arm clickModalButtonWhenShown or a sibling first"
        if not dialog.title.text.isEmpty()
        {
            result += Format.toString(". Title: '%'", dialog.title.text)
        }

        // The words of the box are its labels: the message, and the detail under it.
        func addWords(wnd: *Wnd, result: *String)
        {
            let label = catch cast(maybe *Label, wnd) orelse null
            if label and label.text().count != 0
            {
                deref result += Format.toString(". Message: '%'", label.text())
            }

            for child in wnd.children
            {
                addWords(child, result)
            }
        }

        addWords(view, ref result)
        return result
    }

    private mtd installAutoHook()
    {
        if .autoHookInstalled
        {
            return
        }

        .autoHookInstalled = true

        .app.sigFrame += func|host = me|(app) { host.driveAutoStages(app) }
    }

    private mtd runAutoStage(stage: *AutoStage)->bool
    {
        switch stage.kind
        {
        case .PopupSubMenu: return .openPopupSubMenu(stage.label.toString())
        case .PopupItem:    return .clickPopupMenuItem(stage.button)
        case .OptionRow:    return .activateOptionRow(stage.label.toString(), stage.step)
        case .ModalButton:  break
        }

        if not stage.file.isEmpty()
        {
            if not .setModalFileSelection(stage.folder.toString(), stage.file.toString())
            {
                return false
            }
        }

        for ref edit in stage.edits
        {
            if not .setModalEditText(edit.label.toString(), edit.text.toString())
            {
                return false
            }
        }

        return .clickModalButton(stage.button)
    }

    internal mtd driveAutoStages(app: *Application)
    {
        if not .autoArmed
        {
            return
        }

        // A stage waiting behind a task is not late: only idle frames count against it.
        if app.workInFlight == 0
        {
            .autoFrames += 1
        }

        let stage = .autoStages.storage() + .autoStage
        if stage.kind == .ModalButton
        {
            func collectButtons(wnd: *Wnd, ids: *Array!{String})
            {
                if not wnd.isVisible()
                {
                    return
                }

                if wnd is PushButton and wnd.id
                {
                    let id = String.from(wnd.id)
                    if not ids.contains(id)
                    {
                        ids.add(id)
                    }
                }

                for child in wnd.children
                {
                    collectButtons(child, ids)
                }
            }

            for surface in app.modalSurfaces
            {
                .autoSawModal = true
                let view = surface.view()
                .autoSawButton = .autoSawButton or view.childById(stage.button) != null
                collectButtons(view, ref .autoButtonIds)
            }
        }

        // Advance before the action: clicking one modal can synchronously open another from its
        // validator, and the nested modal loop must see the next staged action. Roll back when
        // the click was rejected without advancing a nested stage.
        let stageIndex = .autoStage
        .autoStage += 1
        if .runAutoStage(stage)
        {
            .autoFrames    = 0
            .autoSawModal  = false
            .autoSawButton = false
            .autoButtonIds.clear()
            if .autoStage == .autoStages.count
            {
                .autoArmed   = false
                .autoHandled = true

                // A sheet stays open after a row like a reader would leave it, so the last staged
                // row closes it and hands control back to the code under test.
                if stage.kind == .OptionRow
                {
                    .capturedOptionSheet()?.close()
                }
            }
        }
        else
        {
            if .autoStage == stageIndex + 1
            {
                .autoStage = stageIndex
            }

            if .autoFrames <= .autoMaxFrames
            {
                return
            }

            if stage.kind == .ModalButton
            {
                if not .autoSawModal
                {
                    .autoFailure = Format.toString("modal did not appear while waiting for button '%'", stage.button)
                }
                else if .autoSawButton
                {
                    .autoFailure = Format.toString("modal preparation did not complete for button '%'", stage.button)
                }
                else
                {
                    .autoFailure = Format.toString("modal appeared without button '%'; observed button identifiers:", stage.button)
                    if .autoButtonIds.isEmpty()
                    {
                        .autoFailure += " none"
                    }

                    for id in .autoButtonIds
                    {
                        .autoFailure += Format.toString(" '%'", id)
                    }
                }
            }
            else
            {
                .autoFailure = "popup action did not complete before the frame limit"
            }

            if not app.modalSurfaces.isEmpty()
            {
                if app.modalSurfaces.back().view() is Dialog as dlg
                {
                    .autoFailure += Format.toString("; modal title: '%'", dlg.title.text)
                    if dlg is MessageDlg as message
                    {
                        .autoFailure += Format.toString("; message: '%'", message.label.text())
                        if message.detailLabel
                        {
                            .autoFailure += Format.toString("; detail: '%'", message.detailLabel.text())
                        }
                    }
                }
            }

            Console.println("headless UI stage ", .autoStage + 1, ": ", .autoFailure)

            // Unblock the pumping loop; the retained explanation also lets a test inspect failure.
            // The loop to end is the one actually open, which is not always the one the stage
            // waited for: a stage that expects a menu where the code now opens a sheet must fail
            // the test, not keep the sheet running forever.
            .autoArmed = false
            let sheet = .capturedOptionSheet()
            if sheet
            {
                sheet.close()
            }
            else if stage.kind == .ModalButton
            {
                app.exitModal(Dialog.BtnCancel)
            }
            else
            {
                discard .dismissPopupMenu()
            }
        }
    }

    private mtd armAutoDriver(maxFrames: u32)
    {
        .installAutoHook()
        .autoStages.clear()
        .autoStage     = 0
        .autoMaxFrames = maxFrames
        .autoFrames    = 0
        .autoHandled   = false
        .autoArmed     = true
        .autoFailure.clear()
        .autoSawModal  = false
        .autoSawButton = false
        .autoButtonIds.clear()
    }

    private mtd addAutoStage(kind: AutoStageKind, button: maybe WndId = null, folder: maybe string = null, file: maybe string = null, label: maybe string = null)->*AutoStage
    {
        let stage = cast(*AutoStage, .autoStages.emplaceInitAddress())
        stage.kind   = kind
        stage.button = button orelse ""
        stage.folder = folder
        stage.file   = file
        stage.label  = label
        return stage
    }

    // Arms the auto UI driver to click `button` in a modal surface as soon as it exists.
    //
    // Modal loops emit [[Gui.Application.sigFrame]] every frame, so this drives dialogs opened
    // by the code under test without any test-side closure. If the expected UI never shows up
    // within `maxFrames` frames, the pending loop is cancelled, `autoHandled` stays false, and
    // `autoFailure` says what was missing.
    mtd clickModalButtonWhenShown(button: WndId, maxFrames: u32 = 60)
        where .autoStages keeps button
        where ends .app
        where ends .autoButtonIds
        where ends .autoStages
    {
        .armAutoDriver(maxFrames)
        discard .addAutoStage(.ModalButton, button)
    }

    // Arms the auto UI driver to fill a modal file browser with `fileName`, then click `button`.
    //
    // The folder part of `fileName` is browsed to first and must exist; the name part is typed
    // into the name editor.
    mtd acceptModalFileDialog(fileName: string, button: WndId = Dialog.BtnOk, maxFrames: u32 = 60)
        where .autoStages keeps button
        where ends .app
        where ends .autoButtonIds
        where ends .autoStages
    {
        .armAutoDriver(maxFrames)
        let stage = .addAutoStage(.ModalButton, button)
        stage.folder = Path.directoryName(fileName) orelse ""
        stage.file   = Path.fileName(fileName) orelse fileName
    }

    // Arms the auto UI driver to click item `id` of the captured popup menu as soon as it exists.
    //
    // This is how a test answers a context menu opened by a right-click.
    mtd clickPopupMenuItemWhenShown(id: WndId, maxFrames: u32 = 60)
        where .autoStages keeps id
        where ends .app
        where ends .autoButtonIds
        where ends .autoStages
    {
        .armAutoDriver(maxFrames)
        discard .addAutoStage(.PopupItem, id)
    }

    // Arms the auto UI driver to open the submenu labelled `label` of the captured popup menu as soon as it exists.
    mtd openPopupSubMenuWhenShown(label: string, maxFrames: u32 = 60)
        where ends .app
        where ends .autoButtonIds
        where ends .autoStages
    {
        .armAutoDriver(maxFrames)
        discard .addAutoStage(.PopupSubMenu, label: label)
    }

    // Arms the auto UI driver to activate the row worded `label` of the option sheet as soon as it is shown.
    //
    // A row that is not on the page on screen is looked for on the outer pages, going back to them.
    //
    // `step` is the direction of a stepper row. Chain more rows with
    // [[Gui.Testing.HeadlessHost.thenActivateOptionRow]]; the sheet closes after the last one.
    mtd activateOptionRowWhenShown(label: string, step: s32 = 0, maxFrames: u32 = 60)
        where ends .app
        where ends .autoButtonIds
        where ends .autoStages
    {
        .armAutoDriver(maxFrames)
        let stage = .addAutoStage(.OptionRow, label: label)
        stage.step = step
    }

    // Appends a step that activates the row worded `label` of the option sheet, such as a row of the page the previous step opened.
    mtd thenActivateOptionRow(label: string, step: s32 = 0)
        where ends .autoStages
    {
        Swag.require(.autoArmed)
        let stage = .addAutoStage(.OptionRow, label: label)
        stage.step = step
    }

    // Appends a step that clicks `button` in the next modal once the previous step succeeded.
    //
    // A nested overwrite confirmation after accepting a file dialog is the typical case.
    mtd thenClickModalButton(button: WndId)
        where .autoStages keeps button
        where ends .autoStages
    {
        Swag.require(.autoArmed)
        discard .addAutoStage(.ModalButton, button)
    }

    // Fills a later modal file browser with `fileName`, then clicks `button`.
    //
    // The folder part of `fileName` is browsed to first and must exist; the name part is typed into the name editor.
    mtd thenAcceptModalFileDialog(fileName: string, button: WndId = Dialog.BtnOk)
        where .autoStages keeps button
        where ends .autoStages
    {
        Swag.require(.autoArmed)
        let stage = .addAutoStage(.ModalButton, button)
        stage.folder = Path.directoryName(fileName) orelse ""
        stage.file   = Path.fileName(fileName) orelse fileName
    }

    // Appends a step that clicks item `id` of the captured popup menu, such as an item of the submenu the previous step opened.
    mtd thenClickPopupMenuItem(id: WndId)
        where .autoStages keeps id
        where ends .autoStages
    {
        Swag.require(.autoArmed)
        discard .addAutoStage(.PopupItem, id)
    }

    // Appends a step that opens the submenu labelled `label` of the captured popup menu.
    mtd thenOpenPopupSubMenu(label: string)
        where ends .autoStages
    {
        Swag.require(.autoArmed)
        discard .addAutoStage(.PopupSubMenu, label: label)
    }

    // Fills the edit box labelled `label` with `text` before the last armed stage clicks its button.
    //
    // Call it once per edit box to fill.
    mtd withModalEdit(label, text: string)
        where ends .autoStages
    {
        Swag.require(.autoArmed and not .autoStages.isEmpty())
        let stage = .autoStages.storage() + .autoStages.count - 1
        let edit  = cast(*AutoEdit, stage.edits.emplaceInitAddress())
        edit.label = label
        edit.text  = text
    }

    // Marks the host closed and queues destruction of its root window.
    mtd close()
    {
        .closed = true
        .root.destroy()
    }

    // Records command count and the most recent identifier at the root event boundary.
    mtd recordCommands()
    {
        .root.hookOnEvent = func|host = me|(_, evt)
        {
            switch evt
            {
            case CommandEvent as cmd:
                host.commandCount       += 1
                host.lastCommandStorage = cmd.id
                host.lastCommand        = host.lastCommandStorage.toString()
                cmd.accepted            = true
                return true
            }

            return false
        }
    }

    // Records commands and closes the host when `cmdId` reaches the root.
    mtd closeOnCommand(cmdId: WndId)
        where .root.hookOnEvent keeps cmdId
    {
        .root.hookOnEvent = func|host = me, cmdId|(_, evt)
        {
            switch evt
            {
            case CommandEvent as cmd:
                host.commandCount       += 1
                host.lastCommandStorage = cmd.id
                host.lastCommand        = host.lastCommandStorage.toString()
                if cmd.id == cmdId
                {
                    cmd.accepted = true
                    host.close()
                    return true
                }
            }

            return false
        }
    }

    // Returns the deepest visible window at a screen position, including surface borders.
    mtd wndAt(pt: Math.Point)->maybe *Wnd
    {
        let surface = .app.surfaceAt(pt.x, pt.y)
        if surface
        {
            var surfacePt = pt
            surface.screenToSurface(ref surfacePt)
            if not surface.isMaximized and surface.wnd.hitTestBorders(surfacePt) != SizingBorder.None
            {
                return surface.wnd
            }

            return surface.wnd.windowAt(surfacePt.x, surfacePt.y, true)
        }

        // The host keeps its surface off the application's list, so nothing above answers for it.
        // An application parents its main window to the surface window itself, the way
        // `SurfaceWnd.create` parents the view it is given, so that tree lives outside `root`:
        // search the surface window first, and let `root` answer for a tree the test built there.
        var hostedPoint = pt
        .surface.screenToSurface(ref hostedPoint)
        let hosted = .surfaceWnd.windowAt(hostedPoint.x, hostedPoint.y, true)
        if hosted and hosted != cast(*Wnd, ref .surfaceWnd)
        {
            return hosted
        }

        return .root.windowAt(hostedPoint.x, hostedPoint.y, true)
    }

    // Drains posted events, destruction, deferred layout, and object deletion.
    //
    // Inside a modal loop it destroys and deletes nothing, as [[Gui.Application.runFrame]] does.
    mtd pump()
    {
        .app.renderer.setCurrentContext(.surface.rc)
        .pumpPostedEvents()
        if .app.isInModalLoop()
        {
            .root.flushLayout()
            return
        }

        .pumpDestroyEvents()
        .app.renderer.setCurrentContext(.surface.rc)
        .root.flushLayout()
        .deleteQueuedObjects()
    }

    // Sends and drains exactly `count` application frames.
    mtd runFrames(count: u32)
    {
        for _ in count
        {
            .app.animator.advance(1.0 / 60.0)
            .app.sendFrameEvents()
            .pump()
        }
    }

    // Advances the finite-animation clock by an exact interval and drains resulting work.
    mtd advanceAnimations(deltaSeconds: f32)
    {
        Swag.require(deltaSeconds >= 0)
        .app.animator.advance(deltaSeconds)
        .pump()
    }

    // Completes every finite track at its endpoint and drains resulting work.
    mtd finishAnimations()
    {
        .app.animator.finishAll()
        .pump()
    }

    // Selects deterministic full or reduced motion for this host.
    mtd setReducedMotion(reduced: bool)
    {
        .app.setMotionPreference(reduced ? .Reduced : .Full)
    }

    // Paints the requested window, or the host root when `wnd` is null.
    //
    // Drains queued work first and checks the surface for paint failures. Use
    // [[Gui.Testing.HeadlessHost.render]] when the test needs to inspect the pixels.
    mtd paint(wnd: maybe *Wnd = null)
    {
        .pump()
        .surface.invalidate()
        .surface.paintWnd(wnd orelse ref .root)
        Swag.require(.surface.renderFailure.isEmpty(), .surface.renderFailure.toString())
    }

    // Paints the complete hosted tree and returns owned BGRA pixels.
    //
    // Pending events are drained first so layout and widget state match the image. The returned
    // image has the requested host dimensions; callers own it and may compare, encode, or inspect it.
    mtd render()->Pixel.Image => .render(ref .root)

    // Paints one window of the host instead of the root view it created.
    //
    // A window installed through [[Gui.Surface.setView]] replaces that root, so an application
    // whose main window owns the surface renders itself through this.
    mtd render(wnd: *Wnd)->Pixel.Image
    {
        .paint(wnd)
        return .app.renderer.readRenderTarget(ref .surface.rt, 0, 0, .surface.rc.width, .surface.rc.height)
    }

    // Completes animations and returns owned BGRA pixels of the settled tree.
    //
    // `wnd` defaults to the host root. This combines [[Gui.Testing.HeadlessHost.settleAnimations]]
    // and image capture without repainting an unchanged final frame. Use
    // [[Gui.Testing.HeadlessHost.render]] when the repaint itself is under test.
    mtd renderSettled(wnd: maybe *Wnd = null)->Pixel.Image
    {
        .settleAnimations(wnd)
        Swag.require(.surface.renderFailure.isEmpty(), .surface.renderFailure.toString())
        return .app.renderer.readRenderTarget(ref .surface.rt, 0, 0, .surface.rc.width, .surface.rc.height)
    }

    // Paints another surface of the host's application — a dialog opened over the host — as the eye sees it.
    //
    // Finite animations are completed first, so the picture is the settled state of the box.
    //
    // The image is the whole surface: the box, its outline and the shadow it casts into its
    // margin, laid over the ground of the window it stands above, so a floating sheet is judged
    // on what it floats over rather than on transparency.
    mtd renderSurface(surface: *Surface)->Pixel.Image
    {
        .finishAnimations()
        surface.invalidate()
        surface.paint()

        // A first paint can start a track of its own.
        if .app.animator.activeCount() != 0
        {
            .finishAnimations()
            surface.invalidate()
            surface.paint()
        }

        Swag.require(surface.renderFailure.isEmpty(), surface.renderFailure.toString())
        let target = .app.renderer.readRenderTarget(ref surface.rt, 0, 0, surface.rc.width, surface.rc.height)

        // A surface leaves its pixels premultiplied, the way the compositor reads them: read
        // as straight, every antialiased pixel of its rounded edge would be darkened twice.
        let rendered = Pixel.Image.create(target.width, target.height, target.pixelFormat, target.pixels.toSlice(), .Premultiplied)

        var result = Pixel.Image.create(rendered.width, rendered.height, rendered.pixelFormat)
        result.fill(.theme.colors.wnd_Bk)
        result.mix(rendered, 0, 0, .SourceOver)
        return result
    }

    // Primes paint-requested tracks, completes all finite animations, and repaints final state.
    //
    // `wnd` defaults to the root. `steps` remains for source compatibility and is ignored because
    // [[Gui.Animator.finishAll]] supplies an exact endpoint instead of paint-count settling.
    mtd settleAnimations(wnd: maybe *Wnd = null, steps: u32 = 16)
    {
        discard steps
        let target = wnd orelse ref .root
        .pump()
        .surface.invalidate()
        .surface.paintWnd(target)
        let animated = .app.animator.activeCount() != 0
        .app.animator.finishAll()
        .pump()
        if animated or .surface.isDirty
        {
            .surface.invalidate()
            .surface.paintWnd(target)
        }
    }

    // Fires one active timer immediately and drains resulting queues.
    mtd fireTimer(timer: maybe *Timer)
        where ends .app
    {
        .tickTimer(timer)
        .pump()
    }

    // Fires one active timer immediately without draining posted events.
    //
    // The timer queues are applied, but an event the tick posted, such as the completion of a
    // task it submitted, waits for the next [[Gui.Testing.HeadlessHost.pump]]. A test uses it to
    // observe the state between a tick and a worker it started, however fast that worker runs.
    mtd tickTimer(timer: maybe *Timer)
        where ends .app
    {
        // A preceding callback may have destroyed this timer's target and flushed the timer
        // before a test reaches it in a snapshot. Establish ownership without dereferencing the
        // possibly stale pointer, just as Application.removeTimer does.
        if not timer or not .app.ownsTimer(timer)
        {
            return
        }

        if timer.isPendingRemoval
        {
            return
        }

        var evt = TimerEvent{}
        evt.timer = timer
        timer.target.sendEvent(ref evt)

        .pumpTimerQueues()
    }

    // Fires every currently registered timer once.
    mtd fireTimers()
        where ends .app
    {
        let timers = .app.timers
        for timer in timers
        {
            .fireTimer(timer)
        }
    }

    // Sets whether `key` reads as pressed in the simulated keyboard state.
    mtd setKeyState(key: Input.Key, pressed: bool)
    {
        .app.keyboard.setCurrentKeyState(key, pressed)
        .app.updateAccessKeyVisibility(key, pressed)
    }

    // Presses or releases the keys behind `modifiers` in the simulated keyboard state.
    mtd setModifierKeys(modifiers: Input.KeyModifiers, pressed: bool)
    {
        if modifiers & .Shift
        {
            .setKeyState(.Shift, pressed)
            .setKeyState(.LShift, pressed)
        }

        if modifiers & .Control
        {
            .setKeyState(.Control, pressed)
            .setKeyState(.LControl, pressed)
        }

        if modifiers & .Alt
        {
            .setKeyState(.MenuCtrl, pressed)
            .setKeyState(.LMenu, pressed)
        }
    }

    // Moves the simulated pointer and emits enter, leave, and move events.
    mtd moveMouse(pt: Math.Point, modifiers: Input.KeyModifiers = None)
    {
        .app.mouse.setPositions(.app.mouse.currentState.position, pt)

        let target = .mouseTargetAt(pt)

        if target != .app.mouseEnterWnd
        {
            if target
            {
                .sendMouseEvent(target, .Enter, pt, Input.MouseButton.Left, modifiers)
            }

            if .app.mouseEnterWnd
            {
                .sendMouseEvent(.app.mouseEnterWnd, .Leave, pt, Input.MouseButton.Left, modifiers)
            }

            .app.mouseEnterWnd = target
        }

        if target
        {
            .sendMouseEvent(target, .Move, pt, Input.MouseButton.Left, modifiers)
        }

        .mousePos = pt
    }

    // Presses a simulated mouse button at a screen position.
    mtd mouseDown(pt: Math.Point, button: Input.MouseButton = Left, modifiers: Input.KeyModifiers = None)
    {
        .moveMouse(pt, modifiers)

        .app.mouse.setCurrentButtonState(button, true)
        let target = .mouseTargetAt(pt)
        if target
        {
            .sendMouseEvent(target, .Pressed, pt, button, modifiers)
        }
    }

    // Releases a simulated mouse button at a screen position.
    mtd mouseUp(pt: Math.Point, button: Input.MouseButton = Left, modifiers: Input.KeyModifiers = None)
    {
        .app.mouse.setCurrentButtonState(button, false)
        let target = .mouseTargetAt(pt)
        if target
        {
            .sendMouseEvent(target, .Released, pt, button, modifiers)
        }

        .pump()
    }

    // Performs one complete simulated mouse click at a screen position.
    mtd click(pt: Math.Point, button: Input.MouseButton = Left, modifiers: Input.KeyModifiers = None)
    {
        .mouseDown(pt, button, modifiers)
        .mouseUp(pt, button, modifiers)
    }

    // Clicks the center of a window.
    mtd clickWnd(wnd: *Wnd, button: Input.MouseButton = Left, modifiers: Input.KeyModifiers = None)
    {
        Swag.require(wnd != null)

        var pt = wnd.surfaceRect().center()
        wnd.surface!.surfaceToScreen(ref pt)
        .click(pt, button, modifiers)
    }

    // Activates a visible modal button by identifier and reports whether it was found.
    mtd clickModalButton(id: WndId)->bool
    {
        if .app.modalSurfaces.isEmpty()
        {
            return false
        }

        var wnd: maybe *Wnd
        for surface in .app.modalSurfaces.reversed()
        {
            let view = surface.view()
            wnd = view.childById(id)
            if wnd
            {
                break
            }
        }

        if not wnd
        {
            return false
        }

        .clickWnd(wnd)
        return .app.endModal
    }

    // Selects an item in a combo box on the top modal surface.
    mtd setModalComboSelection(id: WndId, index: u32)->bool
    {
        if .app.modalSurfaces.isEmpty()
        {
            return false
        }

        let view = .app.modalSurfaces.back().view()
        if view.childById(id) is ComboBox as combo
        {
            if index < combo.items.count
            {
                combo.setSelectedIndex(index)
                return true
            }
        }

        return false
    }

    // Returns the first edit box under `wnd` labelled `label`, or `null`.
    //
    // The label is the one an [[Gui.EditCtrl]] carries, or the one a [[Gui.FormLayoutCtrl]] row
    // sets above or beside its field — the way every form of a dialog names its fields.
    mtd findEditByLabel(wnd: *Wnd, label: string)->maybe *EditBox
    {
        if wnd is EditCtrl as ctrl
        {
            if ctrl.label != null and ctrl.label.name.text == label
            {
                return ctrl.edit
            }
        }

        if wnd is FormLayoutCtrl as form
        {
            for row in form.rows where row.label.name.text == label
            {
                if row.field is EditBox as edit
                {
                    return edit
                }
            }
        }

        for child in wnd.children
        {
            let edit = .findEditByLabel(child, label)
            if edit
            {
                return edit
            }
        }

        return null
    }

    // Types `text` into the edit box labelled `label` of the topmost modal, and reports whether it was found.
    mtd setModalEditText(label: string, text: string)->bool
    {
        if .app.modalSurfaces.isEmpty()
        {
            return false
        }

        let edit = .findEditByLabel(.app.modalSurfaces.back().wnd.view, label)
        if not edit
        {
            return false
        }

        edit.setText(text)
        .pump()
        return true
    }

    // Returns the first [[Gui.FileBrowserCtrl]] under `wnd`, or `null`.
    mtd findFileBrowserCtrl(wnd: *Wnd)->maybe *FileBrowserCtrl
    {
        if wnd is FileBrowserCtrl as ctrl
        {
            return ctrl
        }

        for child in wnd.children
        {
            let ctrl = .findFileBrowserCtrl(child)
            if ctrl
            {
                return ctrl
            }
        }

        return null
    }

    // Browses the file browser of a modal to `folder` and types `fileName`, and reports whether it could.
    //
    // An empty `folder` keeps the folder the browser shows; a folder that does not exist fails.
    mtd setModalFileSelection(folder: string, fileName: string)->bool
    {
        if .app.modalSurfaces.isEmpty()
        {
            return false
        }

        var browser: maybe *FileBrowserCtrl
        for surface in .app.modalSurfaces
        {
            let view = surface.view()
            browser = .findFileBrowserCtrl(view)
            if browser
            {
                break
            }
        }

        if not browser or browser.editFile == null
        {
            return false
        }

        if folder.count
        {
            if not Directory.exists(folder)
            {
                return false
            }

            browser.setCurrentFolder(folder)
        }

        browser.editFile.setText(fileName)
        .pump()
        return true
    }

    // Returns the popup menu holding the pointer capture, or `null` when none does.
    mtd capturedPopupMenu()->maybe *MenuCtrl
    {
        let menu = catch cast(maybe *MenuCtrl, .app.mouseCaptureWnd) orelse null
        if not menu
        {
            return null
        }

        if menu.bar
        {
            return null
        }

        return menu
    }

    // Returns the option sheet holding the pointer capture, or `null` when none does.
    //
    // Drive it through [[Gui.OptionSheet.View.activateRow]], [[Gui.OptionSheet.View.back]] and
    // [[Gui.OptionSheet.View.close]], or with the keys and the pointer of this host.
    mtd capturedOptionSheet()->maybe *OptionSheet.View => catch cast(maybe *OptionSheet.View, .app.mouseCaptureWnd) orelse null

    // Activates the row worded `label` of the captured option sheet and reports whether it was found.
    //
    // The sheet first settles: a page still sliding arrives, and a choice still showing its check
    // moves on. `step` is the direction of a stepper row.
    mtd activateOptionRow(label: string, step: s32 = 0)->bool
        where ends .app
    {
        let sheet = .capturedOptionSheet()
        if not sheet
        {
            return false
        }

        if sheet.pendingTimer
        {
            .fireTimer(sheet.pendingTimer)
        }

        .finishAnimations()

        // A choice leaves the sheet on its page of choices: a row of an outer page is reached the way
        // a reader reaches it, by going back.
        while sheet.findRow(label) == Swag.U32.Max and sheet.levels.count > 1
        {
            sheet.back()
            .finishAnimations()
        }

        if not sheet.activateRow(label, step)
        {
            return false
        }

        .finishAnimations()
        return true
    }

    // Activates an item in the captured popup menu and reports whether it was found.
    mtd clickPopupMenuItem(id: WndId)->bool
    {
        let menu = .capturedPopupMenu()
        if not menu
        {
            return false
        }

        for itemIt in menu.items
        {
            let item = unwrap itemIt
            if item.id != id
            {
                continue
            }

            if item.hidden or item.separator or item.disabled
            {
                return false
            }

            let rect = menu.itemRect(item)
            var pt   = Math.Point{rect.x + rect.width * 0.5, rect.y + rect.height * 0.5}
            pt = menu.localToSurface(pt)
            menu.surface!.surfaceToScreen(ref pt)
            .click(pt)
            return true
        }

        return false
    }

    // Moves the simulated pointer to a captured popup item found by label.
    mtd moveToPopupMenuItem(label: string)->bool
    {
        let menu = .capturedPopupMenu()
        if not menu
        {
            return false
        }

        for itemIt in menu.items
        {
            let item = unwrap itemIt
            if item.name.text != label
            {
                continue
            }

            if item.hidden or item.separator or item.disabled
            {
                return false
            }

            let rect = menu.itemRect(item)
            var pt   = Math.Point{rect.x + rect.width * 0.5, rect.y + rect.height * 0.5}
            pt = menu.localToSurface(pt)
            menu.surface!.surfaceToScreen(ref pt)
            .moveMouse(pt)
            return true
        }

        return false
    }

    // Opens a captured popup submenu found by label.
    mtd openPopupSubMenu(label: string)->bool
        where ends .app
    {
        let menu = .capturedPopupMenu()
        if not menu
        {
            return false
        }

        if not .moveToPopupMenuItem(label)
        {
            return false
        }

        .pumpTimerQueues()
        let timer = menu.timer
        if timer
        {
            .fireTimer(timer)
        }

        let subMenu = .capturedPopupMenu()
        return subMenu and subMenu != menu
    }

    // Dismisses the captured popup menu, returning false when none is open.
    mtd dismissPopupMenu()->bool
    {
        let menu = .capturedPopupMenu()
        if not menu
        {
            return false
        }

        let rect = menu.surfaceRect()
        var pt   = Math.Point{rect.right() + 4, rect.bottom() + 4}
        menu.surface!.surfaceToScreen(ref pt)
        .click(pt)
        return true
    }

    // Performs one simulated double click at a screen position.
    mtd doubleClick(pt: Math.Point, button: Input.MouseButton = Left, modifiers: Input.KeyModifiers = None)
    {
        .moveMouse(pt, modifiers)

        let target = .mouseTargetAt(pt)
        if target
        {
            .sendMouseEvent(target, .DoubleClick, pt, button, modifiers)
        }

        .pump()
    }

    // Drags a simulated mouse button between two screen positions.
    mtd drag(fromPt, toPt: Math.Point, button: Input.MouseButton = Left, modifiers: Input.KeyModifiers = None)
    {
        .mouseDown(fromPt, button, modifiers)
        .moveMouse(toPt, modifiers)
        .mouseUp(toPt, button, modifiers)
    }

    // Moves a simulated drag carrying `files` over a screen position and returns the effect the window under it commits to.
    //
    // The gesture goes through the same routing a native drag does, so entering and leaving are
    // derived here too: calling this twice over two windows tells the first it was left.
    mtd dragFilesOver(pt: Math.Point, files: [..] const string, allowed = DropEffect.Copy, modifiers: Input.KeyModifiers = None)->DropEffect
        where ends .dragData
    {
        .dragData.clear()
        for f in files
        {
            .dragData.addFile(f)
        }

        return .app.dragUpdateTo(.mouseTargetAt(pt), pt, ref .dragData, allowed, modifiers)
    }

    // Releases a simulated drag carrying `files` on a screen position and returns the effect the window under it performed.
    mtd dropFiles(pt: Math.Point, files: [..] const string, allowed = DropEffect.Copy, modifiers: Input.KeyModifiers = None)->DropEffect
        where ends .dragData.files
    {
        .dragData.clear()
        for f in files
        {
            .dragData.addFile(f)
        }

        let effect = .app.dragDropTo(.mouseTargetAt(pt), pt, ref .dragData, allowed, modifiers)
        .pump()
        return effect
    }

    // Releases a simulated drag carrying `text` on a screen position.
    mtd dropText(pt: Math.Point, text: string, allowed = DropEffect.Copy, modifiers: Input.KeyModifiers = None)->DropEffect
    {
        .dragData.clear()
        .dragData.setText(text)
        let effect = .app.dragDropTo(.mouseTargetAt(pt), pt, ref .dragData, allowed, modifiers)
        .pump()
        return effect
    }

    // Releases a simulated drag carrying `files` on the centre of one window.
    //
    // The window is the target, rather than whatever a hit test finds there: this is the drop
    // counterpart of [[Gui.Testing.HeadlessHost.clickWnd]], for a test that names the control it is
    // aiming at. The event still bubbles from there, so a window that declines hands it to its
    // parent exactly as a real drop does.
    mtd dropFilesOnWnd(wnd: *Wnd, files: [..] const string, allowed = DropEffect.Copy, modifiers: Input.KeyModifiers = None)->DropEffect
        where ends .dragData.files
    {
        Swag.require(wnd != null)

        .dragData.clear()
        for f in files
        {
            .dragData.addFile(f)
        }

        var pt = wnd.surfaceRect().center()
        wnd.surface!.surfaceToScreen(ref pt)
        let effect = .app.dragDropTo(wnd, pt, ref .dragData, allowed, modifiers)
        .pump()
        return effect
    }

    // Ends a simulated drag without dropping, the way the user pressing escape does.
    mtd cancelDrag()
    {
        .app.dragLeave(ref .dragData)
        .dragData.clear()
        .pump()
    }

    // Sends one simulated mouse-wheel event at a screen position.
    mtd mouseWheel(pt: Math.Point, delta: s32, modifiers: Input.KeyModifiers = None)
    {
        .moveMouse(pt, modifiers)

        let target = .mouseTargetAt(pt)
        if not target
        {
            return
        }

        .setModifierKeys(modifiers, true)
        defer me.setModifierKeys(modifiers, false)
        var evt = MouseEvent{kind: .Wheel}
        evt.button     = Input.MouseButton.Left
        evt.surfacePos = target.screenToSurface(pt)
        evt.delta.y    = delta
        evt.modifiers  = modifiers
        target.sendEvent(ref evt)
        .pump()
    }

    // Places the keyboard focus on `wnd` directly, without the focus events and checks of [[Gui.Wnd.setFocus]].
    mtd focus(wnd: *Wnd)
        where .app keeps wnd
    {
        .app.updateKeyboardFocus(wnd, .app.focusVisible)
    }

    // Sends one complete simulated key press to the focused window.
    mtd keyPress(key: Input.Key, modifiers: Input.KeyModifiers = None)
    {
        // The run loop seeds the focus on the first key when nothing holds it, so a test that
        // types into a fresh tree behaves like a user typing into a fresh window.
        let target = .app.keyboardTarget(seed: true)
        if not target
        {
            return
        }

        .setModifierKeys(modifiers, true)
        .setKeyState(key, true)
        .app.updateAccessKeyVisibility(key, true)

        var evt = KeyEvent{kind: .Pressed}
        evt.key       = key
        evt.modifiers = modifiers
        target.sendEvent(ref evt)

        // A key nobody claimed goes exactly where the run loop sends it, so a test drives the
        // real shortcut and navigation policy instead of a copy of it.
        if not evt.accepted
        {
            .app.routeUnhandledKey(target, key, modifiers)
        }

        .setKeyState(key, false)
        .app.updateAccessKeyVisibility(key, false)
        evt.kind = .Released
        .app.keyboardTarget()?.sendEvent(ref evt)
        .setModifierKeys(modifiers, false)
        .pump()
    }

    // Sends one simulated shortcut key press with explicit modifiers.
    mtd shortcut(key: Input.Key, modifiers: Input.KeyModifiers)
    {
        .keyPress(key, modifiers)
    }

    // Sends one simulated character to the focused window.
    mtd sendRune(key: Input.Key, char: rune, modifiers: Input.KeyModifiers = None)
    {
        .setModifierKeys(modifiers, true)
        .setKeyState(key, true)

        .app.sendRuneEvent(key, char, modifiers)

        .setKeyState(key, false)
        .setModifierKeys(modifiers, false)
        .pump()
    }

    // Returns the window a pointer gesture at that screen position is delivered to.
    //
    // A capture wins over the position, and a disabled window under the pointer hands the
    // gesture to the nearest enabled ancestor, the way the application routes one.
    mtd mouseTargetAt(pt: Math.Point)->maybe *Wnd
    {
        if .app.mouseCaptureWnd
        {
            return .app.mouseCaptureWnd
        }

        // A viewer's drop overlay is disabled precisely so it never takes the pointer: walking
        // up to the enabled ancestor is what stops it from swallowing the gesture.
        let target = Application.skipDisabled(.wndAt(pt))
        if target
        {
            let frame = target.surface!.wnd
            if frame.captionPathAt(target.screenToSurface(pt), target)
            {
                return frame
            }
        }

        return target
    }

    // Sends one simulated mouse event of `kind` to `target`, at a physical screen position.
    mtd sendMouseEvent(target: *Wnd, kind: MouseEvent.Kind, pt: Math.Point, button: Input.MouseButton, modifiers: Input.KeyModifiers)
    {
        .setModifierKeys(modifiers, true)
        defer me.setModifierKeys(modifiers, false)

        // A press follows the same focus policy as the run loop.
        if kind == .Pressed
        {
            .app.focusPointerTarget(target)
        }

        // Like the runtime loop, positions travel in physical screen pixels and the
        // delta is delivered in the logical units of the target surface.
        let scale = target.deviceScale()
        var evt   = MouseEvent{kind: kind}
        evt.button     = button
        evt.surfacePos = target.screenToSurface(pt)
        evt.delta.x    = (pt.x - .mousePos.x) / scale
        evt.delta.y    = (pt.y - .mousePos.y) / scale
        evt.modifiers  = modifiers
        target.sendEvent(ref evt)
    }

    // Drains the application's posted event queue. Inside a modal loop, the events wait for the outer cycle to release them.
    mtd pumpPostedEvents()
    {
        // Other threads post while the test runs, exactly as they do beside the real event loop.
        .app.mutexPostedEvents.lock()
        let copy = .app.postedEvents
        .app.postedEvents.clear()
        .app.mutexPostedEvents.unlock()

        var needUpdateState = false
        for it in copy
        {
            let evt = assume cast (*Event, it)
            if it is InvalidateEvent
            {
                evt.target?.invalidate()
            }
            else
            {
                .app.sendEvent(it)
            }

            if it is CommandEvent
            {
                needUpdateState = true
            }

            if .app.isInModalLoop()
            {
                .app.toDelete.add({ptr: it.buffer, type: Swag.kindOf(it)})
            }
            else
            {
                Memory.delete(it.buffer, Swag.kindOf(it))
            }
        }

        if needUpdateState and not .root.isPendingDestroy
        {
            .root.updateCommandState()
        }
    }

    // Drains pending window-destruction events.
    mtd pumpDestroyEvents()
        where ends .app
    {
        let copy = .app.postDestroy
        .app.postDestroy.clear()

        for wnd in copy
        {
            .app.destroyWnd(wnd)
        }
    }

    // Releases the timers that were removed. Inside a modal loop, they wait for the outer cycle.
    mtd pumpTimerQueues()
        where ends .app
    {
        if not .app.isInModalLoop()
        {
            .app.releaseTimers()
        }
    }

    // Releases objects queued for deferred deletion.
    mtd deleteQueuedObjects()
    {
        .app.releaseTimers()
        for item in .app.toDelete
        {
            Memory.delete(item.ptr, item.type)
        }

        .app.toDelete.clear()
        .app.releaseThemes()
    }
}
