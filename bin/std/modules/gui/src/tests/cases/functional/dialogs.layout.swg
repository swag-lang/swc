#global if #command == Swag.CompilerCommand.Test
#global private

using Swag, Core, Pixel

/// Predefined dialogs fit their shared layers around the content instead of keeping stale blank rows.
#test
{
    var host: Testing.HeadlessHost
    host.setup(900, 600)

    let dlg     = EditDlg.createSingleLine(ref host.surface, {title: "Rename", message: "Enter the new name."})
    let metrics = dlg.themeMetrics()

    Swag.require(dlg.surface!.flags.has(.Sheet))
    Swag.require(Math.abs(dlg.label.margin.y - metrics.dialog_BtnPadding * 2) < 0.5)
    let contentHeight = dlg.edit!.position.height + dlg.label.position.height + dlg.label.margin.y
    var expected      = contentHeight + dlg.padding.y + metrics.dialog_Padding
    expected += dlg.buttonBar.position.height + dlg.buttonBar.margin.y + 2 * metrics.wnd_BorderSize + 2 * dlg.surface.shadowMargin()
    Swag.require(Math.abs(dlg.surface.position.height - Math.ceil(expected) * dlg.surface.dpiScale) < 1.5)
}

// A prompt is as tall as its help line, not as tall as the shell it opened in.
#test
{
    var host: Testing.HeadlessHost
    host.setup(900, 600)

    var options: EditDlgOptions
    options.title   = "Rename"
    options.message = "Enter the new name."
    let short = EditDlg.createSingleLine(ref host.surface, options)

    options.message = "Enter the new name. It has to be unique inside this folder, and it keeps the extension the file already carries, so a name typed without one is completed."
    let long = EditDlg.createSingleLine(ref host.surface, options)

    Swag.require(long.surface!.position.height > short.surface!.position.height)
    Swag.require(long.label.itf.measureContent(Math.Point{long.label.position.width, 0}).y <= long.label.position.height + 0.5)

    short.surface.destroy()
    long.surface.destroy()
    host.pump()
}

// Fitting a resizable editor preserves the authored editor height and makes it the minimum.
#test
{
    var host: Testing.HeadlessHost
    host.setup(900, 600)

    let options = EditDlgOptions{title: "Description", editorHeight: 150}
    let dlg     = EditDlg.createMultiLine(ref host.surface, options)

    Swag.require(dlg.label.name.text == strings().dlg_MultiLineHint)
    Swag.require(dlg.label.position.y >= dlg.richEdit!.position.bottom())
    let contentHeight = dlg.richEdit.position.height + dlg.label.position.height + dlg.label.margin.y
    let outerHeight   = contentHeight + dlg.chromeHeight()
    Swag.require(Math.abs(dlg.richEdit.position.height - cast(f32, options.editorHeight)) < 0.5)
    Swag.require(Math.abs(dlg.surface!.position.height - Math.ceil(outerHeight) * dlg.surface.dpiScale) < 1.5)
    Swag.require(Math.abs(dlg.surface.minSize.y - dlg.surface.position.height / dlg.surface.dpiScale) < 0.5)
}

// The about box measures its header and message instead of retaining the old 300-unit shell.
#test
{
    var host: Testing.HeadlessHost
    host.setup(900, 600)

    let params = AboutDlgParams{
        surfaceTitle: "About",
        contentTitle: "Swag",
        message: "A systems programming language.",
        surfaceIcon: Icon{},
        contentIcon: Icon{},
        identity: "1.2.3 · 23 August 2026"}
    let dlg = AboutDlg.create(ref host.surface, params)

    let metrics       = dlg.themeMetrics()
    var contentHeight = dlg.identityView.position.height
    contentHeight += dlg.labelMessage.measure(Math.Point{dlg.labelMessage.position.width, 0}).preferred.y
    contentHeight += metrics.dialog_BtnPadding * 2
    Swag.require(Math.abs(dlg.surface!.position.height - Math.ceil(contentHeight + dlg.chromeHeight()) * dlg.surface.dpiScale) < 1.5)

    // No band frames the identity, and the box has no title line: the name names it.
    Swag.require(dlg.identityView.backgroundStyle == .Transparent)
    Swag.require(dlg.title.text.isEmpty())
    Swag.require(dlg.identityView.isAncestorOf(dlg.labelMessageTitle))
    Swag.require(dlg.identityView.isAncestorOf(dlg.labelIdentity))
    Swag.require(dlg.labelIdentity.position.y >= dlg.labelMessageTitle.position.bottom())
    Swag.require(dlg.identityView.position.bottom() <= dlg.labelMessage.position.y)
}

