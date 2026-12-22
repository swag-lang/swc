#global internal

using Core, Gui

// One plugin instance and every contribution the host owns with it.
struct ViewerSession
{
    view:                maybe *Wnd
    actions:             maybe *Wnd
    info:                maybe *Wnd
    commands:            maybe *Wnd
    sidePanelHost:       maybe *Wnd
    sidePanel:           maybe *Wnd
    sidePanelButton:     maybe *IconButton
    sidePanelItem:       maybe *SplitterItem
    revealMatch:         maybe Viewer.RevealSearchMatch
    searchBounds:        maybe Viewer.SearchMatchBounds
    clearSearch:         maybe Viewer.ClearSearch
    collectMatches:      maybe Viewer.CollectSearchMatches
    reportRegexSearch:   maybe Viewer.ReportRegexSearch
    filterSearch:        maybe Viewer.ApplySearchFilter
    describeSearch:      maybe Viewer.DescribeSearch
    prepareSearch:       maybe Viewer.PrepareSearch
    collectFileMatches:  maybe Viewer.CollectFileMatches
    fileEncoding:        maybe func||()->Text.Encoding
    useSearchMatches:    maybe Viewer.UseSearchMatches
    explainSearch:       maybe Viewer.ExplainSearch
    isLoading:           maybe Viewer.IsLoading
    needsLoadingOverlay: maybe Viewer.NeedsLoadingOverlay
    readLoadingProgress: maybe Viewer.ReadLoadingProgress
    waitingForReading:   bool
    retire:              maybe Viewer.Retire
    lensSource:          maybe Viewer.LensSource
    commandSource:       maybe Viewer.CommandSource
    describeInformation: maybe Viewer.DescribeInformation
    localInformation:    maybe Viewer.DescribeInformation
    details:             String
    failureReason:       String
    failureDiagnostic:   Viewer.FailureDiagnostic
    indexPause:          FileIndexPause
}

impl ViewerSession
{
    // The viewport still needs layout and its loading activities before it can be read.
    mtd holdReadingPresentation()
    {
        .waitingForReading = true
        .view!.disable()
    }

    mtd releaseReadingPresentation()
    {
        if .waitingForReading
        {
            .waitingForReading = false
            .view!.enable()
        }
    }

    // Creates one selected plugin and verifies the common session contract.
    mtd create(plugin: *const Viewer.Plugin, host: Viewer.Host) fail
    {
        if plugin.realtime and not host.isThumbnail()
        {
            .indexPause.acquire()
        }

        plugin.create(host)
        if .view and not .failureReason.isEmpty()
        {
            fail Errors.InvalidFormatError{}
        }

        if not .view and .failureReason.isEmpty()
        {
            fail Errors.InvalidFormatError{}
        }

        if not .view and (.actions or .info or .commands)
        {
            fail Errors.InvalidFormatError{}
        }
    }

    // Requests resource release and reports whether GUI destruction may proceed.
    mtd retireView()->bool
    {
        if not .view or not .retire
        {
            return true
        }

        if not .retire()
        {
            return false
        }

        .retire = null
        return true
    }

    // Turns a session that failed into the standard error surface in `parent` and keeps its failure.
    //
    // The windows the plugin had already created are destroyed first, so nothing it half-built
    // stays behind the explanation.
    mtd replaceWithFailure(parent: *Wnd)
    {
        var reason     = #move .failureReason
        var diagnostic = #move .failureDiagnostic
        .destroyWindows()
        deref me           = {}
        .failureReason     = #move reason
        .failureDiagnostic = #move diagnostic
        .view              = ViewerErrorView.fromDiagnostic(parent, .failureReason, ref .failureDiagnostic)
    }

    // Destroys every window the host created for this session, the document view last.
    //
    // The fields still name the destroyed windows afterwards; a caller that keeps the session
    // resets it before using it again.
    mtd destroyWindows()
    {
        .actions?.destroy()
        .info?.destroy()
        .commands?.destroy()
        .sidePanelButton?.destroy()
        .sidePanelHost?.destroy()
        .view?.destroy()
    }
}

// Implements the plugin API for one Swag Scope viewer instance.
struct ViewerPluginHost
{
    thumbnail:       bool = false
    embedded:        bool = false
    session:         *ViewerSession
    documentParent:  *Wnd
    sidePanelParent: *Wnd
    sideSplitter:    maybe *SplitterCtrl
    sidePaneIndex:   u32
    actionParent:    *Wnd
    infoParent:      *Wnd
    commandParent:   *Wnd
    sourceFileName:  string
    sourceContent:   maybe *const Array!{u8}
    pluginIcon:      Icon
    hostServices:    Viewer.HostServices
    window:          maybe *ViewerWindow
}

