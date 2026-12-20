// Use --dark for Encre or --light for Papier to inspect the dialogs and file browser.
using Core, Gui, Pixel

// GUI9 - showcase of the predefined dialogs and of the reusable FileBrowserCtrl
// composite (the file-browsing control extracted from FileDlg, usable on its own).

const W = 960
const H = 680
const DialogButtonHeight = 30.0

var app:           Application
var g_Surface:     maybe *Surface
var g_View:        maybe *Wnd
var g_Browser:     maybe *FileBrowserCtrl
var g_ThemeButton: maybe *PushButton
var g_DarkTheme:   bool

// Shared by every file dialog of the session: each one reopens with the previous
// placement, folder, column widths and recent locations.
var g_FileState: FileDlgState

//
// Modal dialog launchers (run on button click in interactive mode).
//

func onAbout(_: *Button)
{
    with var params: AboutDlgParams
    {
        .surfaceTitle = "About GUI9"
        .contentTitle = "Swag GUI dialogs"
        .identity     = "gui9 · predefined dialogs"
        .message      = "One composition for every predefined box: a floating sheet, its title as the first line, the content in one column and the primary action at the bottom right."
        .surfaceIcon  = app.theme.icon(.About, 18)
        .contentIcon  = app.theme.icon(.About, app.theme.metrics.dialog_TileSize)
    }

    discard AboutDlg.create(unwrap g_Surface, params).doModal()
}

func onMsgOk(_: *Button)
{
    MessageDlg.ok(unwrap g_Surface, "This is a simple information message.")
}

func onMsgOkCancel(_: *Button)
{
    discard MessageDlg.okCancel(unwrap g_Surface, "Apply the pending changes?")
}

func onMsgYesNo(_: *Button)
{
    discard MessageDlg.yesNo(unwrap g_Surface, "Do you enjoy this showcase?")
}

func onMsgYesNoCancel(_: *Button)
{
    discard MessageDlg.yesNoCancel(unwrap g_Surface, "Save the document before closing?")
}

func onMsgConfirm(_: *Button)
{
    discard MessageDlg.confirm(unwrap g_Surface, "This will reset everything.")
}

func onMsgError(_: *Button)
{
    var opt: MessageDlgOptions
    opt.title  = "Cannot mount the virtual disk."
    opt.detail = "Error code: 0x80070017"
    MessageDlg.error(unwrap g_Surface, "The password is incorrect or the container is damaged.", options: opt)
}

func onEditSingle(_: *Button)
{
    var opt: EditDlgOptions
    opt.title   = "Go to Address"
    opt.message = "Decimal, or hexadecimal preceded by 0x."
    opt.text    = "0x0001F400"
    opt.confirmButtonText = "Go"
    discard EditDlg.createSingleLine(unwrap g_Surface, opt).doModal()
}

func onEditMulti(_: *Button)
{
    var opt: EditDlgOptions
    opt.title = "Edit Description"
    opt.text  = "First line\nSecond line"
    discard EditDlg.createMultiLine(unwrap g_Surface, opt).doModal()
}

func onForm(_: *Button)
{
    var opt: FormDlgOptions
    opt.title = "Change Profile"
    opt.confirmButtonText = "Apply"

    let dlg = FormDlg.create(unwrap g_Surface, opt)
    discard dlg.form.addTextField("Name", "Ada", placeholder: "Display name")
    discard dlg.form.addPasswordField("Password",
                                      placeholder: "Optional password",
                                      help: "Leave empty to keep the current password.")
    let role = dlg.form.addChoiceField("Role")
    role.addItem("Developer")
    role.addItem("Designer")
    role.setSelectedIndex(0, false)
    dlg.form.computeLayout()
    discard dlg.doModal()
}

func showFileDialog(mode: FileDlgMode)
{
    with var options: FileDlgOptions
    {
        .mode  = mode
        .state = ref g_FileState
        switch mode
        {
        case .SelectFile, .SelectFiles:
            .filters.add({name: "All Files", extensions: ""})
            .filters.add({name: "Images", extensions: ".png;.jpg;.bmp"})

        case .CreateFile:
            .filters.add({name: "Text", extensions: ".txt"})

        case .SelectFolder:
            break
        }
    }

    discard FileDlg.create(unwrap g_Surface, options).doModal()
}

func addDlgButton(parent: *Wnd, text: string, fn: func(*Button))
{
    let btn = PushButton.create(parent, text, {0, 0, 220, DialogButtonHeight})
    btn.sigPressed += fn
}

func applyTheme()
{
    if g_DarkTheme
    {
        app.theme.setDark()
    }
    else
    {
        app.theme.setLight()
    }

    let btn = g_ThemeButton
    if btn
    {
        btn.setText(g_DarkTheme ? "Switch to Papier" : "Switch to Encre")
    }

    app.notifyThemeChanged()
}