// The application form supplies the common version, build, source, copyright, and tile.
#test
{
    var host: Testing.HeadlessHost
    host.setup(900, 600)

    let icon = Image.create(32, 32, .RGBA8)
    host.app.setAppIcon(icon)
    let dlg = AboutDlg.createApplication(ref host.surface, {
        productName: "sTestBench",
        version: "1.2.3",
        buildDate: {year: 2026, month: 8, day: 23},
        sourceUrl: "https://example.com/source",
        copyrightHolder: "Test Holder"})

    Swag.require(dlg.surface!.wnd.name.text == "sTestBench")
    Swag.require(dlg.labelMessageTitle.text() == "sTestBench")
    Swag.require(Utf8.startsWith(dlg.labelIdentity.text(), "1.2.3"))
    Swag.require(Utf8.contains(dlg.labelMessage.text(), "Test Holder"))
    Swag.require(dlg.labelIcon.icon.isValid())
    Swag.require(dlg.labelIcon.icon.sizeY == dlg.themeMetrics().dialog_TileSize)
    Swag.require(dlg.identityView.isAncestorOf(dlg.labelIcon))
}

// A question is as wide as its actions need, and never narrower than the family's floor.
#test
{
    var host: Testing.HeadlessHost
    host.setup(900, 600)

    // Short actions: the box opens at the floor instead of closing in on three small buttons
    // until the bar is the whole box.
    let small = MessageDlg.create(ref host.surface, "Save changes?")
    small.addButton("Yes", Dialog.BtnYes)
    small.addButton("No", Dialog.BtnNo)
    small.addButton("Cancel", Dialog.BtnCancel, true)
    small.adaptSizeToMessage()
    Swag.require(Math.abs(small.surface!.size().x - (MessageDlg.MinMessageWidth + 2 * small.surface.shadowMargin())) < 1)

    // Long actions: the bar decides, and no invisible button is reserved beside them.
    let wide = MessageDlg.create(ref host.surface, "Save changes?")
    wide.addButton("Save the document", Dialog.BtnYes)
    wide.addButton("Discard the changes", Dialog.BtnNo)
    wide.addButton("Keep editing", Dialog.BtnCancel, true)
    wide.adaptSizeToMessage()

    let metrics  = wide.themeMetrics()
    var expected = 2 * metrics.dialog_Padding + 2 * metrics.wnd_BorderSize
    for btn in wide.buttons
    {
        expected += btn.position.width
    }

    expected += cast(f32, (wide.buttons.count - 1)) * metrics.dialog_BtnPadding
    Swag.require(expected > MessageDlg.MinMessageWidth)
    Swag.require(Math.abs(wide.surface!.size().x - (expected + 2 * wide.surface.shadowMargin())) < 1)

    small.surface.destroy()
    wide.surface.destroy()
    host.pump()
}

