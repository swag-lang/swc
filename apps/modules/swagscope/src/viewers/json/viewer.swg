#global internal
#global namespace Viewers.JsonTree

using Core, Gui

// Exposes a file's indexed JSON beside its source.
private const StructureCommand = "scope.json.goToNode"

private const FilterCommand  = "scope.json.filterTree"
private const PointerCommand = "scope.json.revealPointer"

private struct StructureOptions
{
    #[CommandLine.ArgParams(help: "Number of the row, from 1. Without it, the selected row is used.")]
    index: u64
}

private struct FilterOptions
{
    #[CommandLine.ArgParams(help: "Text a name or a value must contain. Empty shows the whole tree.")]
    text: String
}

private struct PointerOptions
{
    #[CommandLine.ArgParams(help: "RFC 6901 JSON Pointer, such as /items/0/name. Empty is the root.")]
    pointer: String
}

// What the last search or jump has to say, kept as data so a language change rewords it.
private enum Notice
{
    None
    NoMatch
    PointerInvalid
    PointerMissing
    PointerAmbiguous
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
        search:  *EditBox
        list:    *ListCtrl
        reveal:  func||(u64, u64)
    }

    load:      Viewer.BackgroundLoad!{Document}
    fileName:  String
    document:  Document
    failure:   Viewer.FailureDiagnostic
    rows:      Array!{maybe *ListLine}     // One per indexed row, null while the filter hides it.
    selected:  u64 = Swag.U64.Max
    filter:    String
    notice:    Notice
    matches:   u64
    requested: bool
    marking:   bool
}

private impl IWnd for Panel
{
    mtd impl onCommandEvent(evt: *CommandEvent)
    {
        evt.accepted = (evt.id == StructureCommand or evt.id == FilterCommand or evt.id == PointerCommand) and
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
            .search.setPlaceholder(texts().ui_Filter)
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

        with result.search = EditBox.create(result, "", Math.Rectangle{0, 0, 0, size}, "scope.json.filter")
        {
            .dockStyle = .Top
            .margin.y  = 8
            .setIcon(theme.icon(.Search, themeRowIconSize(ref theme.metrics)))
            .setPlaceholder(texts().ui_Filter)
            .updateFlags(.ClearButton)
            .hide()
            .sigTextChanged += func|panel = result|(edit) { panel.sendCommand!{FilterOptions}(FilterCommand, {text: String.from(edit.text())}) }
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
                if panel.marking
                {
                    return
                }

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
                                           panel.showNode(index)
                                       }
                                   },
                                   disabled: .rows.isEmpty(),
                                   argumentHelp: "Use index: with the one-based number of the row to select. Without it the selected row is used.",
                                   argumentType: StructureOptions)

        entries.addArgumentCommand(FilterCommand,
                                   texts().ui_FilterTree,
                                   .Search,
                                   func|panel = me|(arguments)
                                   {
                                       var options: FilterOptions
                                       let parsed = catch Commands.parse(ref options, arguments)
                                       {
                                           return
                                       }
                                       if parsed.isSet(ref options.text)
                                       {
                                           panel.setFilter(options.text)
                                       }
                                   },
                                   disabled: .document.nodes.isEmpty(),
                                   list: false,
                                   argumentHelp: "Use text: with text that names or values must contain, ignoring case. An empty text shows the whole tree.",
                                   argumentType: FilterOptions)

        entries.addArgumentCommand(PointerCommand,
                                   texts().ui_RevealPointer,
                                   .GoTo,
                                   func|panel = me|(arguments)
                                   {
                                       var options: PointerOptions
                                       let parsed = catch Commands.parse(ref options, arguments)
                                       {
                                           return
                                       }
                                       if parsed.isSet(ref options.pointer)
                                       {
                                           panel.revealPointer(options.pointer)
                                       }
                                   },
                                   disabled: .document.nodes.isEmpty(),
                                   list: false,
                                   argumentHelp: "Use pointer: with an RFC 6901 JSON Pointer such as /items/0/name. An empty pointer is the root.",
                                   argumentType: PointerOptions)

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
        else if .notice != .None
        {
            var message: String
            switch .notice
            {
            case .NoMatch:          message = String.from(texts().ui_NoMatch)
            case .PointerInvalid:   message = String.from(texts().ui_PointerInvalid)
            case .PointerMissing:   message = String.from(texts().ui_PointerMissing)
            case .PointerAmbiguous: message = Format.toString(texts().ui_PointerAmbiguous, .matches)
            case .None:             break
            }

            .status.setText(message)
            .status.show()
        }
        else
        {
            .status.hide()
        }

        .search.show(not .rows.isEmpty())
        .applyLayout()
    }

    // Shows only the rows whose name or value matches, with the containers above them.
    mtd setFilter(filter: string)
    {
        if .search.text() != filter
        {
            .search.setText(filter)
        }

        if .filter == filter
        {
            return
        }

        .filter = String.from(filter)
        .listRows()
        .refreshStatus()
    }

    // Selects a row and opens its ancestors, clearing a filter that hides it.
    mtd showNode(index: u64)
    {
        if not .rows[index]
        {
            .setFilter("")
        }

        .selectNode(index)
        revealStructureRow(.list, unwrap .rows[index])
    }

    mtd revealPointer(pointer: string)
    {
        let found = .document.resolve(pointer)
        .matches = found.count
        .notice  = .None
        if pointer.count and pointer[0] != '/'
        {
            .notice = .PointerInvalid
        }
        else if found.isEmpty()
        {
            .notice = .PointerMissing
        }
        else
        {
            .showNode(found[0])
            if found.count > 1
            {
                .notice = .PointerAmbiguous
            }
        }

        .refreshStatus()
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
        .listRows()
    }

    // Creates the rows the filter keeps. A filtered tree opens every branch it keeps.
    private mtd listRows()
    {
        .marking = true
        defer .marking = false
        .list.clear()
        .rows.clear()
        .rows.resize(.document.nodes.count)
        var kept: Array!{bool}
        if not .filter.isEmpty()
        {
            kept = .document.matching(.filter)
        }

        var first: maybe *ListLine
        for ref node, index in .document.nodes
        {
            if not kept.isEmpty() and not kept[index]
            {
                continue
            }

            let parent = node.parent == Swag.U64.Max ? null : .rows[node.parent]
            let line   = .list.createLine(.rowText(index, node), parentLine: parent)
            line.level     = Math.min(line.level, 16)
            line.userData0 = cast(*void, index + 1)
            .rows[index]   = line
            first          = first orelse line
        }

        .notice = .filter.isEmpty() or first ? Notice.None : .NoMatch
        if not kept.isEmpty()
        {
            for line in .rows where line
            {
                if line!.lines.count
                {
                    .list.expand(unwrap line)
                }
            }
        }
        else if first
        {
            // Make a chain of single children immediately readable, then expose its first branches.
            var line = first
            .list.expand(line)
            while line.lines.count == 1
            {
                line = unwrap line.lines[0]
                .list.expand(line)
            }
        }

        .list.computeLayout()
        if .selected < .rows.count and .rows[.selected]
        {
            revealStructureRow(.list, unwrap .rows[.selected])
        }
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
