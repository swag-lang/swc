#global if #command == Swag.CompilerCommand.Test
#global private

using Core, Gui, Viewers

const RawPath = "{toxworkdir}/tmp/{envname}"
const RawDeps = "\r\n    library-one\r\n    # retained source comment\r\n    library-two"
const Source  = "[build:locale]\r\nname = Café\r\nPath = {toxworkdir}/tmp/{envname}\r\npath: %(HOME)s # literal\r\ndeps =\r\n    library-one\r\n    # retained source comment\r\n    library-two\r\nempty=\r\n[other]\r\nPath = value\r\n"

func readIni(fileName: string)->IniTree.Document
{
    return expect IniTree.Document.load(fileName, viewerFileIdentity(fileName))
}

// INI keys preserve case, value syntax and offsets, including UTF-8 BOM and CRLF.
#test
{
    let fileName = Testing.tempFilePath("scope-ini-profile-", ".ini")
    defer discard catch File.delete(fileName)
    discard expect File.writeAllText(fileName, Source, .Utf8, includeBom: true)
    let document = readIni(fileName)
    Swag.require(document.entries.count == 8 and document.name(0) == "build:locale")
    Swag.require(document.name(2) == "Path" and document.entries[2].section == 0)
    Swag.require(document.entries[2].valueStart == Utf8.indexOf(Source, RawPath) + 3)
    Swag.require(document.value(2) == RawPath and document.name(3) == "path")
    Swag.require(document.value(3) == "%(HOME)s # literal" and document.value(4) == RawDeps)
    Swag.require(document.value(5) == "" and document.entries[7].section == 6)

    for unsupported in ["global = key", "[DEFAULT]\nbase = /tmp", "[first]\nkey = value\nkey = duplicate",
                        "[first]\nkey = value\n[first]\nnew = key", "[first] trailing\nkey = value",
                        "[first]\nno delimiter", "[first]\rkey = value"]
    {
        discard expect File.writeAllText(fileName, unsupported)
        var error: Swag.Error
        discard catch IniTree.Document.load(fileName, viewerFileIdentity(fileName)) into error
        Swag.require(error.value() is Errors.InvalidFormatError or error.value() is Errors.UnsupportedFormatError)
    }
}

// The normal Code outline filters keys, reveals source values and copies literal spelling.
#test
{
    let fileName = Testing.tempFilePath("scope-ini-structure-", ".ini")
    defer discard catch File.delete(fileName)
    discard expect File.writeAllText(fileName, Source, .Utf8, includeBom: true)
    var host: Testing.HeadlessHost
    host.setup(920, 680)
    defer host.shutdown()
    let window = ViewerWindow.create(ref host.surfaceWnd, createViewerPluginRegistry())
    window.queueFile(fileName, remember: false)
    completeQueuedViewerFile(ref host, window)
    Swag.require(window.choices[window.activeChoiceIndex].key == "code")
    let code = assume cast(*Code.Panel, window.currentView)
    let view = unwrap code.iniStructure
    Swag.require(not view.requested and window.runCommand(ViewerCommands.Outline))
    view.load.task.wait()
    host.pump()
    Swag.require(view.outline.rows.count == 8 and view.outline.failure.isEmpty())

    view.outline.setFilter("deps")
    Swag.require(view.outline.rows.count == 1)
    view.outline.list.selectLine(0)
    Swag.require(view.selected == 4 and Utf8.contains(view.detail.text(), "build:locale"))
    Swag.require(Utf8.contains(view.detail.text(), "library-two") and code.editor.flags.has(.ShowFocusSel))

    window.lens.open(IniTree.texts().ui_CopyKey)
    Swag.require(window.lens.chosenEntry()!.bindId == "scope.ini.copyKey")
    window.lens.runChosen()
    Swag.require(Clipboard.getString() == "deps")

    window.lens.open(IniTree.texts().ui_CopyValue)
    Swag.require(window.lens.chosenEntry()!.bindId == "scope.ini.copyValue")
    window.lens.runChosen()
    Swag.require(Clipboard.getString() == RawDeps)

    view.outline.setFilter("Café")
    Swag.require(view.outline.rows.isEmpty())
    view.outline.setFilter("name")
    view.outline.list.selectLine(0)
    Swag.require(view.selected == 1 and code.editor.selectedText() == "Café")
}

// Ambiguous records publish no outline while the ordinary Code source stays intact.
#test
{
    const Content = "[log]\nmode=normal\nmode=verbose"
    let fileName = Testing.tempFilePath("scope-ini-fallback-", ".ini")
    defer discard catch File.delete(fileName)
    discard expect File.writeAllText(fileName, Content)
    var host: Testing.HeadlessHost
    host.setup(840, 540)
    defer host.shutdown()
    let window = ViewerWindow.create(ref host.surfaceWnd, createViewerPluginRegistry())
    window.queueFile(fileName, remember: false)
    completeQueuedViewerFile(ref host, window)
    let code = assume cast(*Code.Panel, window.currentView)
    let view = unwrap code.iniStructure
    Swag.require(window.runCommand(ViewerCommands.Outline))
    view.load.task.wait()
    host.pump()
    Swag.require(view.document.entries.isEmpty() and view.outline.rows.isEmpty())
    Swag.require(view.outline.status.text() == IniTree.texts().ui_Unsupported and code.editor.text() == Content)
}
