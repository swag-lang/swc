#global public

using Core, Pixel

// Describes one level in a [[Gui.BreadcrumbCtrl]].
struct BreadcrumbItem
{
    public
    {
        name:     String     // Display name.
        icon:     Icon       // Optional leading icon.
        userData: u64        // Application-defined numeric payload.
        tag:      String     // Application-defined string payload, such as a folder path.
        menuOnly: bool       // Keep this level and its ancestors in the persistent menu.
        hasArrow = true      // Whether the level exposes a child menu.

        bodyRect:  Math.Rectangle     // Body bounds in control-local coordinates.
        arrowRect: Math.Rectangle     // Child-menu arrow bounds in control-local coordinates.
    }
}

// The mark parting two levels of a quiet path.
private const QuietSeparator        = "/"
private const AncestorCommandPrefix = "gui.breadcrumb.ancestor."
private const AncestorListCommand   = "gui.breadcrumb.ancestorList"

// Displays a horizontal path whose levels can be activated or expanded into child menus.
struct BreadcrumbCtrl
{
    public
    {
        using wnd: Wnd     // Embedded window behavior and presentation.

        iconSize:        f32        = 16        // Square size used for every level icon; zero uses each descriptor's own size.
        quiet:           bool                   // Whether the path reads as a page names its place: faint words parted by slashes, a slash still opening its menu.
        maxVisibleItems: u32                    // Maximum trailing levels with [[Gui.BreadcrumbCtrl.fitToWidth]]; zero leaves the count unlimited.
        fitToWidth:      bool                   // Keeps complete trailing levels in view and gathers hidden ancestors in an overflow menu.
        ancestorReserve: f32                    // Extra trailing space required to show ancestors. The last level may use it when alone.
        overflowIcon:    ThemeIcons = .More     // Glyph for the menu that gathers hidden levels.

        // With fit-to-width layout, keeps the menu button visible and adds this command after
        // the hidden levels. The command uses the usual menu command routing.
        overflowCommand: maybe WndId

        // Keeps the overflow button standing even when every level fits.
        //
        // It applies while [[Gui.BreadcrumbCtrl.overflowCommand]] is set and the path fits to its width. Clear it
        // to show the button only once a level is gathered into the menu.
        overflowAlways: bool = true

        readonly
        {
            items: Array!{BreadcrumbItem}     // Ordered path levels.
            padX     = 7.0_f32     // Horizontal padding inside each level body.
            iconGap  = 5.0_f32     // Gap between an icon and its label.
            arrowPad = 6.0_f32     // Padding on each side of a child-menu arrow.
        }

        sigItemPressed: SigArray!{func||(*Wnd, u64)}     // Emitted after a level body is activated.
        sigFillMenu:    SigArray!{func||(*Wnd, u64, *MenuCtrl)}     // Emitted when a level's child menu needs content.
        // Adds host-specific entries to the overflow menu before it opens.
        sigFillOverflowMenu: SigArray!{func||(*Wnd, *MenuCtrl)}
        sigMenuSelected:     SigArray!{func||(*Wnd, u64, String)}     // Emitted after a command is selected from a child menu.

        // Emitted after a click on the part of the control no level covers, which is where an
        // address bar offers to type the path instead.
        sigEmptyPressed: SigArray!{func||(*Wnd)}
    }

    hotItem   = Swag.U64.Max          // Level currently under the pointer.
    hotArrow:      bool               // Whether the pointer is over that level's arrow.
    pressItem = Swag.U64.Max          // Level on which the current press began.
    pressArrow:    bool               // Whether the current press began on its arrow.
    pressEmpty:    bool               // Whether the current press began where no level is.
    overflowRect:  Math.Rectangle     // Overflow trigger when ancestors do not fit.
    firstVisible:  u64                // First level after the overflow trigger.
    hotOverflow:   bool
    pressOverflow: bool
    externalOverflow: bool
    ancestorIcon:  Icon     // Fallback for a path bar's hidden ancestor rows.
}

impl BreadcrumbCtrl
{
    // Creates an empty breadcrumb control.
    #[Swag.Discardable]
    func create(parent: *Wnd, position: Math.Rectangle = {}, id: maybe WndId = null)->*BreadcrumbCtrl
        where result keeps parent
        where ends parent.children
    {
        Swag.assert(parent != null)
        var pos = position
        if pos.height == 0
        {
            pos.height = parent.themeMetrics().btnPush_Height
        }

        let res = Wnd.create!{BreadcrumbCtrl}(parent, null, pos, id)
        res.focusPolicy = .Click
        return res
    }

