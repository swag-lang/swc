#global internal
#global namespace Viewers.Html

using Core, Gui

// A place the reader left: a page, and the passage being read in it.
struct PageVisit
{
    fileName: String
    position: HtmlReadingPosition
}

impl Panel
{
    internal mtd currentVisit()->PageVisit => {String.from(.view.sourceFileName()), .view.readingPosition()}

    // Follows a link of the page. A local page and a fragment open here and can be returned to;
    // another kind of local file opens in its own viewer. The rest is left to the host.
    internal mtd followLink(url: string)->bool
        where ends .children
        where ends any Application
    {
        let target = .view.localLinkFile(url)
        if not target.isEmpty() and not .isPage(target.toString())
        {
            if not File.exists(target.toString())
            {
                .reportMissing(target.toString())
                return true
            }

            sendDocumentLink(me, target, linkSection(url))
            return true
        }

        let previous = .currentVisit()
        if .view.followLink(url)
        {
            .leavePlace(previous)
            return true
        }

        if target.isEmpty()
        {
            return false
        }

        // A folder without an index page is shown in Explorer.
        let folder = Path.directoryName(target) orelse ""
        if Path.fileName(target) == "index.html" and Directory.exists(folder)
        {
            .sendCommand!{PathOptions}(ViewerCommands.Explore, {path: folder})
            return true
        }

        .reportMissing(target.toString())
        return true
    }

    // Reports whether a local destination is another page. A name without an extension is one.
    private func isPage(fileName: string)->bool
    {
        switch Path.lowercaseExtension(fileName).toString()
        {
        case "", ".htm", ".html", ".shtml", ".xht", ".xhtml": return true
        default: return false
        }
    }

    private mtd reportMissing(fileName: string)
    {
        if not .linkNotice
        {
            .linkNotice = Toast.create(me, "scope.html.linkNotice")
        }

        .linkNotice.show(texts().ui_LinkMissing, Path.fileName(fileName) orelse fileName, .Failure)
    }

    // Remembers a place the reader has just left, unless the jump ended where it started.
    internal mtd leavePlace(previous: PageVisit)
    {
        let current = .currentVisit()
        if current.fileName != previous.fileName or
           current.position.sourceByteOffset() != previous.position.sourceByteOffset() or
           current.position.decodedTextOffset() != previous.position.decodedTextOffset()
        {
            .history.visit(previous)
        }
    }

    internal mtd goBack()
    {
        if .history.canGoBack()
        {
            .showVisit(.history.back(.currentVisit()))
        }
    }

    internal mtd goForward()
    {
        if .history.canGoForward()
        {
            .showVisit(.history.forward(.currentVisit()))
        }
    }

    private mtd showVisit(visit: PageVisit)
    {
        if not Path.equals(visit.fileName.toString(), .view.sourceFileName())
        {
            .view.openFile(visit.fileName.toString(), visit.position)
            return
        }

        discard .view.restoreReadingPosition(visit.position)
    }

    internal mtd handleHistoryKey(evt: *const KeyEvent)->bool
    {
        // Without a page of its own left, the key returns to the document a link came from.
        let direction = Viewer.historyKeyDirection(evt)
        if not direction or not .history.canGo(direction)
        {
            return false
        }

        .sendCommandEvent(direction < 0 ? "scope.html.back" : "scope.html.forward")
        return true
    }
}
