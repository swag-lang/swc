#global internal

using Core, Gui

// What a document opened by a link, or returned to, receives from the one left.
struct LinkArrival
{
    fileName:        String
    section:         String     // Fragment to show, without its `#`.
    markdownHistory: Viewer.History!{u64}     // Places left inside a Markdown document.
    htmlHistory:     Viewer.History!{Viewers.Html.PageVisit}     // Pages left inside an HTML document.
}

// A document left by following a link, and how it was being read.
struct LinkVisit
{
    arrival: LinkArrival
    reading: ViewerReadingState
}

private var g_LinkArrival: LinkArrival

// Hands over what awaits the document `fileName`. Whatever awaited another document is forgotten.
func takeLinkArrival(fileName: string)->LinkArrival
{
    let arrival = #move g_LinkArrival
    g_LinkArrival = {}
    return Path.equals(arrival.fileName, fileName) ? arrival : LinkArrival{}
}

// Returns the fragment of a document link, without its `#`.
func linkSection(url: string)->string
{
    let hash = Utf8.indexOf(url, '#'_rune)
    return hash == Swag.U64.Max ? "" : url[hash + 1 to]
}

// Asks the window around `view` to follow a link to the existing file `path`.
func sendDocumentLink(view: *Wnd, path, section: string)
{
    let file = Format.toString("--path=%", path)
    let part = Format.toString("--section=%", section)
    view.sendCommandEvent(ViewerCommands.OpenLink, [file.toString(), part.toString()])
}

impl ViewerWindow
{
    // Replaces the document with the file a link of it names, and keeps the way back.
    mtd followDocumentLink(path, section: string)
    {
        var history = #move .linkHistory

        // A new jump starts a new branch inside the document left as well.
        var visit = .linkVisit()
        visit.arrival.markdownHistory.forwardVisits.clear()
        visit.arrival.htmlHistory.forwardVisits.clear()
        history.visit(visit)

        .queueFile(path, viewerVisit: true)
        .linkHistory  = #move history
        g_LinkArrival = {fileName: path, section: section}
    }

    // Returns to the document a followed link left, or undoes that return.
    mtd stepLinkHistory(direction: s32)
    {
        if not .linkHistory.canGo(direction)
        {
            return
        }

        let current = .linkVisit()
        var visit   = direction < 0 ? .linkHistory.back(current) : .linkHistory.forward(current)
        .readingState = #move visit.reading
        .readingState.useSavedViewer = not .readingState.viewer.isEmpty()
        g_LinkArrival = #move visit.arrival
        .queueFile(g_LinkArrival.fileName, remember: false, preserveReading: true, viewerVisit: true)
    }

    // Names the command of the viewer in use that steps its own history, or nothing when it cannot.
    private mtd viewerStep(direction: s32)->String
    {
        if .activeChoiceIndex >= .choices.count
        {
            return {}
        }

        let id       = Format.toString("scope.%.%", .choices[.activeChoiceIndex].key, direction < 0 ? "back" : "forward")
        var commands = .resolveViewerCommand(id.toString())
        let state    = commands.commandState(id.toString())
        return state.accepted and not state.disabled ? id : String{}
    }

    // Reports whether the reader left a place in this document, or a document, in that direction.
    mtd canStepReading(direction: s32)->bool
        => not .isExploring() and (.linkHistory.canGo(direction) or not .viewerStep(direction).isEmpty())

    // Steps through the places left in this document, then through the documents left by links.
    mtd stepReading(direction: s32)
    {
        let id = .viewerStep(direction)
        if id.isEmpty()
        {
            .stepLinkHistory(direction)
            return
        }

        .sendCommandEvent(id.toString())
    }

    private mtd linkVisit()->LinkVisit
    {
        var result: #returntype
        result.arrival.fileName = .currentFile
        if .activeChoiceIndex >= .instances.count or not .instances[.activeChoiceIndex].view
        {
            return result
        }

        let session = ref .instances[.activeChoiceIndex]
        let key     = .choices[.activeChoiceIndex].key
        result.reading.capture(session, key, .searchBox.text())
        result.reading.captureSearchSettings(me)
        if session.view is Viewers.Html.Panel as page
        {
            result.arrival.htmlHistory = page.history
            if not page.displaysSourceFile()
            {
                // A page reached inside the viewer is the one to return to, not the file first opened.
                result.arrival.fileName = page.view.sourceFileName()
                result.reading.captureHtmlPage(page)
            }
        }
        else if key == "markdown" and session.info
        {
            result.arrival.markdownHistory = assume cast(*Viewers.MarkdownText.ZoomButton, session.info.children[0]).history
        }

        return result
    }

    // The side buttons of a mouse ask for what the history keys do.
    mtd routeHistoryButton(evt: *MouseEvent)->bool
    {
        if evt.kind != .Pressed or (evt.button != .XButton1 and evt.button != .XButton2)
        {
            return false
        }

        let back   = evt.button == .XButton1
        let target = evt.target
        var key    = KeyEvent{kind: .Pressed, key: back ? .Left : .Right, modifiers: .Alt}
        if target
        {
            target.sendEvent(ref key)
        }
        else
        {
            key.accepted = false
        }

        if not key.accepted
        {
            .sendCommandEvent(back ? ViewerCommands.Back : ViewerCommands.Forward)
        }

        return true
    }
}
