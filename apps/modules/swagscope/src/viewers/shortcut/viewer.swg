#global internal
#global namespace Viewers.Shortcut

using Core, Gui, Pixel

private const OpenTargetCommand = "scope.shortcut.openTarget"
private const CopyTargetCommand = "scope.shortcut.copyTarget"

func loadThumbnail(fileName: string, maxSide: u32)->Image fail => try renderThumbnail(fileName, maxSide)

func renderThumbnail(fileName: string, maxSide: u32, colors: maybe *const Gui.ThemeColors = null)->Image fail
{
    if not maxSide or Swag.isCancelled()
    {
        return {}
    }

    let document = catch Document.load(fileName) { return {} }
    return try renderRichDocumentThumbnail(document.html, maxSide, colors: colors)
}

// Reads where a shortcut leads: Windows shell links and their equivalents on every desktop.
func viewerPlugin()->Viewer.Plugin
{
    with var result: #returntype
    {
        .key          = "shortcut"
        .staticName   = "Shortcut"
        .resolveName  = func()->string => texts().ui_Name
        .attach       = ref registerTexts
        .iconAtlas    = viewerIcons()
        .iconIndex    = cast(s32, ViewerIcons.Shortcut)
        .create       = ref createViewer
        .probe        = func(content: Viewer.ProbeContent)->bool => isShellLink(content.head)
        .thumbnail    = ref loadThumbnail
        .textual      = true
        .smokeFixture = "lnk/field-notes.lnk"
        .addSelectors([".lnk", ".url", ".website", ".desktop", ".webloc", ".inetloc", ".fileloc"])
    }

    return result
}

alias Panel = RichDocumentPage!{Document}

// Replaces every `%NAME%` this computer defines by its value.
private func expandVariables(source: string)->String
{
    var result: #returntype
    var rest = source
    while rest.count
    {
        let start = Math.min(Utf8.indexOf(rest, '%'_rune), rest.count)
        result += rest[until start]
        if start == rest.count
        {
            break
        }

        let tail  = rest[start + 1 to]
        let end   = Math.min(Utf8.indexOf(tail, '%'_rune), tail.count)
        let value = end and end < tail.count ? Env.variable(tail[until end]) : String{}
        if value.isEmpty()
        {
            result += '%'_u8
            rest   = tail
            continue
        }

        result += value
        rest   = tail[end + 1 to]
    }

    return result
}

// Returns where the target is on this computer, or an empty text when it is not.
//
// Like Windows, it falls back on the path relative to the shortcut, so a folder moved or unpacked
// elsewhere with its shortcuts still leads to its files.
func locateTarget(document: *const Document)->String
{
    let path = expandVariables(document.targetPath())
    if Path.isRooted(path) and (File.exists(path) or Directory.exists(path))
    {
        return path
    }

    if document.relativePath.isEmpty()
    {
        return {}
    }

    var result: String = Path.directoryName(document.fileName) orelse ""
    for part in Tokenize.splitAny(document.relativePath, ['\\'_rune, '/'_rune])
    {
        switch part
        {
        case ".":  continue
        case "..": result = Path.directoryName(result) orelse ""
        default:   result = Path.combine(result, part)
        }
    }

    return File.exists(result) or Directory.exists(result) ? result : String{}
}

private func notify(page: *Panel, message, detail: string, tone: ToastTone)
{
    let notice = Toast.create(page, "scope.shortcut.notice")
    notice.show(message, detail, tone)
}

// Shows the target: an address in the browser, a file or a folder in Scope. Nothing is started.
private func openTarget(page: *Panel)
{
    let document = ref page.document
    if Env.isWebUrl(document.target)
    {
        page.sendCommand!{LinkOptions}(ViewerCommands.OpenLink, {url: document.target})
        return
    }

    let path = locateTarget(document)
    if path.isEmpty()
    {
        notify(page, texts().ui_NotFound, document.target, .Failure)
        return
    }

    let command = Directory.exists(path) ? ViewerCommands.Explore : ViewerCommands.Open
    page.sendCommand!{PathOptions}(command, {path: path})
}

private func describeLens(page: *Panel, entries: *Viewer.LensEntries)
{
    let strings = texts()
    entries.add(strings.cmd_OpenTarget, .OpenExternal, func|page|() { openTarget(page) }, disabled: not page.document.canOpenTarget(), bindId: OpenTargetCommand)
    entries.add(strings.cmd_CopyTarget,
                .Copy,
                func|page|()
                {
                    Clipboard.setString(page.document.target)
                    notify(page, texts().ui_Copied, page.document.target, .Done)
                },
                disabled: page.document.target.isEmpty(),
                bindId: CopyTargetCommand)
}

func createViewer(host: Viewer.Host)
{
    let view = Panel.create(host,
                            "scope.shortcut",
                            func()->string
                            {
                                return texts().ui_Preparing
                            },
                            func(_)->HtmlStyle
                            {
                                var style = HtmlStyle.theme()
                                style.maxContentWidth = 720
                                return style
                            },
                            withOutline: false)
    view.commandPrefix = "scope.shortcut."
    view.lensSource    = ref describeLens
    view.languageHtml  = func(document)->string
    {
        document.writePage()
        return document.html
    }

    view.linkHandler = func|view|(_, url)->bool
    {
        if url == TargetAddress
        {
            view.sendCommandEvent(OpenTargetCommand)
        }

        return true
    }

    host.setLensSource(func|view|(entries) { view.describeLens(entries) })
}