// The host clears the title strip. A panel with its own leading space can align to the document.
struct ViewerSidePanelHost
{
    using wnd:       Wnd
    alignToDocument: bool
    strip:           f32
    positioned:      bool
}

// The ground of a panel a viewer keeps beside its document, the same as the information's.
private struct ViewerPanelGround
{
    using wnd: Wnd
    fileName:  String
}

private impl IWnd for ViewerPanelGround
{
    mtd impl onPaint(evt: *PaintEvent)
    {
        InfoSheet.paintGround(me, evt.paintContext.painter, .clientRect(), InfoSheet.subjectHue(me, .fileName), docked: true)
    }
}

impl ViewerSidePanelHost
{
    mtd placeBelowStrip(height: f32)
    {
        .strip      = height
        .positioned = true
        .padding.y  = height + (.alignToDocument ? 0 : .themeMetrics().floating_Inset)
    }

    mtd setDocumentAlignment(enabled: bool)
    {
        if enabled == .alignToDocument
        {
            return
        }

        .alignToDocument = enabled
        if .positioned
        {
            .placeBelowStrip(.strip)
            .applyLayout()
        }
    }
}

// One group a viewer contributes to the information band, sized to what it actually shows.
//
// The band lays the general details and this group out as one right-aligned run, so a group
// that always answered the width its author reserved would push the general details left by
// the room it is not using. That width stays the maximum; the content decides the rest.
//
// A group may hold one reading that yields to the details: it stands, at its reserved width,
// only while the line has room for the details whole beside it. It starts out left out, so a
// host that gives the group a fixed lane never sees it.
struct ViewerInfoGroup
{
    using wnd: Wnd

    yielding: maybe *Label
    yielded:  bool = true
}

impl ViewerInfoGroup
{
    // Returns the room the reading that yields would take beside the group's controls.
    mtd yieldingWidth()->f32
    {
        if not .yielding
        {
            return 0
        }

        let width = .yielding.preferredSize.x
        return width > 0 ? width + .yielding.margin.x + .yielding.margin.z : 0
    }

    // Lets the reading that yields stand, or leaves it out.
    mtd setYielded(yielded: bool)
    {
        .yielded = yielded
        if .yielding
        {
            .yielding.show(not yielded and .yielding.preferredSize.x > 0)
        }
    }

    // Returns the most the group may take: the width its author reserved and, while it stands,
    // the reading that yields.
    mtd widthLimit()->f32 => .preferredSize.x + (.yielded ? 0 : .yieldingWidth())
}

impl IWnd for ViewerInfoGroup
{
    // The cells of the line of readings keep the gap of the chart, whatever the viewer set.
    mtd impl onLayout()
    {
        Viewer.spaceIconRow(me, tight: true)
    }

    mtd impl measureContent(available: Math.Point)->Math.Point
    {
        var result:     #returntype
        var horizontal: f32
        var center:     f32
        for child in .children where child.isLocallyVisible()
        {
            // The reading that yields keeps the room it reserved, words or none.
            if child == cast(maybe *Wnd, .yielding)
            {
                horizontal += .yieldingWidth()
                continue
            }

            // A control docked on a side keeps its own width whatever its words need.
            let size  = child.itf.measureContent(available)
            let side  = child.dockStyle == .Left or child.dockStyle == .Right
            let width = (side ? Math.max(size.x, child.position.width) : size.x) + child.margin.x + child.margin.z
            if side
            {
                horizontal += width
            }
            else
            {
                center = Math.max(center, width)
            }

            result.y = Math.max(result.y, size.y + child.margin.y + child.margin.w)
        }

        result.x = horizontal + center
        return result
    }
}

// A row of icons a viewer adds to the line of readings or to its floating bar.
//
// The host spaces its cells each time it is laid out, so every viewer's icons keep the one gap of the
// chart. See [[Viewer.spaceIconRow]].
struct ViewerIconGroup
{
    using wnd: Wnd
    inLine:    bool     // Standing on the line of readings, whose row is as wide as its content.
}

impl IWnd for ViewerIconGroup
{
    mtd impl onLayout()
    {
        Viewer.spaceIconRow(me, tight: .inLine)
    }

    // On the line of readings the row takes what its cells need; a floating bar is as wide as its
    // author made it.
    mtd impl measureContent(available: Math.Point)->Math.Point
    {
        if .inLine
        {
            return Viewer.measureIconRow(me, available)
        }

        return .wnd.IWnd.measureContent(available)
    }
}