func toggleTheme(_: *Button)
{
    g_DarkTheme = not g_DarkTheme
    applyTheme()
}

func createRootView()
{
    let view = g_Surface!.view()
    g_View = view
    view.backgroundStyle = .View

    // Title bar (docked top so the layout reflows on resize).
    with let title = Label.create(unwrap g_View, "Dialogs and File Browser", {0, 0, 0, 46})
    {
        .dockStyle = .Top
        .margin    = {16, 12, 16, 0}
        .setTextAlignment(.Left, .Center)
        .style.setFont(view.theme().createDefaultFont(24), .Regular)
    }

    // Content area below the title.
    let content = Wnd.create!{Wnd}(unwrap g_View, {})
    content.dockStyle       = .Center
    content.backgroundStyle = .Transparent

    // Left: the reusable file-browsing composite (no dialog involved).
    var startFolder = Env.getSpecialDirectory(.UserDocuments)
    if not Directory.exists(startFolder)
    {
        startFolder = Path.directoryName(#file)
    }

    g_FileState.currentFolder = startFolder

    var opt: FileDlgOptions
    opt.mode = .SelectFile
    opt.initialFolder = startFolder.toString()
    opt.filters.add({name: "All files", extensions: ""})
    opt.filters.add({name: "Text", extensions: ".txt"})
    opt.shortcuts.add({type: Env.SpecialDirectory.UserDocuments, name: "Documents"})
    opt.shortcuts.add({type: Env.SpecialDirectory.Desktop, name: "Desktop"})

    with g_Browser = FileBrowserCtrl.create(content, opt, {0, 0, 620, 600})
    {
        .dockStyle = .Left
        .margin    = {16, 8, 12, 16}
    }

    // Right: a column of buttons launching each predefined dialog.
    let panel = Wnd.create!{Wnd}(content, {})
    panel.dockStyle       = .Center
    panel.backgroundStyle = .Transparent

    with let stack = StackLayoutCtrl.create(panel, .Top, {})
    {
        .dockStyle = .Center
        .spacing   = 4
        .padding   = {16, 12, 16, 12}

        addDlgButton(stack, "About", ref onAbout)
        addDlgButton(stack, "Message: OK", ref onMsgOk)
        addDlgButton(stack, "Message: OK / Cancel", ref onMsgOkCancel)
        addDlgButton(stack, "Message: Yes / No", ref onMsgYesNo)
        addDlgButton(stack, "Message: Yes / No / Cancel", ref onMsgYesNoCancel)
        addDlgButton(stack, "Message: Confirm", ref onMsgConfirm)
        addDlgButton(stack, "Message: Error", ref onMsgError)
        addDlgButton(stack, "Edit Single Line…", ref onEditSingle)
        addDlgButton(stack, "Edit Multiple Lines…", ref onEditMulti)
        addDlgButton(stack, "Form…", ref onForm)
        addDlgButton(stack, "Open File…", func(_) { showFileDialog(.SelectFile) })
        addDlgButton(stack, "Open Multiple Files…", func(_) { showFileDialog(.SelectFiles) })
        addDlgButton(stack, "Save File…", func(_) { showFileDialog(.CreateFile) })
        addDlgButton(stack, "Select Folder…", func(_) { showFileDialog(.SelectFolder) })

        with g_ThemeButton = PushButton.create(stack, "Switch to Encre", {0, 0, 220, DialogButtonHeight})
        {
            .sigPressed += ref toggleTheme
        }
    }

    view.applyLayout()
}

func onRootEvent(_: *Wnd, evt: IEvent)->bool
{
    if evt is DestroyEvent
    {
        app.sigFrame.disable()
        g_Surface     = null
        g_View        = null
        g_Browser     = null
        g_ThemeButton = null
        return true
    }

    return false
}

#main
{
    for arg in Env.arguments()
    {
        if arg == "--dark"
        {
            g_DarkTheme = true
        }
        else if arg == "--light"
        {
            g_DarkTheme = false
        }
    }

    let flags = SurfaceFlags.SmallCaption |
                SurfaceFlags.MinimizeButton |
                SurfaceFlags.CloseButton |
                SurfaceFlags.Border |
                SurfaceFlags.Resizable
    let surface = try app.createSurface(120, 90, W, H, flags)
    surface.minSize = {940, 660}
    g_Surface       = surface
    surface.setTitle("GUI9 dialogs showcase")

    createRootView()
    g_View!.hookOnEvent = ref onRootEvent

    // In automated test mode we just exercise the composite/build and exit;
    // the modal dialogs require interaction so they are not auto-opened.
    if Env.isSmokeRun()
    {
        app.maxRunFrame = 30
    }

    applyTheme()
    surface.show()
    app.run()
}