    // Removes every level and clears pointer interaction state.
    mtd clear()
        where ends .items
    {
        .items.clear()
        .hotItem    = Swag.U64.Max
        .hotArrow   = false
        .pressItem  = Swag.U64.Max
        .pressArrow = false
        .pressEmpty = false
        .hotOverflow, .pressOverflow = false
        .invalidate()
    }

    // Appends a level and returns its index.
    #[Swag.Discardable]
    mtd addItem(name: string, icon: Icon = {}, userData: u64 = 0, hasArrow = true, tag: maybe string = null, menuOnly = false)->u64
        where .items keeps icon.imageList
        where ends .items
    {
        let index = .items.count
        with var it: BreadcrumbItem
        {
            .name     = name
            .icon     = icon
            .userData = userData
            .tag      = tag
            .hasArrow = hasArrow
            .menuOnly = menuOnly
        }

        .items.add(#move it)
        .invalidate()
        .invalidateLayout()
        return index
    }

    // Returns the level at `index`.
    mtd itemAt(index: u64)->*BreadcrumbItem
    {
        Swag.assert(index < .items.count, "breadcrumb item index is out of range")
        return ref .items[index]
    }

    // Removes `index` and every level after it.
    mtd removeItemsFrom(index: u64)
        where ends .items
    {
        Swag.assert(index <= .items.count, "breadcrumb item index is out of range")
        while .items.count > index
        {
            .items.removeBack()
        }

        .hotItem    = Swag.U64.Max
        .hotArrow   = false
        .pressItem  = Swag.U64.Max
        .pressArrow = false
        .pressEmpty = false
        .hotOverflow, .pressOverflow = false
        .invalidate()
        .invalidateLayout()
    }

    // Changes body padding, icon spacing, and child-arrow padding.
    mtd setLayoutMetrics(horizontalPadding, iconSpacing, arrowPadding: f32)
    {
        Swag.assert(horizontalPadding >= 0 and iconSpacing >= 0 and arrowPadding >= 0, "layout metrics cannot be negative")
        if .padX == horizontalPadding and .iconGap == iconSpacing and .arrowPad == arrowPadding
        {
            return
        }

        .padX     = horizontalPadding
        .iconGap  = iconSpacing
        .arrowPad = arrowPadding
        .invalidate()
        .invalidateLayout()
    }

    // Moves the overflow menu of a fit-to-width breadcrumb onto a separate button.
    //
    // Bind once, to a button in the same surface. Keep the breadcrumb alive for as long
    // as the button can be pressed. The host provides the button's icon and placement.
    mtd bindOverflowButton(button: *IconButton)
        where button.sigPressed keeps me
        where ends button.sigPressed
    {
        Swag.assert(.fitToWidth and not .externalOverflow and button.surface == .surface)
        .externalOverflow = true
        button.sigPressed += func|path = me, button|(_) { path.openAncestors(button) }
        .invalidateLayout()
        .invalidate()
    }

    // Recomputes per-level bounds in control-local coordinates.
    mtd layout()
    {
        let client = .clientRect()

        var x = client.x
        for ref it in .items
        {
            let w = .bodyWidth(it)
            it.bodyRect = Math.Rectangle{x, client.y, w, client.height}
            x += w

            if it.hasArrow
            {
                let aw = .arrowWidth()
                it.arrowRect = Math.Rectangle{x, client.y, aw, client.height}
                x += aw
            }
            else
            {
                it.arrowRect = {}
            }
        }

        .overflowRect = {}
        .firstVisible = 0
        let persistent = .externalOverflow or (.overflowCommand != null and .overflowAlways)
        let limited    = .maxVisibleItems != 0 and .items.count > .maxVisibleItems
        if not .fitToWidth or (not persistent and (x + .ancestorReserve <= client.right() and not limited))
        {
            return
        }

        // Keep whole ancestors, never the trailing letters of one. The leaf always stays.
        let overflowWidth = .externalOverflow ? 0.0 : Math.min(.themeMetrics().control_DialogHeight, client.width)
        let available     = Math.max(client.width - overflowWidth - .ancestorReserve, 0)
        .firstVisible = .items.count
        var used: f32
        while .firstVisible > 0 and (.maxVisibleItems == 0 or .items.count - .firstVisible < .maxVisibleItems)
        {
            let previous = .items[.firstVisible - 1]
            if persistent and previous.menuOnly
            {
                break
            }

            let width    = previous.bodyRect.width + previous.arrowRect.width
            if .firstVisible < .items.count and used + width > available
            {
                break
            }

            used += width
            .firstVisible -= 1
        }

        .overflowRect = {client.x, client.y, persistent or .firstVisible > 0 ? overflowWidth : 0, client.height}
        x = .overflowRect.right()
        for ref it, index in .items
        {
            if index < .firstVisible
            {
                it.bodyRect  = {}
                it.arrowRect = {}
                continue
            }

            let arrowWidth = Math.min(it.arrowRect.width, Math.max(client.right() - x, 0))
            it.bodyRect.x      = x
            it.bodyRect.width  = Math.min(it.bodyRect.width, Math.max(client.right() - x - arrowWidth, 0))
            x                  = it.bodyRect.right()
            it.arrowRect.x     = x
            it.arrowRect.width = arrowWidth
            x                  += arrowWidth
        }
    }

    internal mtd isTrailingGround(surfacePos: Math.Point)->bool
    {
        let pos = .surfaceToLocal(surfacePos)
        if not .clientRect().contains(pos)
        {
            return false
        }

        .layout()
        var end = .overflowRect.right()
        if not .items.isEmpty()
        {
            let leaf = .items.backPtr()
            end = Math.max(end, leaf.bodyRect.right(), leaf.arrowRect.right())
        }

        return pos.x + .scrollPos.x >= end
    }

    // Returns the width of the body of `item`: its icon, its name, and their padding.
    private mtd bodyWidth(item: *const BreadcrumbItem)->f32
    {
        var width = .padX
        if item.icon.isValid()
        {
            width += (.iconSize != 0 ? .iconSize : item.icon.sizeX) + .iconGap
        }

        let font  = nnFont(.font().regular)
        let label = Math.min(Painter.measureStringSnapped(item.name, font, deviceScale: .deviceScale()),
                             .themeMetrics().breadcrumb_MaxLabelWidth)
        return width + Math.ceil(label) + .padX
    }

    // Returns the width of the mark opening the child menu of a level, with its padding.
    private mtd arrowWidth()->f32
    {
        let mark = .quiet ? Painter.measureString(QuietSeparator, nnFont(.font().regular)).width : .themeMetrics().chevron_Size
        return .arrowPad + mark + .arrowPad
    }

    // Opens the child menu of the level at `index` and reports the command chosen in it.
    //
    // [[Gui.BreadcrumbCtrl.sigFillMenu]] fills the menu first; an empty menu is not shown. A chosen
    // command is emitted through [[Gui.BreadcrumbCtrl.sigMenuSelected]].
    mtd openMenu(index: u64)
        where ends any SurfaceWnd.children
        where ends any Wnd.children
    {
        if index >= .items.count
        {
            return
        }

        .layout()
        let menu = MenuCtrl.createPopup(me)
        defer menu.destroy()
        .sigFillMenu.call(me, index, menu)

        // Nothing to show: drop the empty popup rather than flashing an empty box.
        if menu.items.isEmpty()
        {
            return
        }

        var rect = .items[index].bodyRect
        rect.width += .items[index].arrowRect.width
        let sel = .showLevelMenu(menu, rect, .items[index].name)
        if sel.count != 0
        {
            .sigMenuSelected.call(me, index, sel)
        }
    }
}

private impl BreadcrumbCtrl
{
    // Use the same attached tab as other menu buttons, aligned with the complete level.
    mtd showLevelMenu(menu: *MenuCtrl, rect: Math.Rectangle, name: string, overflow = false)->String
    {
        let anchor = IconButton.createQuiet(me, menu: not overflow)
        defer anchor.destroy()
        anchor.style.setFont(.font())
        let arrowRoom = overflow ? 0.0 : .themeMetrics().btnIcon_ArrowSize + .themeMetrics().btnIcon_SpacingTextH
        let room      = Math.max(rect.width - .padX * 2 - arrowRoom, 0)
        if overflow and .overflowIcon != .More
        {
            anchor.setIcon(.theme().icon(.overflowIcon, .themeMetrics().fileBrowser_GlyphSize))
        }
        else
        {
            anchor.setQuietText(Painter.elideString(name, nnFont(.font().regular), room, .deviceScale()))
        }

        anchor.setPosition({rect.x - .scrollPos.x, rect.y - .scrollPos.y, rect.width, rect.height})
        return String.from(menu.doModal(anchor) orelse "")
    }