private impl ViewerPluginHost
{
    mtd createGroup(parent: *Wnd, width: f32, inLine = false)->*Wnd
    {
        with let result = Wnd.create!{ViewerIconGroup}(parent, Math.Rectangle{0, 0, width, 36})
        {
            .backgroundStyle = .Transparent
            .preferredSize.x = width
            .inLine = inLine
        }

        return result
    }

    mtd createInfoWnd(parent: *Wnd, width: f32)->*Wnd
    {
        let result = Wnd.create!{ViewerInfoGroup}(parent, Math.Rectangle{0, 0, width, 36})
        result.backgroundStyle = .Transparent

        // The width the plugin asks for is the most this group may take, and the band shrinks the
        // group to what it shows. Recording it as the preferred size is what keeps the maximum
        // available after the first pass has already narrowed the group.
        result.preferredSize.x = width
        return result
    }
}

impl Viewer.Host for ViewerPluginHost
{
    mtd impl isThumbnail()->bool         => .thumbnail
    mtd impl isEmbedded()->bool          => .embedded
    mtd impl application()->*Application => .documentParent.app()
    mtd impl contentParent()->*Wnd       => .documentParent
    mtd impl fileName()->string          => .sourceFileName

    mtd impl contentBytes()->maybe [..] const u8
    {
        if let source = .sourceContent
        {
            return source.toSlice()
        }

        return null
    }

    mtd impl icon()->Icon => .pluginIcon
    mtd impl services()->Viewer.HostServices => .hostServices

    mtd impl createEmbedded(parent: *Wnd, readings: maybe *Wnd)->Viewer.Embedded
    {
        Swag.assert(.window != null, "embedded viewers need an application window")
        return EmbeddedViewer.create(parent, .window, readings)
    }

    mtd impl createActionGroup(width: f32)->*Wnd
    {
        Swag.assert(.session.actions == null)
        .session.actions = .createGroup(.actionParent, width, inLine: true)
        return .session.actions
    }

    mtd impl createInfoGroup(width: f32)->*Wnd
    {
        Swag.assert(.session.info == null)
        .session.info = .createInfoWnd(.infoParent, width)
        .session.info.style.addStyleSheetColors("label_TextLight $label_TextFaint")
        .session.info.computeStyle()
        return .session.info
    }

    mtd impl createYieldingReading(id: string)->*Label
    {
        if .infoParent is ViewerReadingLine as line
        {
            if let probe = line.probe
            {
                return probe
            }

            with let result = Label.create(line, "", {0, 0, 0, ViewerReadingLine.Height}, id, .SecondaryText)
            {
                .style.setFont(line.theme().createDefaultFontFs(12), .Regular)
                .setTextAlignment(.Left, .OpticalCenter)
            }

            line.probe = result
            return result
        }

        let group = assume cast(*ViewerInfoGroup, .session.info)
        Swag.assert(group.yielding == null)
        with let result = Label.create(group, "", {0, 0, 0, ViewerReadingLine.Height}, id, .SecondaryText)
        {
            .dockStyle = .Right
            .margin.x  = ViewerReadingLine.GroupSpacing
            .style.setFont(group.theme().createDefaultFontFs(12), .Regular)
            .setTextAlignment(.Left, .OpticalCenter)
            .hide()
        }

        group.yielding = result
        return result
    }

    mtd impl createCommandGroup(width: f32)->*Wnd
    {
        Swag.assert(.session.commands == null)
        .session.commands = .createGroup(.commandParent, width)
        return .session.commands
    }

