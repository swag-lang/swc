#global if #command == Swag.CompilerCommand.Test
#global private

using Swag, Core, File, Pixel

// Asserts the composition every predefined dialog shares, whatever it holds.
//
// A modal box is one composition: a floating sheet holding a title, a body and a row of actions,
// one inset around all three, one gap between two pieces, the primary action rightmost. What
// varies between an error, a prompt, a form and a file browser is the content, and nothing else —
// so every number below comes from the theme and none of them is a dialog's to choose. See
// `.agents/skills/design-swag-dialogs`.
func assertDialogCharter(dlg: *Dialog)
{
    let metrics = dlg.themeMetrics()
    let bar     = dlg.buttonBar
    let srf     = unwrap dlg.surface
    let pad     = metrics.dialog_Padding
    let gap     = metrics.dialog_BtnPadding * 2

    // The charter's measures, where every box takes them from.
    Swag.require(pad == 28 and gap == 16)
    Swag.require(metrics.control_DialogHeight == 34)
    Swag.require(MessageDlg.MinMessageWidth == 440)

    // A floating sheet: the floating corner and shadow, its outline, and no strip or close cross.
    Swag.require(srf.flags.has(.Sheet) and srf.flags.has(.Border))
    Swag.require(not srf.flags.has(.SmallCaption) and
                 not srf.flags.has(.LargeCaption) and
                 not srf.flags.has(.CloseButton))
    Swag.require(srf.cornerRadius() == metrics.corner_Floating)
    Swag.require(srf.shadowMargin() == dlg.theme().floatingShadowMargin())
    Swag.require(srf.wnd.stripHeight() == 0)

    // One inset on every side; the title, when there is one, opens the body above the content.
    Swag.require(dlg.padding.x == pad and dlg.padding.z == pad and dlg.padding.w == pad)
    if dlg.title.text.isEmpty()
    {
        Swag.require(dlg.padding.y == pad)
    }
    else
    {
        Swag.require(dlg.padding.y > pad + gap)
    }

    let body = unwrap dlg.contentView

    // The title line remains a native caption hit target even when the content view fills the
    // body beneath it, while an action keeps its own click.
    if not dlg.title.text.isEmpty()
    {
        var titlePoint = srf.wnd.view.surfaceRect().topLeft()
        titlePoint.x += pad + 100
        titlePoint.y += pad + 5
        Swag.require(srf.wnd.hitTestCaption(titlePoint))
        Swag.require(not srf.wnd.hitTestCaption(dlg.buttons[0].surfaceRect().center()))
    }

    // The actions end the body: one gap above them, on the body's own ground, as tall as the
    // dialog height and never narrower than a button.
    Swag.require(bar.backgroundStyle == .Transparent)
    Swag.require(bar.margin.y == gap)
    Swag.require(Math.abs(bar.position.bottom() - (dlg.position.height - pad)) < 0.5)
    Swag.require(Math.abs(bar.position.right() - (dlg.position.width - pad)) < 0.5)
    Swag.require(not dlg.buttons.isEmpty())
    for btn in dlg.buttons
    {
        Swag.require(Math.abs(btn.position.height - metrics.control_DialogHeight) < 0.5)
        Swag.require(btn.position.width >= metrics.btnPush_Width - 0.5)
    }

    // One primary action per box, and it stands rightmost, against the inset.
    var primary: maybe *PushButton
    for btn in dlg.buttons where btn.form == .Default
    {
        Swag.require(primary == null)
        primary = btn
    }

    Swag.require(primary != null)
    for btn in dlg.buttons
    {
        Swag.require(btn.position.right() <= primary.position.right())
    }

    Swag.require(Math.abs(primary.position.right() - bar.position.width) < 0.5)

    // Two actions are parted by one gap and by nothing else; the row reads in the order of the bar.
    for i in 1 until bar.children.count
    {
        let left  = bar.children[i - 1]
        let right = bar.children[i]
        Swag.require(Math.abs(right.position.x - left.position.right() - metrics.dialog_BtnPadding) < 0.5)
    }

    // The body stands between the title and the actions, on the inset, and nothing of it falls
    // under the actions.
    Swag.require(body.position.x == pad and body.position.y == dlg.padding.y)
    Swag.require(Math.abs(body.position.right() - (dlg.position.width - pad)) < 0.5)
    Swag.require(body.position.bottom() <= bar.position.y - gap + 0.5)

    // A box opens at least as wide as the family's floor.
    Swag.require(dlg.position.width >= MessageDlg.MinMessageWidth - 2 * metrics.wnd_BorderSize - 0.5)
}

