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

    load:              Viewer.BackgroundLoad!{Document}
    fileName:          String
    document:          Document
    failure:           Viewer.FailureDiagnostic
    rows:              Array!{*ListLine}
    selected:          u64 = Swag.U64.Max
    selectedAttribute: u64 = Swag.U64.Max
    requested:         bool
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
            .setTextAlignment(.Left, .Top)
            .updateFlags(.Ellipsis)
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
                if line and line.userData1
                {
                    panel.selectAttribute(cast(u64, line.userData1) - 1)
                }
                else
                {
                    panel.selectElement(line ? cast(u64, line.userData0) - 1 : Swag.U64.Max)
                }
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

        let hasElement   = .selected < .document.elements.count
        let hasAttribute = .selectedAttribute < .document.attributes.count
        if hasAttribute
        {
            entries.add(texts().ui_CopyAttribute,
                        .Copy,
                        func|panel = me|() { Clipboard.setString(panel.document.attributeSource(panel.selectedAttribute)) },
                        bindId: "scope.xml.copyAttribute")
            entries.add(texts().ui_CopyAttributeValue,
                        .Copy,
                        func|panel = me|() { Clipboard.setString(panel.document.attributeValue(panel.selectedAttribute)) },
                        bindId: "scope.xml.copyAttributeValue")
        }
        else
        {
            entries.add(texts().ui_CopyElement,
                        .Copy,
                        func|panel = me|() { Clipboard.setString(panel.document.source(panel.selected)) },
                        disabled: not hasElement,
                        bindId: "scope.xml.copyElement")
        }

        entries.add(texts().ui_CopyPath,
                    .Copy,
                    func|panel = me|() { Clipboard.setString(panel.selectedPath(qualified: true)) },
                    disabled: not hasElement and not hasAttribute,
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
        .selectedAttribute = Swag.U64.Max
        .showPath()
        if index < .document.elements.count
        {
            let element = ref .document.elements[index]
            .reveal(element.nameStart, element.nameEnd - element.nameStart)
        }
    }

    private mtd selectAttribute(index: u64)
    {
        .selected = Swag.U64.Max
        .selectedAttribute = index
        .showPath()
        let attribute = ref .document.attributes[index]
        .reveal(attribute.nameStart, attribute.nameEnd - attribute.nameStart)
    }

    private mtd const selectedPath(qualified = false)->String
    {
        if .selectedAttribute < .document.attributes.count
        {
            return .document.attributePath(.selectedAttribute, qualified)
        }

        return .document.path(.selected, qualified)
    }

    private mtd showPath()
    {
        let hasAttribute = .selectedAttribute < .document.attributes.count
        if not hasAttribute and .selected >= .document.elements.count
        {
            .path.hide()
            return
        }

        let path = .selectedPath()
        let uri  = hasAttribute ? .document.attributeNamespace(.selectedAttribute) : .document.namespaceName(.selected)
        var label = Format.toString("%\n%\n%\n%",
                                    texts().ui_Path,
                                    previewText(path),
                                    texts().ui_Namespace,
                                    uri.count ? previewText(uri) : String.from(texts().ui_NoNamespace))
        if hasAttribute
        {
            let value = .document.attributeValue(.selectedAttribute)
            label += Format.toString("\n%\n%", texts().ui_AttributeValue,
                                     value.count ? previewText(value) : String.from(texts().ui_EmptyValue))
        }

        .path.setText(label)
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

            for item in element.firstAttribute until element.firstAttribute + element.attributeCount
            {
                let label = Format.toString("@%", previewText(.document.attributeName(item)))
                let attributeLine = .list.createLine(label, parentLine: line)
                attributeLine.level     = Math.min(attributeLine.level, 16)
                attributeLine.userData1 = cast(*void, item + 1)
            }
        }

        .list.expand(.rows[0])
        .list.computeLayout()
    }
}
