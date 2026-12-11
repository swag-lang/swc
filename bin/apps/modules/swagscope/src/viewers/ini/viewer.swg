#global internal
#global namespace Viewers.IniTree

using Core, Gui

struct Panel
{
    using wnd: Wnd

    late
    {
        outline: *DocumentOutline
        detail:  *Label
        reveal:  func||(u64, u64)
    }

    load:      Viewer.BackgroundLoad!{Document}
    document:  Document
    fileName:  String
    identity:  String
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

        let failure = .load.finishDiagnostic(ref .document)
        if failure.kind != .None
        {
            .outline.failure = failure.detail.isEmpty() ? failure.text() : failure.detail
            .outline.refresh()
            return
        }

        if not .verifySource()
        {
            return
        }

        var headings: Array!{DocumentHeading}
        headings.reserve(.document.entries.count)
        for entry, index in .document.entries
        {
            let level = entry.section == Swag.U64.Max ? 1_u32 : 2_u32
            headings.add({title: safeMediaText(.document.name(index)), level: level, sourceOffset: entry.nameStart})
        }

        .outline.publish(headings.toSlice())
        if headings.isEmpty()
        {
            .outline.status.setText(texts().ui_Empty)
        }
    }

    mtd impl onNotifyEvent(evt: *NotifyEvent)
    {
        if evt.kind == .LanguageChanged
        {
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
        let outline = DocumentOutline.create(host)
        with let result = Wnd.create!{Panel}(outline, "scope.ini.structure")
        {
            .outline  = outline
            .reveal   = reveal
            .fileName = host.fileName()
            .identity = viewerFileIdentity(.fileName)
        }

        with result.detail = Label.create(outline, "", {}, "scope.ini.detail", .WordWrap | .AutoHeight | .SecondaryText)
        {
            .dockStyle = .Top
            .margin.y  = 8
            .hide()
        }

        outline.toggle.sigCheckedChanged += func|panel = result|(button)
        {
            if button.isChecked and not panel.requested
            {
                panel.requested = true
                panel.outline.status.setText(texts().ui_Reading)
                panel.outline.status.show()
                panel.load.start(func|panel|()->Document fail => try Document.load(panel.fileName, panel.identity), panel)
            }
        }
        outline.sigSelected += func|panel = result|(_, offset) { panel.selectKey(offset) }
        return result
    }

    mtd retire()->bool => .load.retire()

    mtd describeLens(entries: *Viewer.LensEntries)
    {
        if not .requested
        {
            return
        }

        let hasKey = .selected < .document.entries.count and .document.entries[.selected].section != Swag.U64.Max
        entries.add(texts().ui_CopyKey,
                    .Copy,
                    func|panel = me|() { if panel.verifySource() { Clipboard.setString(panel.document.name(panel.selected)) } },
                    disabled: not hasKey,
                    bindId: "scope.ini.copyKey")
        entries.add(texts().ui_CopyValue,
                    .Copy,
                    func|panel = me|() { if panel.verifySource() { Clipboard.setString(panel.document.value(panel.selected)) } },
                    disabled: not hasKey,
                    bindId: "scope.ini.copyValue")
    }

    private mtd verifySource()->bool
    {
        if not .identity.isEmpty() and viewerFileIdentity(.fileName) == .identity
        {
            return true
        }

        .selected = Swag.U64.Max
        .detail.hide()
        .outline.failure = texts().ui_Changed
        let empty: [..] const DocumentHeading = []
        .outline.publish(empty)
        return false
    }

    private mtd selectKey(offset: u64)
    {
        if not .verifySource()
        {
            return
        }

        for ref entry, index in .document.entries where entry.nameStart == offset
        {
            .selected = index
            .showDetail()
            let value = entry.valueStart < entry.valueEnd
            let start = value ? entry.valueStart : entry.nameStart
            let end   = value ? entry.valueEnd : entry.nameEnd
            .reveal(start, end - start)
            return
        }
    }

    private mtd showDetail()
    {
        if .selected >= .document.entries.count
        {
            .detail.hide()
            return
        }

        let entry   = ref .document.entries[.selected]
        let section = entry.section == Swag.U64.Max ? .selected : entry.section
        var label = Format.toString("%\n%", texts().ui_Section, previewText(.document.name(section)))
        if entry.section != Swag.U64.Max
        {
            let value = .document.value(.selected)
            label += Format.toString("\n%\n%\n%\n%",
                                     texts().ui_Key, previewText(.document.name(.selected)),
                                     texts().ui_Value, value.count ? previewText(value) : String.from(texts().ui_EmptyValue))
        }

        .detail.setText(label)
        .detail.show()
    }
}

private func previewText(value: string)->String
{
    const Limit = 160_u64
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
