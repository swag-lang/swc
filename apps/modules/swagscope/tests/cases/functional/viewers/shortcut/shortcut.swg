#global #[Swag.StrictSafety]
#global private

using Core, Gui, Gui.Testing, Viewers

private const TideAddress = "https://example.org/tides?station=north&unit=m"

private func loadFixture(name: string)->Shortcut.Document => expect Shortcut.Document.load(scopeTestFixturePath(name))

private func loadBytes(bytes: [..] const u8, extension: string)->Shortcut.Document fail
{
    let path = tempFilePath("scope-shortcut-", extension)
    defer discard catch File.delete(path)
    discard try File.writeAllBytes(path, bytes)
    return try Shortcut.Document.load(path)
}

// A complete shell link gives its target, how it opens, and what Windows saw of it.
#test
{
    let document = loadFixture("lnk/field-notes.lnk")
    Swag.require(document.kind == .ShellLink and document.name == "field-notes" and not document.damaged)
    Swag.require(document.target == "D:\\Relevés\\North Basin\\field-notes.txt", document.target)
    Swag.require(document.itemPath == document.target, document.itemPath)
    Swag.require(document.workingFolder == "D:\\Relevés\\North Basin" and document.arguments == "--read-only --page 4")
    Swag.require(document.description == "Field notes of the North Basin survey")
    Swag.require(document.icon == "%SystemRoot%\\System32\\imageres.dll" and document.iconIndex == 3)
    Swag.require(document.targetSize == 18432 and document.administrator and document.showCommand == 3)
    Swag.require(document.volumeLabel == "SURVEYS" and
                 document.volumeSerial == 0x4C2A91F7 and
                 document.driveType == 3)
    Swag.require(document.machine == "basin-station" and document.trailingBytes == 0)
    for text in ["Ctrl Alt N", "2026-03-09 17:32:00", "4C2A-91F7", "Maximized", "--read-only --page 4"]
    {
        Swag.require(Utf8.contains(document.html, text), document.html)
    }
}

// Without a recorded location, the shell items spell the path with their long names.
#test
{
    let document = loadFixture("lnk/items.lnk")
    Swag.require(document.target == "D:\\Relevés\\North Basin\\field-notes.txt", document.target)
    Swag.require(document.description == "Relevés", document.description)
}

// A share joins its suffix, and data hidden past the end of the shortcut is reported.
#test
{
    let document = loadFixture("lnk/share.lnk")
    Swag.require(document.target == "\\\\basin-nas\\surveys\\2026\\report.pdf", document.target)
    Swag.require(document.shareName == "\\\\basin-nas\\surveys" and document.trailingBytes == 32)
}

// A target spelled with variables, and one that is no file at all.
#test
{
    let environment = loadFixture("lnk/environment.lnk")
    Swag.require(environment.target == "%windir%\\System32\\notepad.exe", environment.target)

    let panel = loadFixture("lnk/control-panel.lnk")
    Swag.require(panel.target.isEmpty() and not panel.canOpenTarget())
    Swag.require(Utf8.contains(panel.html, "Control Panel"), panel.html)
}

// An internet shortcut in the Windows code page.
#test
{
    let document = loadFixture("url/tide-tables.url")
    Swag.require(document.kind == .InternetShortcut and
                 document.target == TideAddress and
                 document.canOpenTarget())
    Swag.require(document.icon == "C:\\Icons\\Marée.ico" and document.iconIndex == 2, document.icon)
    Swag.require(Shortcut.hotKeyText(document.hotKey) == "Ctrl Alt U")
    Swag.require(Utf8.contains(document.html, "station=north&amp;unit=m"))
}

// A desktop entry names itself, its program, and its further actions.
#test
{
    let document = loadFixture("desktop/survey-reader.desktop")
    Swag.require(document.kind == .DesktopEntry and document.name == "Survey Reader" and document.terminal)
    Swag.require(document.command and document.targetPath() == "/opt/survey reader/bin/reader", document.targetPath())
    Swag.require(document.actions.count == 1 and document.actions[0].name == "Open the Last Survey")
    Swag.require(document.actions[0].command == "survey-reader --last")
}

// Both forms of a macOS property list give the same address.
#test
{
    for name in ["webloc/tide-tables.webloc", "webloc/binary.webloc"]
    {
        let document = loadFixture(name)
        Swag.require(document.kind == .WebLocation and document.target == TideAddress, document.target)
    }
}

