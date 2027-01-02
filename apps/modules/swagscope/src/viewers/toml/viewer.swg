#global internal
#global namespace Viewers.TomlTree

using Core, Gui

private const StructureCommand = "scope.toml.goToEntry"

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
        detail:  *Label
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
            .showDetail()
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
        with let result = Wnd.create!{Panel}(side.content, "scope.toml.structure")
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

        with result.detail = Label.create(result, "", {}, "scope.toml.detail", .WordWrap | .AutoHeight | .SecondaryText)
        {
            .dockStyle = .Top
            .margin.y  = 8
            .hide()
        }

        with result.list = ListCtrl.createSimple(result, {}, "scope.toml.tree")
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
                    panel.selectEntry(Swag.U64.Max)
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
                                           panel.selectEntry(index)
                                           revealStructureRow(panel.list, panel.rows[index])
                                       }
                                   },
                                   disabled: .rows.isEmpty(),
                                   argumentHelp: "Use index: with the one-based number of the row to select. Without it the selected row is used.",
                                   argumentType: StructureOptions)

        let selected = .selected < .document.entries.count
        entries.add(texts().ui_CopyPath,
                    .Copy,
                    func|panel = me|() { Clipboard.setString(panel.document.entries[panel.selected].path) },
                    disabled: not selected,
                    bindId: "scope.toml.copyPath")
        entries.add(texts().ui_CopyValue,
                    .Copy,
                    func|panel = me|() { Clipboard.setString(panel.document.value(panel.selected)) },
                    disabled: not selected or .document.entries[.selected].kind == .Table,
                    bindId: "scope.toml.copyValue")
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
            let message = .failure.detail.isEmpty() ? .failure.text() : .failure.detail
            .status.setText(message)
            .status.show()
        }
        else if .rows.isEmpty()
        {
            .status.setText(texts().ui_Empty)
            .status.show()
        }
        else
        {
            .status.hide()
        }
    }

    private mtd selectEntry(index: u64)
    {
        .selected = index
        .showDetail()
        if index < .document.entries.count
        {
            let entry = ref .document.entries[index]
            let table = entry.kind == .Table
            let start = table ? entry.keyStart : entry.valueStart
            let end   = table ? entry.keyEnd : entry.valueEnd
            .reveal(start, end - start)
        }
    }

    private mtd showDetail()
    {
        if .selected >= .document.entries.count
        {
            .detail.hide()
            return
        }

        let entry = ref .document.entries[.selected]
        var label = Format.toString("%\n%\n%", texts().ui_Path, previewText(entry.path), kindText(entry.kind))
        if entry.kind != .Table
        {
            label += '\n'
            label += previewText(.document.value(.selected))
        }

        .detail.setText(label)
        .detail.toolTip = safeMediaText(entry.path)
        .detail.show()
    }

    private mtd publishRows()
    {
        .rows.reserve(.document.entries.count)
        for ref entry, index in .document.entries
        {
            let parent = entry.parent == Swag.U64.Max ? null : .rows[entry.parent]
            var label  = previewText(.document.spelling(entry.keyStart, entry.keyEnd))
            if entry.element != Swag.U64.Max
            {
                label += Format.toString(" [%]", entry.element)
            }

            let line   = .list.createLine(label, parentLine: parent)
            line.level     = Math.min(line.level, 16)
            line.userData0 = cast(*void, index + 1)
            .rows.add(line)
        }

        if not .rows.isEmpty()
        {
            .list.expand(.rows[0])
        }

        .list.computeLayout()
    }
}

private func previewText(value: string)->String
{
    const Limit = 160
    if value.count <= Limit
    {
        return safeMediaText(value)
    }

    var end = Limit
    while cast(u8, value[end]) & 0xC0 == 0x80
    {
        end -= 1
    }

    var result = safeMediaText(value[until end])
    result += "…"
    return result
}
