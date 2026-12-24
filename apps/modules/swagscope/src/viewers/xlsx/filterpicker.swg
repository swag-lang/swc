#global internal
#global namespace Viewers.Xlsx

using Core, Gui

struct FilterValueChoice
{
    value:   string
    checked: bool
}

private const VisibleChoices    = 256
private const ClearFilterAction = "scope.xlsx.filter.clear"

struct FilterValuePicker
{
    using wnd:     Wnd
    choices:       Array!{FilterValueChoice}
    matches:       Array!{u64}
    first:         u64
    late list:     *ListCtrl
    late footer:   *Wnd
    late note:     *Label
    late previous: *IconButton
    late next:     *IconButton
}

impl FilterValuePicker
{
    func create(dialog: *Dialog, choices: #move Array!{FilterValueChoice})->*FilterValuePicker
    {
        let picker = Wnd.create!{FilterValuePicker}(dialog.createContentView())
        picker.choices   = #move choices
        picker.dockStyle = .Center

        let metrics = picker.themeMetrics()
        let field   = EditBox.create(picker, "", {0, 0, 0, metrics.control_DialogHeight}, flags: .ClearButton)
        field.dockStyle = .Top
        field.setForm(.RoundedRectangle)
        field.setIcon(picker.theme().icon(.Search, themeRowIconSize(metrics)))
        field.setPlaceholder(texts().ui_FilterSearch)
        field.sigTextChanged += func|picker|(edit) { picker.rebuild(edit.text()) }
        field.setFocus()

        let size = metrics.control_DialogHeight
        with picker.footer = Wnd.create!{Wnd}(picker)
        {
            .dockStyle       = .Bottom
            .position.height = size
        }

        with picker.previous = IconButton.create(picker.footer, picker.theme().icon(.ChevronLeft, themeRowIconSize(metrics)), {0, 0, size, size})
        {
            .updateFlags(.IconOnly)
            .dockStyle  = .Left
            .toolTip    = texts().ui_FilterPrevious
            .sigPressed += func|picker|(_)
            {
                if picker.first >= VisibleChoices
                {
                    picker.first -= VisibleChoices
                    picker.showPage()
                }
            }
        }

        with picker.next = IconButton.create(picker.footer, picker.theme().icon(.ChevronRight, themeRowIconSize(metrics)), {0, 0, size, size})
        {
            .updateFlags(.IconOnly)
            .dockStyle  = .Right
            .toolTip    = texts().ui_FilterNext
            .sigPressed += func|picker|(_)
            {
                if picker.first + VisibleChoices < picker.matches.count
                {
                    picker.first += VisibleChoices
                    picker.showPage()
                }
            }
        }

        with picker.note = Label.create(picker.footer, "", flags: .SecondaryText)
        {
            .dockStyle = .Center
            .setTextAlignment(.Center, .Center)
        }

        with picker.list = ListCtrl.createSimple(picker, {}, "scope.xlsx.filter.values")
        {
            .dockStyle       = .Center
            .margin.y        = metrics.dialog_BtnPadding * 2
            .backgroundStyle = .Transparent
            .listView.backgroundStyle = .Transparent
            .updateFlags(.HotTrack | .Ellipsis)
            .setFirstColumnIconMargin(false)
            .sigCheckedChanged += func|picker|(list)
            {
                let end = Math.min(picker.first + VisibleChoices, picker.matches.count)
                for index in picker.first until end
                {
                    picker.choices[picker.matches[index]].checked = list.isLineChecked(cast(u32, index - picker.first))
                }
            }
        }

        picker.rebuild("")
        let rows       = Math.clamp(picker.choices.count, 2, 8)
        let footer     = picker.choices.count > VisibleChoices ? metrics.control_DialogHeight : 0
        let listHeight = picker.list.lineHeight() * cast(f32, rows) + metrics.dialog_BtnPadding * 3
        dialog.fitHeightToContent(size + metrics.dialog_BtnPadding * 2 + footer + listHeight)
        dialog.surface!.center(unwrap dialog.parentSurface)
        return picker
    }

    mtd rebuild(query: string)
        where ends .matches
    {
        .matches.clear()
        .first = 0
        for ref choice, index in .choices
        {
            let title = choice.value.count ? choice.value : texts().ui_FilterBlank
            if not query.count or Utf8.indexOf(title, query, 0, .UnicodeNoCase) != Swag.U64.Max
            {
                .matches.add(index)
            }
        }

        .showPage()
    }

    mtd showPage()
    {
        .list.clear()
        let end = Math.min(.first + VisibleChoices, .matches.count)
        for index in .first until end
        {
            let choice = ref .choices[.matches[index]]
            let line   = .list.createLine(choice.value.count ? choice.value : texts().ui_FilterBlank)
            line.canCheck = true
            .list.setLineChecked(cast(u32, index - .first), choice.checked, notify: false)
        }

        .list.computeLayout()
        .list.scrollWnd.setScrollPos(0, 0)
        let paged = .matches.count > VisibleChoices
        .previous.show(paged)
        .next.show(paged)
        .previous.enable(.first != 0)
        .next.enable(end < .matches.count)
        .note.setText(paged ? Format.toString(texts().ui_FilterPage, .first + 1, end, .matches.count) : texts().ui_FilterEmpty)
        .footer.show(paged or .matches.isEmpty())
        .applyLayout()
    }

    mtd const selectedIndices()->Array!{u32}
    {
        var result: #returntype
        for ref choice, index in .choices where choice.checked
        {
            result.add(cast(u32, index))
        }

        return result
    }

    mtd const selections()->Array!{string}
    {
        var result: #returntype
        for ref choice in .choices where choice.checked
        {
            result.add(choice.value)
        }

        return result
    }
}

impl Grid
{
    mtd editPivotPageChoices(index: u64)
    {
        let pivot = ref .sheet!.pivots[index]
        var choices: Array!{FilterValueChoice}
        for ref member, choice in pivot.cache.choices
        {
            let checked = pivot.pageEdited ? Slice.contains(pivot.pageChoices.toSlice(), cast(u32, choice)) : member.saved
            choices.add({member.label, checked})
        }

        let dialog = Dialog.create(unwrap .surface, height: 0, title: Format.toString("% · %", texts().ui_ChoosePivotValues, pivot.cache.fieldName))
        dialog.addButton(texts().ui_RestorePivotPage, ClearFilterAction)
        dialog.addButton(Gui.strings().dlg_Cancel, Dialog.BtnCancel)
        dialog.addButton(texts().ui_ApplyFilter, Dialog.BtnOk, true)
        let picker  = FilterValuePicker.create(dialog, #move choices)
        let action  = dialog.doModal()
        var options = pivotArguments(index)
        if action == ClearFilterAction
        {
            options.add("restore: true")
        }
        else if action == Dialog.BtnOk
        {
            let selected = picker.selectedIndices()
            addChoiceArguments(ref options, selected.toSlice())
        }
        else
        {
            return
        }

        let arguments = CommandLine.argumentViews(options.toSlice())
        .postCommandEvent(WorkbookCommands.PivotPage, arguments.toSlice())
    }

    mtd editFilterValues(header: Address, filter: *WorksheetFilter)
        where ends any Surface
    {
        let sheet  = unwrap .sheet
        let dialog = Dialog.create(unwrap .surface, height: 0, title: Format.toString(texts().ui_FilterColumn, columnName(header.column)))
        dialog.addButton(texts().ui_ClearFilter, ClearFilterAction)
        dialog.addButton(Gui.strings().dlg_Cancel, Dialog.BtnCancel)
        dialog.addButton(texts().ui_ApplyFilter, Dialog.BtnOk, true)
        let picker  = FilterValuePicker.create(dialog, filter.valueChoices(sheet, header.column))
        let action  = dialog.doModal()
        var options = filterArguments(header)
        if action == ClearFilterAction
        {
            options.add("clear: true")
        }
        else if action == Dialog.BtnOk
        {
            options.add("select: true")
            let selected = picker.selectedIndices()
            addChoiceArguments(ref options, selected.toSlice())
        }
        else
        {
            return
        }

        let arguments = CommandLine.argumentViews(options.toSlice())
        .sendCommandEvent(WorkbookCommands.Filter, arguments.toSlice())
    }
}