// A message box holds the message it was fitted to, whatever that message measures.
//
// The box takes the extent of its own text as its width, and that extent is fractional: the
// window tree is laid out on whole logical units and the window itself is placed on whole
// physical pixels. Committed as measured, the width came back a fraction short, the message
// wrapped one line more than the box had been made tall for, and the box clipped the very text
// it was fitted to. Only some lengths land on a losing fraction, so the case is swept instead
// of picked — a two-sentence error box was one of them.
#test
{
    var host: Testing.HeadlessHost
    host.setup(900, 600, 1.5)

    // One glyph more each round, which walks the fractional part of the measured width across
    // the whole range a rounding can lose.
    var tail: String
    while tail.length < 12
    {
        var message = String.from("Unable to mount the virtual disk.\n\nThe password is incorrect or the container is damaged")
        message += tail
        message += "."

        let dlg = MessageDlg.create(ref host.surface, message.toString())
        dlg.addButton("Ok", Dialog.BtnOk, true)

        // A headless surface has no monitor to take a scale from, so the dialog would measure at
        // one and never meet the rounding a scaled display makes it face.
        dlg.surface!.setDpiScaleRaw(1.5)
        dlg.adaptSizeToMessage()

        let needed = dlg.label.itf.measureContent(Math.Point{dlg.label.position.width, 0}).y
        Swag.require(needed <= dlg.label.position.height + 0.5)

        dlg.surface.destroy()
        host.pump()
        tail += "!"
    }
}

// An oversized message stays inside the available surface height and exposes its final line.
#test
{
    var host: Testing.HeadlessHost
    host.setup(900, 900)

    var message: String
    for index in 80
    {
        message += Format.toString("Line % remains readable.\n", index)
    }

    let dlg = MessageDlg.create(ref host.surface, message.toString())
    dlg.addButton("Close", Dialog.BtnCancel, true)
    dlg.adaptSizeToMessage(400)
    Swag.require(dlg.surface!.size().y <= 400)
    Swag.require(dlg.messageScroll != null)
    let scroll = dlg.messageScroll
    let needed = dlg.label.itf.measureContent(Math.Point{dlg.label.position.width, 0}).y
    Swag.require(dlg.label.position.height >= needed)
    Swag.require(scroll.scrollSize.y > scroll.view.position.height)
    scroll.setFocus()
    host.keyPress(.End)
    Swag.require(scroll.scrollPosition().y > 0)
    Swag.require(Math.abs(dlg.label.surfaceRect().bottom() - scroll.view.surfaceRect().bottom()) <= 1)
    host.keyPress(.Home)
    Swag.require(scroll.scrollPosition().y == 0)
    dlg.surface.destroy()
    host.pump()
}

// An application block added to the about box grows it, and stops growing it at the measure.
//
// What an application lists there — the formats it opens, the plugins it carries — has no natural
// length, so the box follows it only as far as [[Gui.AboutDlg.MaxSectionsHeight]] and the column
// scrolls from there. A box that followed it further would be as tall as the display.
#test
{
    var host: Testing.HeadlessHost
    host.setup(900, 900)

    let icon = Image.create(32, 32, .RGBA8)
    host.app.setAppIcon(icon)
    let dlg = AboutDlg.createApplication(ref host.surface, {
        productName: "sTestBench",
        version: "1.2.3",
        buildDate: {year: 2026, month: 8, day: 23},
        sourceUrl: "https://example.com/source",
        copyrightHolder: "Test Holder"})

    let plainHeight = dlg.surface!.position.height
    Swag.require(dlg.sectionsScroll == null)

    dlg.addSection("Formats", "One short line of supporting detail.")
    Swag.require(dlg.sectionsScroll != null)
    let oneHeight = dlg.surface.position.height
    Swag.require(oneHeight > plainHeight)
    Swag.require(dlg.sectionsScroll.position.height < AboutDlg.MaxSectionsHeight)

    // A list long enough to have no end of its own.
    var long: String
    for 400
    {
        long += "extension, "
    }

    dlg.addSection("Everything", long.toString())

    let scroll = dlg.sectionsScroll
    Swag.require(scroll.position.height <= AboutDlg.MaxSectionsHeight)
    Swag.require(scroll.scrollSize.y > scroll.position.height)
    Swag.require(dlg.surface.position.height > oneHeight)
}
