#global internal
#global namespace Viewers.XmlTree

using Core, Gui

struct Panel
{
    using wnd: Wnd

    late
    {
        toggle:  *IconButton
        section: *SectionLabel
        status:  *Label
        path:    *Label
        list:    *ListCtrl
        reveal:  func||(u64, u64)
    }

    load:      Viewer.BackgroundLoad!{Document}
    fileName:  String
    document:  Document
    failure:   Viewer.FailureDiagnostic
    rows:      Array!{*ListLine}
    selected:  u64 = Swag.U64.Max
    requested: bool
}

private impl IWnd for Panel
{
    mtd impl onTaskEvent(evt: *TaskEvent)
    {
        if not .load.claim(evt)
        {
            evt.accepted = false
            return
        }

        .failure = .load.finishDiagnostic(ref .document)
        if .failure.kind == .None
        {
            .publishRows()
        }

        .refreshStatus()
    }

    mtd impl onNotifyEvent(evt: *NotifyEvent)
    {
        if evt.kind == .LanguageChanged
        {
            .section.setText(texts().ui_Structure)
            .toggle.toolTip = texts().ui_Structure
            .refreshStatus()
            .showPath()
        }

        evt.accepted = false
    }
}

impl Panel
{
    func create(host: Viewer.Host, reveal: func||(u64, u64))->*Panel
    {
        registerTexts(host.application())
        let theme = host.contentParent().theme()
        let side  = host.createSidePanel(328,
                                         theme.icon(.Outline, themeActionIconSize(ref theme.metrics)),
                                         texts().ui_Structure,
                                         floatingSurface: false,
                                         placement: .Left)
        side.toggle.id = OutlineToggleId

        with let result = Wnd.create!{Panel}(side.content, "scope.xml.structure")
        {
            .dockStyle       = .Center
            .backgroundStyle = .Transparent
            .padding         = {0, 8, 8, 8}
            .toggle          = side.toggle
            .reveal          = reveal
            .fileName        = host.fileName()
        }

        let size = themeCompactButtonSize(result.themeMetrics())
        with result.section = SectionLabel.create(result, texts().ui_Structure, {0, 0, 0, size})
        {
            .dockStyle = .Top
        }

        with result.status = Label.create(result, texts().ui_Preparing, {}, null, .WordWrap | .AutoHeight | .SecondaryText)
        {
            .dockStyle = .Top
            .margin.y  = 8
        }

        with result.path = Label.create(result, "", {}, "scope.xml.path", .WordWrap | .AutoHeight | .SecondaryText)
        {
            .dockStyle = .Top
            .margin.y  = 8
            .hide()
        }

        with result.list = ListCtrl.createSimple(result, {}, "scope.xml.tree")
        {
            .dockStyle       = .Center
            .margin.y        = 8
            .backgroundStyle = .Transparent
            .listView.backgroundStyle = .Transparent
            .setFirstColumnIconMargin(false)
            .setIndentWidth(12)
            .updateFlags(.HotTrack | .Ellipsis)
            .sigSelectionChanged += func|panel = result|(list)
            {
                let line = list.selectedLine()
                panel.selectElement(line ? cast(u64, line.userData0) - 1 : Swag.U64.Max)
            }
        }

        result.toggle.sigCheckedChanged += func|panel = result|(button)
        {
            if button.isChecked and not panel.requested
            {
                panel.requested = true
                panel.load.start(panel.fileName, ref Document.load, panel)
            }
        }

        return result
    }

    mtd retire()->bool => .load.retire()

    mtd describeLens(entries: *Viewer.LensEntries)
    {
        if not .requested
        {
            return
        }

        let hasSelection = .selected < .document.elements.count
        entries.add(texts().ui_CopyElement,
                    .Copy,
                    func|panel = me|() { Clipboard.setString(panel.document.source(panel.selected)) },
                    disabled: not hasSelection,
                    bindId: "scope.xml.copyElement")
        entries.add(texts().ui_CopyPath,
                    .Copy,
                    func|panel = me|() { Clipboard.setString(panel.document.path(panel.selected, qualified: true)) },
                    disabled: not hasSelection,
                    bindId: "scope.xml.copyPath")
    }

    private mtd refreshStatus()
    {
        if not .requested or .load.isPending()
        {
            .status.setText(texts().ui_Preparing)
            .status.show()
        }
        else if .failure.kind != .None
        {
            .status.setText(.failure.text())
            .status.show()
        }
        else
        {
            .status.hide()
        }
    }

    private mtd selectElement(index: u64)
    {
        .selected = index
        .showPath()
        if index < .document.elements.count
        {
            let element = ref .document.elements[index]
            .reveal(element.nameStart, element.nameEnd - element.nameStart)
        }
    }

    private mtd showPath()
    {
        if .selected >= .document.elements.count
        {
            .path.hide()
            return
        }

        let path = .document.path(.selected)
        let uri  = .document.namespaceName(.selected)
        .path.setText(Format.toString("%\n%\n%\n%",
                                      texts().ui_Path,
                                      previewText(path),
                                      texts().ui_Namespace,
                                      uri.count ? previewText(uri) : String.from(texts().ui_NoNamespace)))
        .path.toolTip = previewText(path)
        .path.show()
    }

    private mtd publishRows()
    {
        .list.clear()
        .rows.clear()
        .rows.reserve(.document.elements.count)
        for ref element, index in .document.elements
        {
            let parent      = element.parent == Swag.U64.Max ? null : .rows[element.parent]
            let hasChildren = index + 1 < .document.elements.count and .document.elements[index + 1].parent == index
            var label       = previewText(.document.name(index))
            if not hasChildren and not element.summary.isEmpty()
            {
                label += "  "
                label += element.summary
            }

            let line = .list.createLine(label, parentLine: parent)
            line.level     = Math.min(line.level, 16)
            line.userData0 = cast(*void, index + 1)
            .rows.add(line)
        }

        .list.expand(.rows[0])
        .list.computeLayout()
    }
}