    mtd openAncestors(anchor: maybe *IconButton = null)
    {
        .layout()
        let menu = MenuCtrl.createPopup(me)
        defer menu.destroy()
        for index in 0 until .firstVisible
        {
            let item = ref .items[index]
            var id   = String.from(AncestorCommandPrefix)
            id.appendFormat("%", index)
            menu.addItem(item.name, id, item.icon.isValid() ? item.icon : .ancestorIcon)
        }

        let command = .overflowCommand
        if command
        {
            if not menu.items.isEmpty()
            {
                menu.addSeparator()
            }

            menu.addItem(command)
        }

        .sigFillOverflowMenu.call(me, menu)

        if menu.items.isEmpty()
        {
            return
        }

        if anchor and .firstVisible
        {
            .fitAncestorMenu(menu)
        }

        let selected = anchor ? String.from(menu.doModal(anchor) orelse "") :
                                .showLevelMenu(menu, .overflowRect, "…", overflow: true)

        if anchor and selected == AncestorListCommand
        {
            .openAncestorList(anchor)
            return
        }

        // The menu already dispatches the host's commands. Only ancestor items navigate a level.
        if Utf8.startsWith(selected, AncestorCommandPrefix)
        {
            let index = catch StrConv.toU64(selected.toString()[AncestorCommandPrefix.count to])
            {
                return
            }
            if index < .items.count
            {
                .sigItemPressed.call(me, index)
            }
        }
    }

