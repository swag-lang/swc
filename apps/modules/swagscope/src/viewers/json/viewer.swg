#global internal
#global namespace Viewers.JsonTree

using Core, Gui

// Exposes a file's indexed JSON beside its source.
private const StructureCommand = "scope.json.goToNode"

private struct StructureOptions
{
    #[CommandLine.ArgParams(help: "Number of the row, from 1. Without it, the selected row is used.")]
    index: u64
}

#[Swag.ReflectPublic]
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
    mtd impl onCommandEvent(evt: *CommandEvent)
    {
        evt.accepted = evt.id == StructureCommand and
                       Viewer.executeCommand(func|panel = me|(entries) { panel.describeLens(entries) }, .theme(), evt)
    }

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
            .showPointer()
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
                                         ground: false,
                                         placement: .Left)
        side.toggle.id = OutlineToggleId

        with let result = Wnd.create!{Panel}(side.content, "scope.json.structure")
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

        with result.path = Label.create(result, "", {}, "scope.json.pointer", .WordWrap | .AutoHeight | .SecondaryText)
        {
            .dockStyle = .Top
            .margin.y  = 8
            .hide()
        }

        with result.list = ListCtrl.createSimple(result, {}, "scope.json.tree")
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
                if not line
                {
                    panel.selectNode(Swag.U64.Max)
                }
                else if cast(u64, line.userData0) - 1 != panel.selected
                {
                    panel.sendCommand!{StructureOptions}(StructureCommand, {index: cast(u64, line.userData0)})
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

    // Copies the original spelling, including quotes, escape sequences and decimal notation.
    mtd describeLens(entries: *Viewer.LensEntries)
        where entries.invoke keeps me
    {
        if not .requested
        {
            return
        }

        entries.addArgumentCommand(StructureCommand,
                                   appStrings().cmd_GoToStructure,
                                   .GoTo,
                                   func|panel = me|(arguments)
                                   {
                                       var options: StructureOptions
                                       let parsed = catch Commands.parse(ref options, arguments)
                                       {
                                           return
                                       }
                                       let index  = parsed.isSet(ref options.index) ? (options.index ? options.index - 1 : Swag.U64.Max) :
                                   panel.selected == Swag.U64.Max ? 0 : panel.selected
                                       if index < panel.rows.count
                                       {
                                           panel.selectNode(index)
                                           revealStructureRow(panel.list, panel.rows[index])
                                       }
                                   },
                                   disabled: .rows.isEmpty(),
                                   argumentHelp: "Use index: with the one-based number of the row to select. Without it the selected row is used.",
                                   argumentType: StructureOptions)

        let hasSelection = .selected < .document.nodes.count
        entries.add(texts().ui_CopyValue,
                    .Copy,
                    func|panel = me|() { Clipboard.setString(panel.document.value(panel.selected)) },
                    disabled: not hasSelection,
                    bindId: "scope.json.copyValue")
        entries.add(texts().ui_CopyPointer,
                    .Copy,
                    func|panel = me|() { Clipboard.setString(panel.document.pointer(panel.selected)) },
                    disabled: not hasSelection,
                    bindId: "scope.json.copyPointer")
    }

    mtd refreshStatus()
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

    mtd selectNode(index: u64)
    {
        .selected = index
        .showPointer()
        if index < .document.nodes.count
        {
            let node   = ref .document.nodes[index]
            let start  = node.keyEnd ? node.keyStart : node.start
            let length = node.keyEnd ? node.keyEnd - node.keyStart : 1
            .reveal(.document.bom + start, length)
        }
    }

    private mtd showPointer()
    {
        if .selected >= .document.nodes.count
        {
            .path.hide()
            return
        }

        let pointer = .document.pointer(.selected)
        .path.setText(Format.toString("%\n%", texts().ui_Pointer, pointer.isEmpty() ? String.from(texts().ui_Root) : previewText(pointer)))
        .path.toolTip = previewText(pointer)
        .path.show()
    }

    private mtd publishRows()
    {
        .list.clear()
        .rows.clear()
        .rows.reserve(.document.nodes.count)
        for ref node, index in .document.nodes
        {
            let parent = node.parent == Swag.U64.Max ? null : .rows[node.parent]
            let line   = .list.createLine(.rowText(index, node), parentLine: parent)
            line.level     = Math.min(line.level, 16)
            line.userData0 = cast(*void, index + 1)
            .rows.add(line)
        }

        // Make a chain of single children immediately readable, then expose its first branches.
        if .rows.count
        {
            var line = .rows[0]
            .list.expand(line)
            while line.lines.count == 1
            {
                line = unwrap line.lines[0]
                .list.expand(line)
            }
        }

        .list.computeLayout()
    }

    private mtd rowText(index: u64, node: *const Serialization.Read.JsonNode)->String
    {
        var result: String
        if node.keyEnd
        {
            result = previewText(.document.spelling(node.keyStart, node.keyEnd))
            result += " "
        }
        else if node.parent != Swag.U64.Max
        {
            result = Format.toString("[%] ", node.ordinal)
        }

        let hasChildren = index + 1 < .document.nodes.count and .document.nodes[index + 1].parent == index
        if node.kind == .Object
        {
            result += hasChildren ? "{…}" : "{}"
        }
        else if node.kind == .Array
        {
            result += hasChildren ? "[…]" : "[]"
        }
        else
        {
            result += previewText(.document.value(index))
        }

        return result
    }
}