// Every predefined dialog is the same composition around a different content.
#test
{
    var host: Testing.HeadlessHost
    host.setup(1000, 700)

    let message = MessageDlg.create(ref host.surface, "The password is incorrect.", {title: "Cannot mount the vault."})
    message.addButton(strings().dlg_Ok, Dialog.BtnOk, true)
    message.adaptSizeToMessage()
    assertDialogCharter(ref message.dialog)

    let question = MessageDlg.create(ref host.surface, "Reload viewerchrome.swg? The reading position is kept.", {title: "The file changed on disk."})
    question.addButton("Reload", Dialog.BtnOk, true)
    question.addButton("Ignore", Dialog.BtnCancel)
    question.adaptSizeToMessage()
    assertDialogCharter(ref question.dialog)
    Swag.require(question.buttons[0].position.x > question.buttons[1].position.x)

    let editOptions = EditDlgOptions{title: "Go to Address", message: "Decimal, or hexadecimal preceded by 0x.", confirmButtonText: "Go"}
    let editOne     = EditDlg.createSingleLine(ref host.surface, editOptions)
    assertDialogCharter(ref editOne.dialog)
    Swag.require(editOne.edit!.position.height == host.theme.metrics.control_DialogHeight)
    Swag.require(editOne.label.position.y >= editOne.edit.position.bottom())

    let editMany = EditDlg.createMultiLine(ref host.surface, editOptions)
    assertDialogCharter(ref editMany.dialog)

    let form = FormDlg.create(ref host.surface, {title: "Change Password"})
    discard form.form.addTextField("Current password", "Ada")
    form.form.computeLayout()
    assertDialogCharter(ref form.dialog)

    let about = AboutDlg.create(ref host.surface, {
        surfaceTitle: "About",
        contentTitle: "Swag",
        message: "A systems programming language.",
        surfaceIcon: {},
        contentIcon: {}})
    assertDialogCharter(ref about.dialog)
    Swag.require(about.title.text.isEmpty())

    let file = FileDlg.create(ref host.surface, {mode: .SelectFile})
    assertDialogCharter(ref file.dialog)

    message.surface!.destroy()
    question.surface!.destroy()
    editOne.surface!.destroy()
    editMany.surface!.destroy()
    form.surface!.destroy()
    about.surface!.destroy()
    file.surface!.destroy()
    host.pump()
}

// A floating sheet with an empty body moves from its ground, while its action keeps the click.
#test
{
    var host: Testing.HeadlessHost
    host.setup(900, 640)
    let dlg  = Dialog.create(ref host.surface, 520, 260, title: "Move This Box")
    let body = dlg.createContentView()
    dlg.addButton(strings().dlg_Close, Dialog.BtnCancel, true)
    dlg.surface!.wnd.view.applyLayout()

    let surface = dlg.surface
    Swag.require(surface.wnd.hitTestCaption(body.surfaceRect().center()))
    Swag.require(not surface.wnd.hitTestCaption(dlg.buttons[0].surfaceRect().center()))

    surface.destroy()
    host.pump()
}

// A failure leads its title with the critical glyph, carries its technical detail on a mono line,
// and ends on one Close that Escape presses too, with no hint.
#test
{
    var host: Testing.HeadlessHost
    host.setup(900, 600)

    let dlg = MessageDlg.create(ref host.surface, "The file is damaged.", {title: "Cannot open this file.", failure: true, detail: "Error code: 0x80070017"})
    host.surface.cancelButton = dlg.addButton(strings().dlg_Close, Dialog.BtnOk, true)
    dlg.adaptSizeToMessage()
    assertDialogCharter(ref dlg.dialog)

    Swag.require(dlg.failure)
    Swag.require(dlg.detailLabel != null and dlg.detailLabel.text() == "Error code: 0x80070017")
    Swag.require(dlg.detailLabel.position.y >= dlg.label.position.bottom())

    dlg.surface!.destroy()
    host.pump()
}

