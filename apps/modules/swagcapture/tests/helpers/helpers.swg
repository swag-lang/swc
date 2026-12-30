#global internal

using Swag, Core, Gui, Pixel

func testAddMonitorAt(main: *MainWnd, rect: Math.Rectangle)
{
    main.monitors.add({bounds: rect, workArea: rect, scaleFactor: 1, physicalBounds: rect, physicalWorkArea: rect})
}

// Returns the choice of waits a menu row holds, alone or after the cursor toggle.
func testDelayChoice(row: *Wnd)->*ComboBox
{
    if row is ComboBox as choice
    {
        return choice
    }

    return assume cast(*ComboBox, row.children[row.children.count - 1])
}

// Returns the centre of the value `index` of a choice shown side by side, in surface coordinates.
func testSegmentCenter(choice: *ComboBox, index: u32)->Math.Point
{
    let bounds = choice.segmentBounds(index)
    Swag.require(not bounds.isEmpty(), "the choice must show its values side by side")
    return choice.localToSurface(bounds.center())
}

// Clicks the value `index` of a choice shown side by side.
func testClickSegment(host: *Testing.HeadlessHost, choice: *ComboBox, index: u32)
{
    var point = testSegmentCenter(choice, index)
    choice.surface!.surfaceToScreen(ref point)
    host.click(point)
}