// A `file:` address leads to a path, whatever desktop wrote it.
#test
{
    Swag.require(Shortcut.addressPath("file:///C:/North%20Basin/notes.txt") == "C:/North Basin/notes.txt")
    Swag.require(Shortcut.addressPath("file://localhost/srv/relev%C3%A9s") == "/srv/relevés")
    Swag.require(Shortcut.addressPath("file://basin-nas/surveys") == "//basin-nas/surveys")
    Swag.require(Shortcut.addressPath(TideAddress).isEmpty())
}

// What a shortcut says never becomes markup.
#test
{
    let document = expect loadBytes("[InternetShortcut]\nURL=https://example.org/<img src=x>\n", ".url")
    Swag.require(not Utf8.contains(document.html, "<img") and Utf8.contains(document.html, "&lt;img"))
}

// Every truncation of every format either reads what it can or fails, and never runs past its bytes.
#test
{
    for name in ["lnk/field-notes.lnk", "lnk/share.lnk", "webloc/binary.webloc", "webloc/tide-tables.webloc"]
    {
        let source = expect File.readAllBytes(scopeTestFixturePath(name))
        let bytes  = source.toSlice()
        for length in source.count
        {
            discard catch loadBytes(bytes[until length], Path.extension(name) orelse "")
        }
    }

    let source   = expect File.readAllBytes(scopeTestFixturePath("lnk/field-notes.lnk"))
    let document = expect loadBytes(source.toSlice()[until 400], ".lnk")
    Swag.require(document.damaged and Utf8.contains(document.html, "ends before the shortcut does"))
}

// A file that is not what its name says fails with an explanation.
#test
{
    for extension in [".lnk", ".url", ".desktop", ".webloc"]
    {
        var error: Swag.Error
        discard catch loadBytes("not a shortcut", extension) into error
        Swag.require(error.value() is Errors.InvalidFormatError, extension)
    }
}

// The bytes of a shell link reach this viewer under any name; its raw bytes stay available.
#test
{
    let registry = createViewerPluginRegistry()
    let path     = tempFilePath("scope-shortcut-", ".unknown")
    defer discard catch File.delete(path)
    let source = expect File.readAllBytes(scopeTestFixturePath("lnk/field-notes.lnk"))
    discard expect File.writeAllBytes(path, source.toSlice())
    Swag.require(registry.choices(path)[0].key == "shortcut")

    let link = registry.choices(scopeTestFixturePath("lnk/field-notes.lnk"))
    Swag.require(link[0].key == "shortcut" and link.back().key == "hex")
    for choice in link
    {
        Swag.require(choice.key != "text" and choice.key != "code")
    }

    // The textual kinds can also be read as they are written.
    let entry = registry.choices(scopeTestFixturePath("desktop/survey-reader.desktop"))
    Swag.require(entry[0].key == "shortcut" and entry[1].key == "text")
}

// The target is found beside the shortcut when its recorded path is not on this computer, and
// opening it shows the file in place of the shortcut.
#test
{
    var host: HeadlessHost
    let window = framedViewerWindow(ref host, scopeTestFixturePath("lnk/field-notes.lnk"), false)
    Swag.require(window.choices[window.activeChoiceIndex].key == "shortcut")
    let view   = assume cast(*Shortcut.Panel, window.instances[window.activeChoiceIndex].view)
    let target = Shortcut.locateTarget(ref view.document)
    Swag.require(Path.equals(target, scopeTestFixturePath("txt/sample.txt")), target)

    view.sendCommandEvent("scope.shortcut.copyTarget")
    Swag.require(Clipboard.getString() == view.document.target)

    view.sendCommandEvent("scope.shortcut.openTarget")
    completeQueuedViewerFile(ref host, window)
    Swag.require(Path.fileName(window.currentFile) == "sample.txt", window.currentFile)
}

// The page follows the language of the application while it is open.
#test
{
    var host: HeadlessHost
    let window = framedViewerWindow(ref host, scopeTestFixturePath("lnk/field-notes.lnk"), false)
    let view   = assume cast(*Shortcut.Panel, window.instances[window.activeChoiceIndex].view)
    defer discard catch host.app.setLanguage(ReferenceLanguage)
    expect host.app.setLanguage("fr")
    Swag.require(Utf8.contains(view.document.html, "Raccourci Windows") and Utf8.contains(view.document.html, "Démarrer dans"))
    Swag.require(view.document.details() == "Raccourci Windows")
}