    mtd impl createSidePanel(width: f32, icon: Icon, toolTip: string, ground = true, placement = Viewer.SidePanelPlacement.Right)->Viewer.SidePanel
    {
        Swag.assert(.session.sidePanelHost == null)
        Swag.assert(width > 0)

        let gutter     = .sidePanelParent.themeMetrics().floating_Inset
        var panelWidth = width
        if .window
        {
            let savedWidth = placement == .Left ? .window.leftPanelWidth : .window.rightPanelWidth
            if savedWidth > 0
            {
                panelWidth = savedWidth
            }
        }

        panelWidth = Math.clamp(panelWidth, ViewerWindow.RightPanelMinWidth, ViewerWindow.RightPanelMaxWidth)

        // A quiet panel stands away from the edges of the window; one with a ground fills its lane.
        with let lane = Wnd.create!{ViewerSidePanelHost}(.sidePanelParent, Math.Rectangle{0, 0, panelWidth + gutter, 0})
        {
            .dockStyle       = .None
            .backgroundStyle = .Transparent
            .padding         = ground ? {} : placement == .Left ? Math.Vector4{gutter, 0, 0, gutter} : Math.Vector4{0, 0, gutter, gutter}
            .alignToDocument = ground
            .hide()
        }

        .session.sidePanelHost = lane
        if ground
        {
            with let panel = Wnd.create!{ViewerPanelGround}(.session.sidePanelHost)
            {
                .dockStyle       = .Center
                .backgroundStyle = .Transparent
            }

            panel.fileName     = .sourceFileName
            .session.sidePanel = panel
        }
        else
        {
            with .session.sidePanel = Wnd.create!{Wnd}(.session.sidePanelHost)
            {
                .dockStyle       = .Center
                .backgroundStyle = .Transparent
                .padding         = Math.Vector4{12, 8, 0, 8}
            }
        }

        let actionSize = themeActionButtonSize(.infoParent.themeMetrics())
        with .session.sidePanelButton = IconButton.create(.infoParent, icon, Math.Rectangle{0, 0, actionSize, actionSize}, flags: .Toggle | .IconOnly)
        {
            .toolTip = toolTip
            .setCheckIndicator(.Frame)
            .hide()
        }

        if .sideSplitter
        {
            let splitter: *SplitterCtrl = .sideSplitter
            let paneIndex = placement == .Left ? 0 : .sidePaneIndex
            .session.sidePanelItem      = unwrap splitter.items[paneIndex]
            .session.sidePanelItem.size = panelWidth + gutter
            .session.sidePanelButton.sigCheckedChanged += func|target = splitter, paneIndex|(button)
            {
                target.setPaneVisible(paneIndex, button.isChecked)
                target.applyLayout()
                target.invalidate()
            }
        }
        else
        {
            .session.sidePanelHost.dockStyle = .Right
            let parent = .sidePanelParent
            let panel  = assume cast(*Wnd, .session.sidePanelHost)
            .session.sidePanelButton.sigCheckedChanged += func|parent, panel|(button)
            {
                panel.show(button.isChecked)
                parent.applyLayout()
                parent.invalidate()
            }
        }

        if .window
        {
            let window = .window
            .session.sidePanelButton.sigCheckedChanged += func|window|(button) { window?.sidePanelToggled(button) }
        }

        return Viewer.SidePanel{.session.sidePanel, .session.sidePanelButton}
    }

    mtd impl attachView(view: *Wnd)
    {
        Swag.assert(.session.view == null)
        .session.view = view
    }

    mtd impl setDetails(details: string)
    {
        .session.details = details
    }

    mtd impl setInformation(source: Viewer.DescribeInformation)
    {
        if .window and (not .embedded or .thumbnail)
        {
            let information = .window.information
            .session.localInformation    = source
            .session.describeInformation = func|information|(sheet) { information.present(sheet) }
        }
        else
        {
            .session.describeInformation = source
        }
    }

    mtd impl reject(reason: string)
    {
        Swag.assert(.session.view == null)
        .session.destroyWindows()
        .session.actions         = null
        .session.info            = null
        .session.commands        = null
        .session.sidePanelHost   = null
        .session.sidePanel       = null
        .session.sidePanelButton = null
        .session.failureReason   = reason
    }

    mtd impl setSearch(api: Viewer.SearchApi)
    {
        .session.revealMatch        = api.revealMatch
        .session.searchBounds       = api.matchBounds
        .session.clearSearch        = api.clear
        .session.collectMatches     = api.collectMatches
        .session.reportRegexSearch  = api.reportRegexSearch
        .session.filterSearch       = api.filter
        .session.describeSearch     = api.describe
        .session.prepareSearch      = api.prepare
        .session.collectFileMatches = api.collectFileMatches
        .session.fileEncoding       = api.fileEncoding
        .session.useSearchMatches   = api.useMatches
        .session.explainSearch      = api.explainSearch
    }

    mtd impl setLensSource(source: Viewer.LensSource)
    {
        .session.lensSource = source
    }

    mtd impl setCommandSource(source: Viewer.CommandSource)
    {
        .session.commandSource = source
    }

    mtd impl setLifecycle(api: Viewer.LifecycleApi)
    {
        .session.isLoading           = api.isLoading
        .session.needsLoadingOverlay = api.needsLoadingOverlay
        .session.readLoadingProgress = api.readLoadingProgress
        .session.retire              = api.retire
    }
}

// A reader with no visible commands gives the whole command-bar area back to the document.
func visibleViewerCommands(commands: maybe *Wnd)->maybe *Wnd
{
    if commands
    {
        for child in commands.children where child.isLocallyVisible()
        {
            return commands
        }
    }

    return null
}
