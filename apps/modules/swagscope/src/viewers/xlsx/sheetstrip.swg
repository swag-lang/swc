#global internal
#global namespace Viewers.Xlsx

using Core, Gui

// The names of the sheets a workbook can show, on the reading line.
//
// The sheet in view reads in the label ink and the others faint; a click on a name shows that
// sheet. When the names do not all fit, the line keeps the first ones that do, reserving the active
// sheet first. In a narrow cell the menu alone can offer every sheet.
struct SheetStrip
{
    using wnd: Wnd

    late commandTarget: *Wnd     // The viewer that owns the sheet commands.
    late more: *IconButton       // Opens the sheets the line has no room for.

    names:  Array!{*IconButton}     // One quiet control per sheet the reader can visit, in workbook order.
    sheets: Array!{u64}             // Workbook index of each name.
    active: u64 = Swag.U64.Max      // Workbook index of the sheet in view.
}

impl IWnd for SheetStrip
{
    // The strip can use less than its natural width by moving names to the menu.
    mtd impl measureContent(available: Math.Point)->Math.Point
    {
        var width = 0.0
        for name in .names
        {
            width += name.position.width
        }

        if available.x > 0
        {
            width = Math.min(width, Math.floor(available.x))
        }

        return {width, .position.height}
    }

    // The window is sized once before its `+N` control exists.
    mtd impl onResizeEvent(_: *ResizeEvent)
    {
        if .more != null
        {
            .arrange()
        }
    }
}

impl SheetStrip
{
    // Widest the names grow on the reading line before the others go into the `+N` menu.
    const MaxWidth = 360.0

    // Creates an empty strip in the information group `info`; a click on a name selects the sheet in `commandTarget`.
    func create(info, commandTarget: *Wnd)->*SheetStrip
    {
        with let result = Wnd.create!{SheetStrip}(info, "scope.xlsx.sheets")
        {
            .dockStyle       = .Center
            .backgroundStyle = .Transparent
            .commandTarget   = commandTarget
        }

        with result.more = IconButton.createQuiet(result, "scope.xlsx.moreSheetsButton")
        {
            .toolTip = appStrings().ui_MoreSheetsTip
            .style.setFont(result.theme().createDefaultFontFs(12), .Regular)
            .style.addStyleSheetColors("btnIcon_Text $label_TextFaint")
            .sigPressed += func|strip = result|(_) { strip.commandTarget.sendCommandEvent(WorkbookCommands.MoreSheets) }
            .hide()
        }

        return result
    }

    // Names the sheets at the workbook indices `sheets`, in that order.
    mtd setSheets(workbook: *const Workbook, sheets: [..] const u64)
    {
        for name in .names
        {
            name.destroyNow()
        }

        .names.clear()
        .sheets.clear()
        for index in sheets
        {
            let page      = ref workbook.sheets[index]
            with let name = IconButton.createQuiet(me, "scope.xlsx.sheet", menu: false)
            {
                .style.setFont(me.theme().createDefaultFontFs(12), .Regular)
                .sigPressed += func|strip = me, index|(_) { strip.selectSheet(index) }
                .setQuietText(page.hidden ? Format.toString(texts().ui_Hidden, page.name) : String.from(page.name))
            }

            .names.add(name)
            .sheets.add(index)
        }

        .colorNames()
        .arrange()
    }

    // Marks the sheet at workbook index `sheet` as the one in view.
    mtd setActive(sheet: u64)
    {
        if .active == sheet
        {
            return
        }

        .active = sheet
        .colorNames()
        .arrange()
    }

    // Returns the workbook indices of the sheets the line has no room for, in workbook order.
    mtd overflowSheets()->Array!{u64}
    {
        var result: #returntype
        for name, i in .names where not name.isLocallyVisible()
        {
            result.add(.sheets[i])
        }

        return result
    }

    private mtd colorNames()
    {
        for name, i in .names
        {
            name.style.setStyleSheetColors(.sheets[i] == .active ? "btnIcon_Text $label_Text" : "btnIcon_Text $label_TextFaint")
            name.computeStyle()
            name.invalidate()
        }
    }

    // Places the names that fit from the left, reserving the active name when possible, then `+N`.
    private mtd arrange()
    {
        let client = .clientRect()
        var total  = 0.0
        var shown  = Swag.U64.Max
        for name, i in .names
        {
            total += name.position.width
            if .sheets[i] == .active
            {
                shown = i
            }
        }

        // Without room for every name, `+N` and the sheet in view are set aside first.
        let full   = total > client.width
        var budget = client.width
        if full
        {
            .more.setQuietText(Format.toString(appStrings().ui_MoreSheets, .names.count))
            budget -= .more.position.width
            if shown < .names.count
            {
                budget -= .names[shown].position.width
                if budget < 0
                {
                    shown = Swag.U64.Max
                }
            }
        }

        var hidden = 0_u64
        var open   = true
        var x      = client.x
        for name, i in .names
        {
            var keep = not full or i == shown
            if not keep and open
            {
                keep = name.position.width <= budget
                open = keep
                if keep
                {
                    budget -= name.position.width
                }
            }

            name.show(keep)
            if not keep
            {
                hidden += 1
                continue
            }

            name.setPosition({x, Math.round(client.vertCenter() - name.position.height * 0.5), name.position.width, name.position.height}, computeLayout: false)
            x += name.position.width
        }

        .more.show(hidden > 0 and .more.position.width <= client.width)
        if hidden
        {
            .more.setQuietText(Format.toString(appStrings().ui_MoreSheets, hidden))
            .more.setPosition({x, Math.round(client.vertCenter() - .more.position.height * 0.5), .more.position.width, .more.position.height}, computeLayout: false)
        }
    }

    private mtd selectSheet(index: u64)
    {
        .commandTarget.sendCommand!{SheetOptions}(WorkbookCommands.Sheet, {sheet: index + 1})
    }

    // Offers the sheets the line has no room for, and shows the one chosen.
    mtd showMore()
        where ends any SurfaceWnd.children
        where ends any Wnd
    {
        let others    = .overflowSheets()
        with let menu = MenuCtrl.createPopup(me, owner: .commandTarget)
        {
            for sheet in others
            {
                for index, i in me.sheets where index == sheet
                {
                    let option = Format.toString("sheet: %", sheet + 1)
                    let item = menu.addRadioItem(me.names[i].text(), WorkbookCommands.Sheet, checked: sheet == me.active)
                    item.setArguments([option.toString()])
                }
            }
        }

        discard menu.doModal(.more, autoDestroy: true)
    }
}