    // Keep host actions in view when the hidden parents need a scrolling list.
    mtd fitAncestorMenu(menu: *MenuCtrl)
    {
        menu.updateState()
        menu.computeLayoutPopup()
        let margin = .themeMetrics().menuPopup_WindowMargin
        if menu.position.height <= menu.parent!.clientRect().height - 2 * margin
        {
            return
        }

        for _ in .firstVisible
        {
            menu.removeItemAt(0)
        }

        menu.addSeparator()
        menu.addItem(strings().breadcrumb_ParentFolders, AncestorListCommand,
                     .theme().icon(.Folder, .themeMetrics().menuPopup_IconSize))
    }

    mtd openAncestorList(anchor: *IconButton)
    {
        let sheet = OptionSheet.View.create(anchor, func|path = me|(page)
        {
            for index in 0 until path.firstVisible
            {
                let item = ref path.items[index]
                let icon = item.icon.isValid() ? item.icon : path.ancestorIcon
                page.addAction(item.name, func|path, index|() { path.sigItemPressed.call(path, index) },
                               closesSheet: true, icon: icon)
            }
        }, owner: me)
        sheet.doModal(anchor, autoDestroy: true)
    }
}

impl IWnd for BreadcrumbCtrl
{
    // Reports the width every level takes when none is gathered into the overflow menu, so a host
    // can share a line between the path and its neighbours before it fits the path to its room.
    mtd impl measureContent(_: Math.Point)->Math.Point
    {
        let persistent = .fitToWidth and (.externalOverflow or (.overflowCommand != null and .overflowAlways))
        var width: f32
        for ref it in .items
        {
            if persistent and it.menuOnly
            {
                width = 0
                continue
            }

            width += .bodyWidth(it)
            if it.hasArrow
            {
                width += .arrowWidth()
            }
        }

        if persistent and not .externalOverflow
        {
            width += .themeMetrics().control_DialogHeight
        }

        return {width, 0}
    }

    mtd impl onMouseEvent(evt: *MouseEvent)
    {
        if evt.kind == .Leave
        {
            if .hotItem != Swag.U64.Max or .hotOverflow
            {
                .hotItem     = Swag.U64.Max
                .hotOverflow = false
                .invalidate()
            }

            return
        }

        .layout()
        let pos = .surfaceToLocal(evt.surfacePos) + .scrollPos

        var nh      = Swag.U64.Max
        var nhArrow = false
        for it, i in .items where not it.bodyRect.isEmpty()
        {
            if it.hasArrow and it.arrowRect.contains(pos)
            {
                nh      = i
                nhArrow = true
                break
            }

            if it.bodyRect.contains(pos)
            {
                nh = i
                break
            }
        }

        let overflow = not .overflowRect.isEmpty() and .overflowRect.contains(pos)
        if nh != .hotItem or nhArrow != .hotArrow or overflow != .hotOverflow
        {
            .hotItem     = nh
            .hotArrow    = nhArrow
            .hotOverflow = overflow
            .invalidate()
        }

        // Act on a completed click (press then release over the same target), like a
        // button. Opening the chevron popup on press would start its modal loop while the
        // button is still down, and the release would dismiss it immediately.
        let empty = nh == Swag.U64.Max and not overflow and .clientRect().contains(pos - .scrollPos)
        if (evt.kind == .Pressed or evt.kind == .DoubleClick) and evt.button == .Left
        {
            if nh != Swag.U64.Max or empty or overflow
            {
                .pressItem     = nh
                .pressArrow    = nhArrow
                .pressEmpty    = empty
                .pressOverflow = overflow
                .captureMouse()
            }
        }
        else if evt.kind == .Released and
                evt.button == .Left and
                (.pressItem != Swag.U64.Max or .pressEmpty or .pressOverflow)
        {
            let pi = .pressItem
            let pa = .pressArrow
            let pe = .pressEmpty
            let po = .pressOverflow
            .pressItem     = Swag.U64.Max
            .pressEmpty    = false
            .pressOverflow = false
            .releaseMouse()

            if po
            {
                if overflow
                {
                    .openAncestors()
                }
            }
            else if pe
            {
                if empty
                {
                    .sigEmptyPressed.call(me)
                }
            }
            else if pi == nh and pa == nhArrow
            {
                if pa
                {
                    .openMenu(pi)
                }
                else
                {
                    .sigItemPressed.call(me, pi)
                }
            }
        }
    }