// A quiet control takes the bottom-left slot of the actions.
#test
{
    var host: Testing.HeadlessHost
    host.setup(900, 600)

    let dlg = Dialog.create(ref host.surface, 520, 240, title: "Open File")
    dlg.addButton("Open", Dialog.BtnOk, true)
    dlg.addButton(strings().dlg_Cancel, Dialog.BtnCancel)

    let filter = Label.create(ref dlg.wnd, "All files", {0, 0, 400, 0})
    dlg.setLeadingControl(filter)
    discard dlg.createContentView()
    dlg.fitHeightToContent(120)

    let slot = unwrap filter.parent
    Swag.require(slot.position.x == host.theme.metrics.dialog_Padding)
    Swag.require(Math.abs(slot.position.vertCenter() - dlg.buttonBar.position.vertCenter()) < 0.5)

    // A long leading control yields to the actions, then recovers its preferred width.
    for width in [420.0, 800.0, 520.0]
    {
        var rect = dlg.surface!.position
        rect.width = width * dlg.surface.dpiScale
        dlg.surface.setPosition(rect)
        dlg.applyLayout()
        var first = dlg.position.width
        for button in dlg.buttons
        {
            first = Math.min(first, dlg.buttonBar.position.x + button.position.x)
        }

        Swag.require(slot.position.right() <= first - dlg.themeMetrics().dialog_BtnPadding)
        Swag.require(filter.position.width == slot.position.width)
        if width == 800
        {
            Swag.require(filter.position.width == 400)
        }
    }

    // The control follows the action row when the box changes height.
    dlg.fitHeightToContent(220)
    Swag.require(Math.abs(slot.position.vertCenter() - dlg.buttonBar.position.vertCenter()) < 0.5)

    dlg.surface!.destroy()
    host.pump()
}

// The path row of the file browser and its list share one left edge and one right edge.
#test
{
    var host: Testing.HeadlessHost
    host.setup(900, 620)

    let fb = FileBrowserCtrl.create(ref host.root, {mode: .SelectFile, showLocationsPane: false}, {0, 0, 860, 580})
    fb.applyLayout()

    let list = fb.listCtrl
    let row  = unwrap fb.pathField.parent
    Swag.require(Math.abs(list.position.x - row.position.x) < 0.5)
    Swag.require(Math.abs(list.position.right() - row.position.right()) < 0.5)
}

// The file box's two questions open on their own: Replace answers its destructive action, and New
// Folder returns the name the reader gave, without creating anything.
#test
{
    var host: Testing.HeadlessHost
    host.setup(900, 600)

    let folder = Path.combine(Env.getSpecialDirectory(.Temp).toString(), Format.toString("swag_gui_questions_%", Guid64.random().toString()))
    expect Directory.create(folder.toString(), recurse: true)
    defer discard catch Directory.delete(folder.toString(), recurse: true)

    let missingFile      = Path.combine(folder.toString(), "capture.png")
    let missingPath      = missingFile.toString()
    var missingInspected = false
    host.app.sigFrame += func|host = ref host, ref missingInspected|(app)
    {
        if missingInspected or app.modalSurfaces.isEmpty()
        {
            return
        }

        if app.modalSurfaces.back().view() is MessageDlg as dlg
        {
            Swag.require(dlg.detailLabel == null)
            missingInspected = true
            Swag.require(host.clickModalButton(Dialog.BtnYes))
        }
    }

    let missingConfirmed = FileDlg.askReplace(ref host.surface, missingPath)
    Swag.require(missingInspected and missingConfirmed)

    var emptyFile: String = folder.toString()
    emptyFile += "/empty.png"
    Swag.require(Directory.exists(folder.toString()))
    Swag.require(emptyFile.count > 0 and Path.isValidPathName(emptyFile))
    var emptyStream = expect File.openWrite(emptyFile)
    emptyStream.close()
    let emptyInfo = expect File.info(emptyFile)
    Swag.require(emptyInfo.size == 0 and not emptyInfo.isDirectory())

    var inspected = false
    host.app.sigFrame += func|host = ref host, ref inspected|(app)
    {
        if inspected or app.modalSurfaces.isEmpty()
        {
            return
        }

        if app.modalSurfaces.back().view() is MessageDlg as dlg
        {
            let detail = unwrap dlg.detailLabel
            Swag.require(Utf8.contains(detail.text(), "0 B"))
            inspected = true
            Swag.require(host.clickModalButton(Dialog.BtnYes))
        }
    }

    let confirmed = FileDlg.askReplace(ref host.surface, emptyFile)
    Swag.require(inspected and confirmed)

    host.clickModalButtonWhenShown(Dialog.BtnOk)
    let name = FileDlg.askNewFolderName(ref host.surface, folder.toString(), "Temp")
    Swag.require(host.autoHandled and name == strings().fileDlg_NewFolderDefault)
    Swag.require(not Directory.exists(Path.combine(folder.toString(), name.toString()).toString()))
    host.pump()
}