// Returns the module's test root for test cases stored under cases/<type>.
func testSourceRoot(loc: Swag.SourceCodeLocation = #callerlocation)->String
{
    var directory = Path.directoryName(loc.fileName)
    while directory != null
    {
        if Path.fileName(directory) == "cases"
        {
            return unwrap Path.directoryName(directory)
        }

        directory = Path.directoryName(directory)
    }

    Swag.require(false, "test source is outside cases")
    return ""
}

// Shared headless application fixtures.
struct HeadlessFixture
{
    gui:           Gui.Testing.HeadlessHost
    late main:     *MainWnd
    late editView: *EditView
    late capture:  *Capture
}

impl HeadlessFixture
{
    mtd imagePoint(point: Math.Point)->Math.Point
    {
        let rect = .editView.getCaptureRect()
        return .editView.localToSurface(Math.Point{rect.x - .editView.scrollPos.x,
                                                   rect.y - .editView.scrollPos.y} + point * .editView.zoom)
    }

    mtd dragImage(start, end: Math.Point, modifiers: Input.KeyModifiers = None)
    {
        .gui.drag(.imagePoint(start), .imagePoint(end), modifiers: modifiers)
    }

    mtd clickImage(point: Math.Point, button: Input.MouseButton = Left, modifiers: Input.KeyModifiers = None)
    {
        .gui.click(.imagePoint(point), button, modifiers)
    }

    mtd doubleClickImage(point: Math.Point)
    {
        .gui.doubleClick(.imagePoint(point))
    }

    mtd setup(width = 900.0, height = 700.0, registerHeadlessCommands = false)
    {
        testUseScratchLibrary()
        g_CaptureWindow   = {}
        g_CaptureAnchored = false

        .gui.setup(width, height)
        .gui.bindApplication(ref g_App)

        // Same string wiring as `main`: the table, its embedded translations, and the resolver
        // the generated property rows go through. Registering again is a no-op.
        //
        // Both bundles get them. The host owns its own application, and that is the one a
        // language switch travels through; the module global gets them too, because the code
        // under test reads `g_App` directly.
        registerAppStrings(ref g_App.resources)
        registerAppStrings(ref .gui.app.resources)

        .main  = Wnd.create!{MainWnd}(ref .gui.root, Math.Rectangle{x: 0, y: 0, width: width, height: height})
        .main.recentWnd = null
        g_Main = .main
        let renderer = .gui.app.renderer
        .main.icons.setup(renderer, captureIcons())
        .main.appIcon.set(renderer.addImage(Image.create(512, 512, .RGBA8)))
        .main.mdlFavorite  = ref .main.mdlFormShape
        .main.mdlHighlight = ref .main.mdlFormShape
        .main.mdlPixSel    = ref .main.mdlFormShape
        .main.editWnd      = EditWnd.create(.main, .main)
        .main.editWnd.setPosition(Math.Rectangle{x: 0, y: 0, width: width, height: height})
        .main.editWnd.editView.setPosition(Math.Rectangle{x: 0, y: 0, width: width, height: height})

        let editWnd = .main.editWnd
        .editView = editWnd.editView
        let localCapture = Memory.new!{Capture}()
        localCapture.width, localCapture.widthOrg   = 400
        localCapture.height, localCapture.heightOrg = 300
        localCapture.backImg = Image.create(400, 300, .BGRA8)
        .editView.setCapture(localCapture)
        .capture = localCapture

        if registerHeadlessCommands
        {
            .registerHeadlessCommands()
        }
    }

    mtd registerHeadlessCommands()
    {
        testRegisterHeadlessCommands(.main)
        .main.appearanceButton = AppearanceButton.create(ref .gui.surface, "capture.appearance")
        .main.createLens()
    }

    // Waits for the picture Save as Image encodes and writes on a worker, then lands its outcome.
    mtd waitImageWrite()
    {
        if .main.imageWriteJob
        {
            .main.imageWriteJob.task.wait()
        }

        .gui.pump()
    }

    // Runs the interface until the recording export has landed: it composes the annotated frames.
    mtd waitMediaExport()
    {
        Threading.waitUntil("the recording export to land", func|fixture = me|()->bool
        {
            fixture.gui.pump()
            return not fixture.main.mediaExportJob
        })
    }

    // Exports `files` from `library` and runs the interface until the last one has landed.
    mtd exportLibraryFiles(library: *LibraryWnd, files: Array!{String}, folder: String)
    {
        library.beginExport(files, folder)
        Threading.waitUntil("the library export to land", func|fixture = me, library|()->bool
        {
            fixture.gui.pump()
            return not library.exporting
        })
    }

    mtd setupLibraryWnd()->*LibraryWnd
    {
        .main.libWnd      = Wnd.create!{LibraryWnd}(.main, {0, 0, 520, 420})
        .main.libWnd.main = .main
        .main.libWnd.registerActions()

        let scroll = Wnd.create!{ScrollWnd}(.main.libWnd, {0, 0, 520, 420})
        let view   = Wnd.create!{LibraryView}(scroll, {0, 0, 520, 420})
        view.libWnd      = .main.libWnd
        view.mainWnd     = .main
        view.scrollWnd   = scroll
        view.focusPolicy = .Tab
        view.wndFlags    |= .NoFocusRing
        scroll.setView(view)
        .main.libWnd.view = view
        return .main.libWnd
    }

    mtd shutdown()
    {
        discard g_CaptureSaves.flush()
        .gui.shutdown()
        g_Main = null

        // bindApplication lends the headless renderer and style to the global app.
        // Release those borrowed references before a native journey uses g_App.
        Swag.drop(ref g_App, 1)
        Swag.init(ref g_App, 1)
    }
}

// Establishes the library a fixture works against.
//
// Swag Capture resolves it from the documents folder, which the sandbox already answers inside
// itself, so nothing here has to redirect anything. What it does do is refuse to run when the
// sandbox is not armed: these tests exercise capture actions that write real files through
// `Library.newFileName`, and outside a sandbox those land in the user's own library.
func testUseScratchLibrary()
{
    Swag.require(Env.isSandboxed())
    g_Library.rootFolder.clear()
    g_Library.defaultFolder.clear()

    // Empty the library of the sandbox: what earlier tests saved there is not part of this one.
    let folder = Library.getDefaultFolder()
    Swag.require(Utf8.startsWith(folder.toString(), Env.sandboxRoot()), folder.toString())
    discard catch Directory.delete(folder.toString(), recurse: true)
    discard catch Library.init()

    g_Library.files.clear()
    g_Library.onDeleteFile.clear()
    g_Library.loaded = false
}

func testPrepareRecentLibrary(main: *MainWnd)
{
    // Each scenario owns the callbacks it registers. Drop previous closures before their
    // captured windows disappear, then restore a pristine library value.
    Swag.drop(ref g_Library, 1)
    Swag.init(ref g_Library, 1)

    expect Library.init()
    g_Library.loaded = true

    if main.recentWnd == null
    {
        main.recentWnd = RecentWnd.create(main, main)
    }
}

// Empties the recycle bin of the scratch library, which other tests fill, so a page that counts
// what it holds draws the same picture whatever ran before.
func testEmptyTrash()
{
    let files = catch Library.enumerateTrash()
    {
        return
    }
    for file in files
    {
        discard catch File.delete(file.fullName)
    }
}

func testMouse(kind: MouseEvent.Kind, button = Input.MouseButton.Left)->MouseEvent
{
    var evt = MouseEvent{kind: kind}
    evt.button = button
    return evt
}

func testAddShape(capture: *Capture, x: f32, y: f32, width: f32, height: f32, subKind = FormSubKind.None)->*FormShape
{
    with let form = Memory.new!{FormShape}()
    {
        .IForm.setup(capture)
        .IForm.setBaseForm(cast(s32, x), cast(s32, y), cast(s32, width), cast(s32, height))
        .subKind = subKind
    }

    capture.forms.add(form)
    return form
}

func testAddText(capture: *Capture, x: f32, y: f32, width: f32, height: f32)->*FormText
{
    with let form = Memory.new!{FormText}()
    {
        .IForm.setup(capture)
        .IForm.setBaseForm(cast(s32, x), cast(s32, y), cast(s32, width), cast(s32, height))
    }

    capture.forms.add(form)
    return form
}

func testAddCallout(capture: *Capture, x: f32, y: f32, width: f32, height: f32)->*FormCallout
{
    with let form = Memory.new!{FormCallout}()
    {
        .IForm.setup(capture)
        .IForm.setBaseForm(cast(s32, x), cast(s32, y), cast(s32, width), cast(s32, height))
        .tailX = x + width * 0.3
        .tailY = y + height + 30
    }

    capture.forms.add(form)
    return form
}

func testAddStep(capture: *Capture, x: f32, y: f32, width: f32, height: f32)->*FormStep
{
    with let form = Memory.new!{FormStep}()
    {
        .IForm.setup(capture)
        .IForm.setBaseForm(cast(s32, x), cast(s32, y), cast(s32, width), cast(s32, height))
    }

    capture.forms.add(form)
    return form
}

func testAddLine(capture: *Capture, xa: f32, ya: f32, xb: f32, yb: f32, subKind = FormSubKind.None)->*FormLine
{
    with let form = Memory.new!{FormLine}()
    {
        .IForm.setup(capture)
        .IForm.setBaseForm(cast(s32, xa), cast(s32, ya), cast(s32, xb - xa), cast(s32, yb - ya))
        .subKind = subKind
    }

    capture.forms.add(form)
    return form
}

func testAddArrow(capture: *Capture, xa: f32, ya: f32, xb: f32, yb: f32, subKind = FormSubKind.None)->*FormArrow
{
    with let form = Memory.new!{FormArrow}()
    {
        .IForm.setup(capture)
        .IForm.setBaseForm(cast(s32, xa), cast(s32, ya), cast(s32, xb - xa), cast(s32, yb - ya))
        .subKind = subKind
    }

    capture.forms.add(form)
    return form
}

func testAddPolygon(capture: *Capture, points: [..] Math.Vector2, subKind = FormSubKind.None)->*FormPolygon
{
    let form = Memory.new!{FormPolygon}()
    form.IForm.setup(capture)
    for pt in points
    {
        form.points.add(pt)
    }

    form.subKind = subKind
    capture.forms.add(form)
    return form
}

func testAddDraw(capture: *Capture, points: [..] Math.Vector2, subKind = FormSubKind.None)->*FormDraw
{
    let form = Memory.new!{FormDraw}()
    form.IForm.setup(capture)
    for pt in points
    {
        form.points.add(pt)
    }

    form.subKind = subKind
    capture.forms.add(form)
    return form
}

func testAddImage(capture: *Capture, x: f32, y: f32, width: f32, height: f32)->*FormImage
{
    with let form = Memory.new!{FormImage}()
    {
        .IForm.setup(capture)
        .IForm.setBaseForm(cast(s32, x), cast(s32, y), cast(s32, width), cast(s32, height))
    }

    capture.forms.add(form)
    return form
}

func testDeleteForm(itf: IForm)
{
    Memory.delete(itf.buffer, Swag.kindOf(itf))
}

func testTempCapturePath()->String => Gui.Testing.tempFilePath("capture-", CaptureFileExtension)

func testPrimeGizmo(form: IForm, z: f32 = 1)
{
    var painter: Painter
    painter.begin(layoutOnly: true)
    form.paintGizmo(ref painter, z, .Selected)
    painter.end()
}

func testPrimeCaptureGizmo(capture: *Capture)
{
    capture.gizmo.rect = Math.Rectangle{0, 0, capture.width, capture.height}

    var painter: Painter
    painter.begin(layoutOnly: true)
    capture.gizmo.paint(ref painter, false, Argb.White)
    painter.end()
}

func testRegisterHeadlessActions(main: *MainWnd)
{
    main.registerAction!{ActionGlobal}()
    main.registerAction!{ActionSelection}()
    main.registerAction!{ActionMoveSel}()
    main.registerAction!{ActionTimeline}()
    main.registerAction!{ActionAlign}()
    main.registerAction!{ActionGroup}()
    main.registerAction!{ActionUndo}()
    main.registerAction!{ActionZoom}()
    main.registerAction!{ActionPixSel}()
    main.registerAction!{ActionToolMode}()
    main.registerAction!{ActionImage}()
    main.registerAction!{ActionFlatten}()
    main.registerAction!{ActionQuickStyle}()
    main.registerAction!{ActionEdit}()
    main.registerAction!{ActionProperties}()
    main.registerAction!{ActionView}()
    main.registerAction!{ActionCaptureDelay}()
    main.registerAction!{ActionRecentSize}()
}

func testRegisterHeadlessShortcuts(main: *MainWnd)
{
    main.registerKeyShortcut(.Control, .A, ActionSelection.SelectAll)
    main.registerKeyShortcut(.None, .Escape, ActionSelection.DeSelectAll)
    main.registerKeyShortcut(.Control, .D, ActionCopyPaste.Duplicate)
    main.registerKeyShortcut(.CtrlShift, .I, ActionSelection.InvertSelection)
    main.registerKeyShortcut(.Control, .Space, ActionView.Lens)
    main.registerKeyShortcut(.CtrlShift, .H, ActionView.Recent)
    main.registerKeyShortcut(.None, .Delete, ActionSelection.DeleteSelection)
    main.registerKeyShortcut(.Control, .Z, ActionUndo.DoUndo)
    main.registerKeyShortcut(.Control, .Y, ActionUndo.DoRedo)
    main.registerKeyShortcut(.None, .Left, ActionMoveSel.Left1)
    main.registerKeyShortcut(.None, .Up, ActionMoveSel.Top1)
    main.registerKeyShortcut(.None, .Right, ActionMoveSel.Right1)
    main.registerKeyShortcut(.None, .Down, ActionMoveSel.Bottom1)
    main.registerKeyShortcut(.Shift, .Left, ActionMoveSel.Left)
    main.registerKeyShortcut(.Shift, .Up, ActionMoveSel.Top)
    main.registerKeyShortcut(.Shift, .Right, ActionMoveSel.Right)
    main.registerKeyShortcut(.Shift, .Down, ActionMoveSel.Bottom)
    main.registerKeyShortcut(.Control, .G, ActionGroup.Group)
    main.registerKeyShortcut(.CtrlShift, .G, ActionGroup.Ungroup)
    main.registerKeyShortcut(.None, .Home, ActionAlign.SendToFront)
    main.registerKeyShortcut(.None, .End, ActionAlign.SendToBack)
    main.registerKeyShortcut(.None, .PageUp, ActionAlign.MoveForward)
    main.registerKeyShortcut(.None, .PageDown, ActionAlign.MoveBackward)
    main.registerKeyShortcut(.Control, .Add, ActionZoom.ZoomIn)
    main.registerKeyShortcut(.Control, .Subtract, ActionZoom.ZoomOut)
    main.registerKeyShortcut(.Control, .NumPad0, ActionZoom.Zoom1)
}

func testRegisterHeadlessCommands(main: *MainWnd)
{
    testRegisterHeadlessActions(main)
    testRegisterHeadlessShortcuts(main)
}

func testRegisterIoActions(main: *MainWnd)
{
    main.registerAction!{ActionCopyPaste}()
    main.registerAction!{ActionFile}()
    main.registerAction!{ActionCapture}()
}

func testRegisterLocalEditorShortcuts(main: *MainWnd)
{
    testRegisterHeadlessCommands(main)
}

func testDate(day: u16)->Time.DateTime => {year: 2026, month: 1, day: day}

func testAddLibraryItem(view: *LibraryView, name: String, size: u64, day: u16, linked: string = "", linkedUpToDate = true, title: string = "")->*LibraryItem
{
    with let it = view.allItems.addNew()
    {
        .fi.fullName      = name
        .fi.size          = size
        .fi.lastWriteTime = testDate(day)
        .visible          = true
        .loaded           = true
        .width            = 100
        .height           = 100
        .rect             = Math.Rectangle{cast(f32, view.items.count) * 60, 0, 50, 50}
    }

    with let capture = Memory.new!{Capture}()
    {
        .linkedImage    = linked
        .linkedUpToDate = linkedUpToDate
        .title          = title
    }

    it.capture = capture

    // The page follows its items as a refill would leave it: no longer empty, so no first capture
    // to offer and the keys of the captures on the hint line.
    view.items.add(it)
    view.libWnd.updateEmptyState()
    return it
}

// Build the column of the inspector the way the app does (the quick styles on top, the
// properties under them) and return its property panel, laid out.
func testSetupPropWnd(f: *HeadlessFixture)->*PropWnd
{
    f.main.registerAction!{ActionProperties}()
    f.gui.surfaceWnd.view = f.main

    let metrics   = f.main.themeMetrics()
    let gutter    = metrics.scrollBar_HitSize + metrics.scrollBar_EdgeInset
    let bodyWidth = metrics.inspector_Width - 2 * metrics.inspector_Padding + 2 * gutter
    let body      = Wnd.create!{Wnd}(f.main, {600, 0, bodyWidth, 650})
    with f.main.quickWnd = QuickWnd.create(body, f.main)
    {
        .dockStyle = .Top
    }

    with f.main.propWnd = PropWnd.create(body, f.main)
    {
        .dockStyle = .Center
    }

    body.applyLayout()
    f.main.quickWnd.setDefault()
    return f.main.propWnd
}

// A small picture whose content depends on `seed`, with a square at `squareX` that moves.
func testFramePicture(seed: u8, squareX: s32)->Image
{
    var result = Image.create(64, 48, .BGRA8)
    let pixels = result.pixels.storage()
    for i in result.byteCount
    {
        pixels[i] = cast(u8, (i % 7) * 30)
    }

    for y in 10 to 19
    {
        for x in squareX to squareX + 9
        {
            let at = cast(u64, (result.height - 1 - y) * result.rowStride + x * 4)
            pixels[at]     = seed
            pixels[at + 1] = 200
            pixels[at + 2] = 255 - seed
            pixels[at + 3] = 255
        }
    }

    return result
}

// Reports whether the resident home lists the command `id`.
func testPanelOffers(panel: *ResidentPanel, id: WndId)->bool
{
    for item in panel.menu.items where item and not item.separator and not item.label and item.id == id
    {
        return true
    }

    return false
}

// Opens the resident home at `placement` on a surface of its own, fitted to its list, as the
// application does; without the watch that would act on a choice by itself.
func testOpenResidentPanel(host: *Gui.Testing.HeadlessHost, main: *MainWnd, placement: ResidentPanelPlacement)->*ResidentPanel
{
    let flags = placement == .Centered ? SurfaceFlags.SmallCaption | .CloseButton :
                SurfaceFlags.ToolWindow | .TopMost
    let surface = expect host.app.createSurface(0, 0, 300, 300, flags)
    if placement == .Centered
    {
        surface.setTitle(ProductName)
    }

    let panel = ResidentPanel.create(surface.wnd, main, placement)
    panel.floating = true

    // A short list is smaller than the default minimum size of a surface.
    surface.minSize = {}
    surface.setView(panel)
    panel.place({})
    surface.wnd.applyLayout()
    return panel
}

func testSamePixels(a, b: *const Image)->bool => a.byteCount == b.byteCount and Memory.compare(a.pixels.storage(), b.pixels.storage(), a.byteCount) == 0

// Records three frames beside a new capture file and makes the capture an animation over them.
func testRecordedCapture()->*Capture
{
    var pictures: [3] Image
    pictures[0] = testFramePicture(10, 0)
    pictures[1] = testFramePicture(40, 8)
    pictures[2] = testFramePicture(70, 16)

    with let result = Memory.new!{Capture}()
    {
        .file = testTempCapturePath()
        expect testWriteFrames(Capture.mediaPathOf(.file), pictures, 100_000)
        expect .adoptRecording()
    }

    return result
}

// Writes `pictures` to the frame file `path`, `step` microseconds apart.
func testWriteFrames(path: string, pictures: [..] const Image, step: u64) fail
{
    var writer = try Frames.Writer.create(path, 64, 48, .BGRA8)
    for picture, i in pictures
    {
        try writer.add(picture, i * step)
    }

    try writer.close(pictures.count * step)
}