    mtd impl onPaint(evt: *PaintEvent)
    {
        .layout()

        let painter = evt.paintContext.painter
        let theme   = .theme()
        let colors  = .themeColors()
        let m       = .themeMetrics()
        let font    = nnFont(.font().regular)

        painter.setParams(.Antialiased)

        if not .overflowRect.isEmpty()
        {
            if .hotOverflow
            {
                painter.fillRoundRect(.overflowRect, m.corner_Control, m.corner_Control, colors.btnIcon_HotBk)
            }

            let mark   = theme.icon(.overflowIcon, m.fileBrowser_GlyphSize)
            let center = .overflowRect.center()

            // The icon-only menu tab centers its mark on the same line as the breadcrumb text.
            let top = .overflowIcon == .More ? font.opticalTop(center.y, mark.sizeY) : center.y - mark.sizeY * 0.5
            mark.paint(painter, center.x - mark.sizeX * 0.5, top, colors.softText)
        }

        for it, i in .items where not it.bodyRect.isEmpty()
        {
            let hotBody = i == .hotItem and not .hotArrow
            let hotArr  = i == .hotItem and .hotArrow

            // Body background + text
            if hotBody
            {
                painter.fillRoundRect(it.bodyRect, m.corner_Control, m.corner_Control, colors.btnIcon_HotBk)
            }

            let restText  = i + 1 == .items.count ? colors.text : (.quiet ? colors.faintText : colors.softText)
            let textColor = hotBody ? colors.btnIcon_HotText : restText
            let iconColor = hotBody ? colors.btnIcon_HotText : colors.btnIcon_Icon

            var cx = it.bodyRect.x + .padX
            if it.icon.isValid()
            {
                var icon = it.icon
                if .iconSize != 0
                {
                    icon.sizeX, icon.sizeY = .iconSize
                }

                icon.paint(painter, cx, font.opticalTop(it.bodyRect.vertCenter(), icon.sizeY), iconColor)
                cx += icon.sizeX + .iconGap
            }

            let available = Math.max(it.bodyRect.right() - .padX - cx, 0)
            let name      = Painter.measureStringSnapped(it.name, font, deviceScale: .deviceScale()) > m.breadcrumb_MaxLabelWidth ?
                            Painter.elideStringMiddle(it.name, font, available, .deviceScale()) :
                            Painter.elideString(it.name, font, available, .deviceScale())
            painter.drawString(cx, font.opticalLineTop(it.bodyRect.vertCenter()), name, font, textColor)

            // Chevron (right-pointing), same orientation as the icon-button right arrow.
            if it.hasArrow
            {
                if hotArr
                {
                    painter.fillRoundRect(it.arrowRect, m.corner_Control, m.corner_Control, colors.btnIcon_HotBk)
                }

                if .quiet
                {
                    let color = hotArr ? colors.btnIcon_HotText : colors.faintText
                    let width = Painter.measureString(QuietSeparator, font).width
                    painter.drawString(it.arrowRect.horzCenter() - width * 0.5, font.opticalLineTop(it.arrowRect.vertCenter()), QuietSeparator, font, color)
                    continue
                }

                let arrow      = theme.icon(ThemeIcons.ChevronRight, m.chevron_Size)
                let arrowColor = hotArr ? colors.btnIcon_HotText : colors.btnIcon_Icon
                arrow.paint(painter, it.arrowRect.horzCenter() - arrow.sizeX * 0.5, font.opticalTop(it.arrowRect.vertCenter(), arrow.sizeY), arrowColor)
            }
        }
    }
}
