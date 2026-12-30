#global public

using Core, Pixel

// Selects a coordinated tab bar, item, and page presentation.
enum TabForm
{
    Flat           // Uses flat tabs above a flat page frame.
    Round          // Uses rounded fixed-width tabs above a rounded page frame.
    Button         // Uses content-sized buttons without a page frame.
    PushButton     // Uses content-sized push buttons without a page frame.
}

// Selects tab bar background presentation.
enum TabBarForm
{
    Transparent     // Draws no bar background.
    Flat            // Draws a flat rectangular background.
    FlatRound       // Draws a flat background with rounded edges.
    Round           // Draws a rounded bar background.
}

// Selects individual tab presentation.
enum TabItemForm
{
    Transparent     // Draws labels without an item background.
    Flat            // Draws flat selection backgrounds.
    Round           // Draws rounded selection backgrounds.
    Button          // Draws compact button backgrounds.
    PushButton      // Draws bordered push-button backgrounds.
}

// Selects the selected page frame presentation.
enum TabViewForm
{
    None      // Draws no page background or border.
    Flat      // Draws a flat page background and border.
    Round     // Draws a rounded page background and border.
}

// Selects how tab widths are measured.
enum TabLayout
{
    Equal       // Divides available width equally, subject to the minimum width.
    Fixed       // Uses the configured fixed width for every tab.
    Content     // Sizes each tab from its label, icon, and item padding.
}

// Describes one tab label and its optional owned page view.
struct TabItem
{
    public
    {
        using item:       Item            // Embedded label, icon, identifier, and user data.
        #[Swag.View]
        readonly view:    maybe *Wnd      // Page view owned by the tab control, if any.
        readonly visible: bool = true     // Whether this item appears in the bar and can be selected.

        // A reading after the label, such as how many things the page holds, set in the
        // fixed-width face in the faint ink. Write it with [[Gui.Tab.setItemCount]].
        readonly count: String
    }

    // Placement computed by the bar layout, and the color animations of the painted parts.
    pos:       f32            // Left edge of the tab in the bar.
    width:     f32            // Width of the tab in the bar.
    aniImg:    BlendColor     // Color animation of the icon.
    aniBorder: BlendColor     // Color animation of the border.
    aniText:   BlendColor     // Color animation of the label.
}

// The air between the label of a tab and its count.
internal const TabCountGap = 6.0

// Displays a selectable tab bar and one owned page view at a time.
struct Tab
{
    public
    {
        using wnd: Wnd     // Embedded window behavior and presentation.

        sigSelectionChanged: SigArray!{func||(*Wnd)}     // Emitted after the selected tab changes.

        // The tabs the bar shows, in display order. Add and remove them through the methods, which
        // keep the views, the layout and the selection consistent.

        readonly
        {
            barForm:          TabBarForm  = .Flat            // Tab bar background presentation.
            itemForm:         TabItemForm = .Flat            // Individual tab presentation.
            viewForm:         TabViewForm = .Flat            // Selected page frame presentation.
            layout:           TabLayout   = .Equal           // Tab width measurement policy.
            fixedItemWidth:   f32         = 100              // Item width used by the fixed policy.
            itemPadding:      f32         = 25               // Extra width added by the content policy.
            minimumItemWidth: f32         = 25               // Minimum effective width for every tab.
            items:            ArrayPtr!{TabItem}             // Tabs in display order.
            selectedIndex                 = Swag.U32.Max     // Selected tab index, or U32.Max when empty.
            pageTransitions:  bool     // Whether owned page changes use the standard transition.
        }
    }

    // Bar layout and overflow state, recomputed by the layout pass.
    #[Swag.View]
    buttonPopup:       maybe *IconButton        // Button that opens the overflow list.
    #[Swag.View]
    popup:             maybe *PopupListCtrl     // Overflow list while it is open.
    firstVisibleIndex: u32                      // First tab the bar can show.
    hotIndex:          u32 = Swag.U32.Max       // Tab under the mouse.
    barHeight:         f32                      // Height the bar measured for itself.
    mostRightPos:      f32                      // Right edge of the last laid out tab.
    selectionRail:     Math.Rectangle           // Animated active-rail position.
    hasSelectionRail:  bool                     // Whether the rail has been laid out once.
}

// What a tab is drawn with in its current state.
private struct TabItemLook
{
    #[Swag.View]
    ground:      maybe *const ThemeImageRect     // Shape behind the tab, or null for none.
    #[Swag.View]
    border:      maybe *const ThemeImageRect     // Outline of the tab, or null for none.
    groundColor: Color
    borderColor: Color
    textColor:   Color
}

private impl Tab
{
    mtd itemLook(index: u32)->TabItemLook
    {
        let colors   = .themeColors()
        let rects    = .themeRects()
        let selected = index == .selectedIndex
        let hot      = index == .hotIndex
        var result: #returntype
        result.textColor = selected ? colors.tabItem_SelectedText : hot ? colors.tabItem_HotText : colors.tabItem_Text
        switch #complete .itemForm
        {
        // A transparent tab draws no ground at all: its wording is the only thing that can report
        // the state.
        case .Transparent:
            break

        case .Flat:
            if hot and not selected
            {
                result.groundColor = colors.tabItem_FlatHot
            }

        case .Round:
            if selected
            {
                result.ground      = ref rects.tabItem_RoundSelected
                result.groundColor = colors.tabItem_RoundSelected
                result.borderColor = colors.choice_Border
                result.textColor   = colors.link
            }
            else if hot
            {
                result.ground      = ref rects.tabItem_RoundHot
                result.groundColor = colors.tabItem_RoundHot
                result.textColor   = colors.text
            }
            else
            {
                result.textColor = colors.softText
            }

        case .Button:
            if selected
            {
                result.ground      = ref rects.tabItem_ButtonSelected
                result.groundColor = colors.tabItem_ButtonSelected
                result.borderColor = colors.choice_Border
                result.textColor   = colors.link
            }
            else if hot
            {
                result.ground      = ref rects.tabItem_ButtonHot
                result.groundColor = colors.tabItem_ButtonHot
                result.textColor   = colors.text
            }
            else
            {
                result.textColor = colors.softText
            }

        case .PushButton:
            result.border = ref rects.tabItem_PushButtonBorder
            if selected
            {
                result.ground      = ref rects.tabItem_PushButtonSelected
                result.groundColor = colors.tabItem_PushButtonSelected
                result.borderColor = colors.tabItem_PushButtonSelectedBorder
                result.textColor   = colors.tabItem_PushButtonSelectedText
            }
            else if hot
            {
                result.ground      = ref rects.tabItem_PushButtonHot
                result.groundColor = colors.tabItem_PushButtonHot
                result.borderColor = colors.tabItem_PushButtonHotBorder
                result.textColor   = colors.tabItem_PushButtonHotText
            }
            else
            {
                result.ground      = ref rects.tabItem_PushButtonBk
                result.groundColor = colors.tabItem_PushButtonBk
                result.borderColor = colors.tabItem_PushButtonBorder
                result.textColor   = colors.tabItem_PushButtonText
            }
        }

        return result
    }

    mtd paintItem(painter: *Painter, item: *TabItem, index: u32)
    {
        let look = .itemLook(index)
        item.aniImg.apply(me, look.groundColor)
        item.aniBorder.apply(me, look.borderColor)
        item.aniText.apply(me, look.textColor)

        let theme = .theme()
        let rect  = Math.Rectangle{item.pos, 0, item.width, Math.min(.barHeight, .clientRect().height)}
        var body  = rect
        if .itemForm == .Round
        {
            // The chosen tab is a chip standing inside the bar, not a slice of it.
            body.inflate(-.themeMetrics().tabBar_SegmentInset)
            theme.drawSubRect(painter, body, look.ground, item.aniImg.cur())
        }
        else if .itemForm == .Flat
        {
            if index == .hotIndex and index != .selectedIndex
            {
                painter.fillRect(.selectionRailRect(index), item.aniImg.cur())
            }
        }
        else
        {
            theme.drawSubRect(painter, rect, look.ground, item.aniImg.cur())
        }

        if (.itemForm == .Round or .itemForm == .Button) and index == .selectedIndex and look.ground
        {
            let radius = look.ground.radius
            painter.drawRoundRect(body, radius, radius, item.aniBorder.cur(), .themeMetrics().choice_BorderSize)
        }

        theme.drawSubRect(painter, rect, look.border, item.aniBorder.cur(), false)
        .paintItemLabel(painter, item, rect)

        // The keyboard stands on one tab, not on the whole control: a ring around the control
        // would enclose the page it shows, so the selected tab carries it. A form that grounds
        // its tab lends the ring that ground's corner; a flat or transparent bar has none, and
        // the ring keeps its own.
        if index == .selectedIndex and .showsFocusRing()
        {
            theme.drawFocusRing(painter, rect, look.ground ? look.ground.radius : 0)
        }
    }

    // Draws the icon and the label of a tab. A count follows the label in the fixed-width face, the two
    // centered together.
    mtd paintItemLabel(painter: *Painter, item: *TabItem, rect: Math.Rectangle)
    {
        let metrics = .themeMetrics()
        var format: RichStringFormat
        .theme().setTextColors(ref format, item.aniText.cur())
        format.horzAlignment = .Center
        format.vertAlignment = .Center
        format.flags         = .Clip | .Ellipsis
        format.font          = .font()

        painter.pushClippingRect(rect)
        defer painter.popClippingRect()

        var words = rect
        if item.count.isEmpty()
        {
            let leading = item.icon.isValid() ? item.icon.sizeX + metrics.iconText_Margin : 0
            words.width = Math.min(rect.width, leading + metrics.tabItem_MaxLabelWidth)
            words.x     = rect.horzCenter() - words.width * 0.5
            Theme.drawIconText(painter, words, item.icon, ref item.name, format, metrics.iconText_Margin)
            return
        }

        let mono  = .countFont()
        let count = Painter.measureString(item.count, mono).width
        words.width = Math.min(.itemLabelWidth(item), Math.max(rect.width - TabCountGap - count, 0))
        words.x     = Math.round(rect.horzCenter() - (words.width + TabCountGap + count) * 0.5)
        Theme.drawIconText(painter, words, item.icon, ref item.name, format, metrics.iconText_Margin)
        painter.drawString(words.right() + TabCountGap, mono.opticalLineTop(rect.vertCenter()), item.count, mono, .themeColors().faintText)
    }
}

impl IWnd for Tab
{
    // Reports the room every tab needs side by side, and the height of the bar.
    //
    // Only the content policy answers with the wording: the equal and fixed policies decide
    // a width themselves, so what they need is that width once per tab. The height is the
    // bar alone — the page below it is measured by whatever the tab hosts.
    mtd impl measureContent(_: Math.Point)->Math.Point
    {
        var width = 0_f32
        switch .layout
        {
        case .Equal:   width = Math.max(.minimumItemWidth, 0) * cast(f32, .visibleItemCount())
        case .Fixed:   width = Math.max(.fixedItemWidth, .minimumItemWidth) * cast(f32, .visibleItemCount())
        case .Content: width = .contentWidth()
        }

        let padding = .padding
        return Math.Point{width + padding.x + padding.z, .barHeight + padding.y + padding.w}
    }

    mtd impl onPaint(evt: *PaintEvent)
    {
        let painter = evt.paintContext.painter
        let theme   = .theme()
        let colors  = .themeColors()
        let rects   = .themeRects()
        let metrics = .themeMetrics()

        var barRect = .clientRect()
        barRect.height = .barHeight
        switch #complete .barForm
        {
        case .Transparent:
            break

        case .FlatRound:
            theme.drawSubRect(painter, barRect, ref rects.tabBar_FlatRoundBk, colors.tabBar_FlatBk)

        case .Round:
            theme.drawSubRect(painter, barRect, ref rects.tabBar_RoundBk, colors.tabBar_RoundBk)

        // A flat bar of words stands on one hairline, which the underline of the active tab is drawn
        // over.
        case .Flat:
            let lineSize = metrics.separator_HairlineSize
            painter.fillRect(barRect, colors.tabBar_FlatBk)
            painter.fillRect(Math.Rectangle{barRect.x, barRect.bottom() - lineSize, barRect.width, lineSize}, colors.tabBar_FlatLine)
        }

        var viewRect = .clientRect()
        viewRect.moveTop(.barHeight)
        switch #complete .viewForm
        {
        case .None:  break
        case .Flat:  theme.drawSubRect(painter, viewRect, ref rects.tabView_FlatBk, colors.tabView_FlatBk)
        case .Round: theme.drawSubRect(painter, viewRect, ref rects.tabView_RoundBk, colors.tabView_RoundBk)
        }

        // Paint all except selected one, which will be painted last
        if .selectedIndex < .items.count
        {
            let selected = unwrap .items[.selectedIndex]
            if not selected.visible
            {
                return
            }

            let itemRect = .itemBarRect()
            for idx in .firstVisibleIndex until cast(u32, .items.count)
            {
                if idx == .selectedIndex
                {
                    continue
                }

                let v = unwrap .items[idx]
                if not v.visible
                {
                    continue
                }

                if v.pos + v.width > itemRect.right()
                {
                    break
                }

                .paintItem(painter, v, cast(u32, idx))
            }

            // Paint selected item
            .paintItem(painter, selected, .selectedIndex)

            // Tabs made of words select with one moving Arc underline. Shaped tabs carry their own
            // state.
            if .hasSelectionRail and (.itemForm == .Flat or .itemForm == .Transparent)
            {
                painter.fillRect(.selectionRail, colors.tabItem_FlatSelected)
            }
        }
    }

    mtd impl onResizeEvent(_: *ResizeEvent)
    {
        if .visibleItemCount() == 0
        {
            return
        }

        .computeTabLayout()
        .ensureVisible(.selectedIndex)

        let railChannel = AnimationChannel.from("Gui.Tab.SelectionRail")
        if not .app().animator.isActive(me, railChannel)
        {
            .selectionRail    = .selectionRailRect(.selectedIndex)
            .hasSelectionRail = true
        }

        let curItem = unwrap .items[.selectedIndex]
        let curView = curItem.view
        if curView
        {
            var clientRect = .clientRect()
            clientRect.moveTop(.barHeight)
            clientRect.applyPadding(.padding)
            curView.setPosition(clientRect)
        }
    }

    mtd impl onMouseEvent(evt: *MouseEvent)
    {
        let hit = .hitTest(evt.surfacePos)
        if hit != .hotIndex
        {
            .hotIndex = hit
            .invalidate()
        }

        if hit == Swag.U32.Max
        {
            evt.accepted = false
            return
        }

        switch evt.kind
        {
        case .Leave:
            if .hotIndex != Swag.U32.Max
            {
                .hotIndex = Swag.U32.Max
                .invalidate()
            }

        case .Pressed:
            if evt.button == .Left
            {
                if hit != Swag.U32.Max
                {
                    .setSelectedIndex(hit)
                }
            }

        default:
            break
        }
    }

    // Arrow keys move between adjacent tabs; Home and End select the edges.
    mtd impl onKeyEvent(evt: *KeyEvent)
    {
        evt.accepted = false
        if evt.kind != .Pressed or .visibleItemCount() == 0
        {
            return
        }

        var index = .selectedIndex
        switch evt.key
        {
        case .Left, .Up:    index = .nextVisibleIndex(index, -1)
        case .Right, .Down: index = .nextVisibleIndex(index, 1)
        case .Home:         index = .nearestVisibleIndex(0)
        case .End:          index = .nearestVisibleIndex(cast(u32, .items.count) - 1)
        default:            return
        }

        .setSelectedIndex(index)
        evt.accepted = true
    }
}

private impl Tab
{
    mtd showPopup(x, y: f32)
    {
        let popup = PopupListCtrl.create(me)
        .popup = popup
        for itemMaybe in .items
        {
            let item = unwrap itemMaybe
            if not item.visible
            {
                continue
            }

            popup.addItem(item.name.text, item.id, item.icon, item.userData0)
        }

        if .selectedIndex < .items.count
        {
            popup.setSelectedIndex(.visibleIndexForItem(.selectedIndex))
        }

        // The popup goes first: who hears of the selection can change the tabs and what they show.
        popup.sigClosed = func|tab = me|(_, idx)
        {
            tab.hidePopup()
            let index = idx == Swag.U32.Max ? idx : tab.itemIndexAtVisibleIndex(idx)
            if index != Swag.U32.Max
            {
                tab.setSelectedIndex(index)
            }
        }

        popup.show(x, y)
    }

    mtd hidePopup()
    {
        Swag.assert(.popup != null)
        .popup.destroy()
        .popup = null
    }

    mtd visibleItemCount()->u64
    {
        var count: u64
        for itemMaybe in .items
        {
            let item = unwrap itemMaybe
            if item.visible
            {
                count += 1
            }
        }

        return count
    }

    mtd nearestVisibleIndex(from: u32)->u32
    {
        if .visibleItemCount() == 0
        {
            return Swag.U32.Max
        }

        let start = Math.min(from, cast(u32, .items.count) - 1)
        for distance in 0 until .items.count
        {
            let right = cast(u64, start) + distance
            if right < .items.count
            {
                let item = unwrap .items[right]
                if item.visible
                {
                    return cast(u32, right)
                }
            }

            if distance <= cast(u64, start)
            {
                let left = start - cast(u32, distance)
                let item = unwrap .items[left]
                if item.visible
                {
                    return left
                }
            }
        }

        return Swag.U32.Max
    }

    mtd nextVisibleIndex(from: u32, direction: s32)->u32
    {
        var index = cast(s64, from) + direction
        while index >= 0 and index < cast(s64, .items.count)
        {
            let item = unwrap .items[index]
            if item.visible
            {
                return cast(u32, index)
            }

            index += direction
        }

        return from
    }

    mtd visibleIndexForItem(index: u32)->u32
    {
        Swag.assert(index < .items.count)
        let target = unwrap .items[index]
        Swag.assert(target.visible)
        var visibleIndex: u32
        for itemMaybe, itemIndex in .items
        {
            let item = unwrap itemMaybe
            if cast(u32, itemIndex) == index
            {
                return visibleIndex
            }

            if item.visible
            {
                visibleIndex += 1
            }
        }

        return Swag.U32.Max
    }

    mtd itemIndexAtVisibleIndex(index: u32)->u32
    {
        var visibleIndex: u32
        for itemMaybe, itemIndex in .items
        {
            let item = unwrap itemMaybe
            if not item.visible
            {
                continue
            }

            if visibleIndex == index
            {
                return cast(u32, itemIndex)
            }

            visibleIndex += 1
        }

        return Swag.U32.Max
    }

    mtd itemBarRect()->Math.Rectangle
    {
        var rect = .paddedClientRect()
        if .buttonPopup
        {
            rect.setRight(.buttonPopup.position.x - .themeMetrics().tabBar_PopupButtonMargin)
        }

        return rect
    }

    mtd selectionRailRect(index: u32)->Math.Rectangle
    {
        let item    = unwrap .items[index]
        let metrics = .themeMetrics()
        let size    = metrics.tabItem_RailSize
        var rail    = Math.Rectangle{item.pos, .barHeight - size, item.width, size}
        rail.inflate(-Math.min(metrics.tabItem_RailMargin, rail.width / 3), 0)
        return rail
    }

    mtd hitTest(surfacePos: Math.Point)->u32
    {
        let pos = .surfaceToLocal(surfacePos)
        if pos.y >= .barHeight
        {
            return Swag.U32.Max
        }

        let rect = .itemBarRect()
        for idx in .firstVisibleIndex until cast(u32, .items.count)
        {
            let v = unwrap .items[idx]
            if not v.visible
            {
                continue
            }

            if v.pos + v.width > rect.right()
            {
                break
            }

            if pos.x >= v.pos and pos.x < v.pos + v.width
            {
                return cast(u32, idx)
            }
        }

        return Swag.U32.Max
    }

    // Returns the width one tab needs for its label, its optional icon, its count, and the item
    // padding.
    mtd itemContentWidth(v: *TabItem)->f32
    {
        var result = .itemLabelWidth(v)
        if not v.count.isEmpty()
        {
            result += TabCountGap + Painter.measureString(v.count, .countFont()).width
        }

        return result + .itemPadding
    }

    // Returns the width of the label of one tab and of its optional icon.
    mtd itemLabelWidth(v: *TabItem)->f32
    {
        let font   = nnFont(.font().regular)
        var result = measureLabel(me, v.item.name.text, font)
        if v.item.icon.isValid()
        {
            result += v.item.icon.sizeX + .themeMetrics().iconText_Margin
        }

        return result
    }

    // Measures the bounded name of a tab, without its icon, count or padding.
    public func measureLabel(owner: *Wnd, name: string, font: *Font)->f32
    {
        return Math.min(Painter.measureStringSnapped(name, font, deviceScale: owner.deviceScale()),
                        owner.themeMetrics().tabItem_MaxLabelWidth)
    }

    // Fits a plain tab name to its available width and the theme's name limit, keeping its ends.
    public func fitLabel(owner: *Wnd, name: string, font: *Font, available: f32)->String
    {
        let width = Math.min(available, owner.themeMetrics().tabItem_MaxLabelWidth)
        return Painter.elideStringMiddle(name, font, width, owner.deviceScale())
    }

    // Returns the fixed-width font a count is set in, a step under the label.
    mtd countFont()->*Font => .theme().createDefaultFontFs(.themeMetrics().defaultFontSize - 1)

    // Returns the width every tab needs side by side under the content policy.
    mtd contentWidth()->f32
    {
        var result = 0_f32
        for vMaybe in .items
        {
            let v = unwrap vMaybe
            if not v.visible
            {
                continue
            }

            result += Math.max(.itemContentWidth(v), .minimumItemWidth)
        }

        return result
    }

    mtd computeTabLayout()
    {
        let rect = .itemBarRect()

        .mostRightPos = rect.x
        switch .layout
        {
        case .Equal:
            var w = cast(f32, (rect.width / .visibleItemCount()))
            w = Math.max(w, .minimumItemWidth)
            for vMaybe in .items
            {
                let vIt = unwrap vMaybe
                if not vIt.visible
                {
                    vIt.width = 0
                    continue
                }

                vIt.width     = w
                .mostRightPos += w
            }

        case .Fixed:
            let w = Math.max(.fixedItemWidth, .minimumItemWidth)
            for vMaybe in .items
            {
                let vIt = unwrap vMaybe
                if not vIt.visible
                {
                    vIt.width = 0
                    continue
                }

                vIt.width     = w
                .mostRightPos += w
            }

        case .Content:
            for vMaybe in .items
            {
                let vIt = unwrap vMaybe
                let v   = vIt
                if not v.visible
                {
                    v.width = 0
                    continue
                }

                v.width       = .itemContentWidth(v)
                .mostRightPos += v.width
            }
        }

        // The first word of a bar of words stands on the bar's edge, in line with the title or the
        // text above it; the air before it would only push it in.
        var x = rect.x
        if .layout == .Content and (.itemForm == .Flat or .itemForm == .Transparent)
        {
            x -= .itemPadding * 0.5
        }

        // The tabs overflow, or not, whichever of them the bar starts with.
        let overflows = Math.round(x + .mostRightPos - rect.x) > .paddedClientRect().right()

        .mostRightPos = Math.round(rect.x)
        for idx in .firstVisibleIndex until cast(u32, .items.count)
        {
            let v = unwrap .items[idx]
            if not v.visible
            {
                v.pos = x
                continue
            }

            let left = Math.round(x)
            x += v.width
            let right = Math.round(x)
            v.pos         = left
            v.width       = Math.max(right - left, .minimumItemWidth)
            .mostRightPos = right
        }

        .updatePopupButton(overflows)
    }

    // Keeps the button that lists the tabs of a bar too narrow to show them all.
    mtd updatePopupButton(overflows: bool)
    {
        if overflows
        {
            let barRect = .paddedClientRect()
            let metrics = .themeMetrics()

            if not .buttonPopup
            {
                let btnPopup = IconButton.create(me, .theme().icon(ThemeIcons.ChevronDown, metrics.tabBar_PopupButtonGlyph), {})
                .buttonPopup = btnPopup
                btnPopup.setForm(.Circle)
                btnPopup.sigPressed += func|tab = me|(btn)
                {
                    var rect = btn.surfaceRect()
                    tab.showPopup(rect.x, rect.y + btn.position.height)
                }
            }

            let size = metrics.tabBar_PopupButtonSize
            .buttonPopup.setPosition(Math.Rectangle{barRect.right() - size - metrics.tabBar_PopupButtonMargin, (.barHeight - size) * 0.5, size, size})
        }
        else if .buttonPopup or .firstVisibleIndex
        {
            .firstVisibleIndex = 0
            if .buttonPopup
            {
                .buttonPopup.destroy()
                .buttonPopup = null
            }

            .computeTabLayout()
        }
    }

    mtd ensureVisible(idx: u32)
    {
        let rect = .itemBarRect()
        Swag.assert(idx < .items.count)
        let item = unwrap .items[idx]
        Swag.assert(item.visible)
        if idx < .firstVisibleIndex or item.pos + item.width >= rect.right()
        {
            .firstVisibleIndex = idx
            var x = rect.right() - item.width
            while .firstVisibleIndex
            {
                let previousIndex = .firstVisibleIndex - 1
                let previous      = unwrap .items[previousIndex]
                if previous.visible
                {
                    x -= previous.width
                    if x < rect.x
                    {
                        break
                    }
                }

                .firstVisibleIndex -= 1
            }

            .computeTabLayout()
        }
    }
}

impl Tab
{
    // Creates an empty, keyboard-focusable tab control.
    #[Swag.Discardable]
    func create(parent: *Wnd, position: Math.Rectangle = {}, id: maybe WndId = null)->*Tab
        where result keeps parent
        where ends parent.children
    {
        Swag.assert(parent != null)
        let result = Wnd.create!{Tab}(parent, null, position, id)
        result.focusPolicy = .Tab
        result.wndFlags    |= .NoFocusRing
        result.setForm(.Flat)
        return result
    }

    // Applies a coordinated predefined presentation and width policy.
    mtd setForm(form: TabForm)
    {
        switch #complete form
        {
        // Tabs of words are as wide as their words, with the same air between each two.
        case .Flat:
            .barForm     = .Flat
            .itemForm    = .Flat
            .viewForm    = .Flat
            .layout      = .Content
            .itemPadding = .themeMetrics().tabItem_WordGap
            .barHeight   = .themeMetrics().tabBar_FlatHeight

        case .Round:
            .barForm   = .Transparent
            .itemForm  = .Round
            .viewForm  = .Round
            .layout    = .Fixed
            .barHeight = .themeMetrics().tabBar_RoundHeight

        case .Button:
            .viewForm  = .None
            .barForm   = .Round
            .itemForm  = .Button
            .layout    = .Content
            .barHeight = .themeMetrics().tabBar_ButtonHeight

        case .PushButton:
            .viewForm  = .None
            .barForm   = .Transparent
            .itemForm  = .PushButton
            .layout    = .Content
            .barHeight = .themeMetrics().tabBar_ButtonHeight
        }

        .sendResizeEvent()
        .invalidate()
    }

    // Replaces the bar, item, and selected-page presentation independently.
    mtd setForms(bar: TabBarForm, item: TabItemForm, view: TabViewForm)
    {
        .barForm  = bar
        .itemForm = item
        .viewForm = view
        .sendResizeEvent()
        .invalidate()
    }

    // Configures width measurement and validates non-negative sizing values.
    mtd setLayout(layout: TabLayout, minimumItemWidth = 25_f32, fixedItemWidth = 100_f32, itemPadding = 25_f32)
    {
        Swag.assert(minimumItemWidth >= 0)
        Swag.assert(fixedItemWidth >= 0)
        Swag.assert(itemPadding >= 0)
        .layout           = layout
        .minimumItemWidth = minimumItemWidth
        .fixedItemWidth   = fixedItemWidth
        .itemPadding      = itemPadding
        .sendResizeEvent()
        .invalidate()
    }

    // Enables or disables the standard covered cross-fade-and-arrival transition between owned pages.
    mtd setPageTransitions(enabled: bool)
    {
        .pageTransitions = enabled
        if not enabled and .selectedIndex < .items.count
        {
            let item = unwrap .items[.selectedIndex]
            let view = item.view
            if view
            {
                .app().animator.cancel(view, AnimationChannel.from("Gui.Page.Opacity"))
                view.resetPresentation()
            }
        }
    }

    // Appends a tab and transfers ownership of its optional page view to this control.
    //
    // The first tab added becomes the selected one; the page of any later tab starts hidden.
    #[Swag.Discardable]
    mtd addItem(name: string, icon: Icon = {}, view: maybe *Wnd = null)->*TabItem
        where .children keeps view
        where view.parent keeps me
        where ends .children
        where ends .items
        where ends view
        where result keeps .items
        where result keeps icon
    {
        let isFirst = .selectedIndex == Swag.U32.Max
        if view
        {
            if isFirst
            {
                view.wndFlags &= ~.Hidden
            }
            else
            {
                view.wndFlags |= .Hidden
            }

            view.setParent(me)
        }

        let item = .items.allocate()
        item.view = view
        item.name = name
        item.icon = icon
        .items.add(item)
        if isFirst
        {
            .selectedIndex = 0
        }

        .sendResizeEvent()
        .invalidate()
        return item
    }

    // Replaces the label of one tab and measures the bar again around the new wording.
    //
    // A language switch is what needs this. Under the `Content` policy a tab is exactly as wide as
    // its label, so a renamed tab that is not measured again keeps the width of the wording it no
    // longer shows — and the strip either clips the new label or leaves a gap where the old one
    // ended.
    mtd setItemName(index: u32, name: string)
        where ends any TabItem.name
    {
        Swag.assert(index < .items.count)
        let item = unwrap .items[index]
        item.name = name
        .sendResizeEvent()
        .invalidate()
        .invalidateLayout()
    }

    // Sets a reading after a tab label, such as a count, or removes it with `null`.
    //
    // Resizes the tab bar to fit the new reading.
    mtd setItemCount(index: u32, count: maybe string)
    {
        Swag.assert(index < .items.count)
        let item = unwrap .items[index]
        item.count = count orelse ""
        .sendResizeEvent()
        .invalidate()
    }

    // Shows or hides one tab while preserving its item index and owned page.
    //
    // A hidden item is omitted from the bar, overflow popup, pointer hit testing, and keyboard
    // navigation. Hiding the selected item selects the nearest visible item, or clears selection
    // when every item is hidden.
    mtd setItemVisible(index: u32, visible: bool)
    {
        Swag.assert(index < .items.count)
        let item = unwrap .items[index]
        if item.visible == visible
        {
            return
        }

        .closePopups()
        .app().animator.cancel(me, AnimationChannel.from("Gui.Tab.SelectionRail"))
        .hotIndex         = Swag.U32.Max
        .hasSelectionRail = false
        item.visible      = visible
        if not visible and .selectedIndex == index
        {
            item.view?.hide()
            .selectedIndex = .nearestVisibleIndex(index)
            if .selectedIndex < .items.count
            {
                let selected = unwrap .items[.selectedIndex]
                selected.view?.show()
            }

            .sigSelectionChanged.call(me)
        }
        else if visible and .selectedIndex == Swag.U32.Max
        {
            .selectedIndex = index
            item.view?.show()
            .sigSelectionChanged.call(me)
        }

        if .selectedIndex < .items.count
        {
            .ensureVisible(.selectedIndex)
        }

        .sendResizeEvent()
        .invalidate()
    }

    // Removes one tab, destroys its owned page, and selects the nearest remaining tab.
    mtd removeItemAt(index: u32)
        where ends .items
        where drops TabItem
    {
        Swag.assert(index < .items.count)
        .closePopups()
        .app().animator.cancel(me, AnimationChannel.from("Gui.Tab.SelectionRail"))

        let oldSelectedIndex = .selectedIndex
        let wasSelected      = oldSelectedIndex == index
        let item             = unwrap .items[index]
        item.view?.destroy()
        .items.deleteAt(index)

        if .items.isEmpty()
        {
            .selectedIndex     = Swag.U32.Max
            .firstVisibleIndex = 0
        }
        else if oldSelectedIndex > index and oldSelectedIndex < Swag.U32.Max
        {
            .selectedIndex = oldSelectedIndex - 1
        }
        else if wasSelected or oldSelectedIndex >= .items.count
        {
            .selectedIndex = .nearestVisibleIndex(index)
            if .selectedIndex < .items.count
            {
                let selected = unwrap .items[.selectedIndex]
                selected.view?.show()
            }
        }

        if wasSelected
        {
            .sigSelectionChanged.call(me)
        }

        .sendResizeEvent()
        .invalidate()
    }

    // Removes all tabs and destroys every page view previously transferred to the control.
    mtd clear()
        where ends .items
        where drops TabItem
    {
        let hadSelection = .selectedIndex < .items.count
        .closePopups()
        for itemMaybe in .items
        {
            let item = unwrap itemMaybe
            item.view?.destroy()
        }

        .items.clear()
        .selectedIndex     = Swag.U32.Max
        .firstVisibleIndex = 0
        .hasSelectionRail  = false
        .app().animator.cancel(me, AnimationChannel.from("Gui.Tab.SelectionRail"))
        if hadSelection
        {
            .sigSelectionChanged.call(me)
        }

        .sendResizeEvent()
        .invalidate()
    }

    // Selects one tab and emits a change signal when the effective item changes.
    mtd setSelectedIndex(index: u32)
        where ends any Application.animator.animations
    {
        Swag.assert(index < .items.count)
        let selectedItem = unwrap .items[index]
        Swag.assert(selectedItem.visible)
        if .selectedIndex == index
        {
            return
        }

        let oldIndex = .selectedIndex
        var oldView: maybe *Wnd
        if oldIndex < .items.count
        {
            let oldItem = unwrap .items[oldIndex]
            oldView = oldItem.view
        }

        .selectedIndex = index
        let newItem = unwrap .items[.selectedIndex]
        let newView = newItem.view
        if .pageTransitions and newView
        {
            let direction = oldIndex < index ? 1_f32 : -1_f32
            discard .app().animator.transitionPage(oldView, newView, direction)
        }
        else
        {
            oldView?.hide()
            newView?.show()
        }

        .ensureVisible(index)
        let destination = .selectionRailRect(index)
        if not .hasSelectionRail
        {
            .selectionRail    = oldIndex < .items.count ? .selectionRailRect(oldIndex) : destination
            .hasSelectionRail = true
        }

        var options: AnimationOptions
        options.duration = Time.Duration.fromSeconds(.themeMetrics().motion_QuickSeconds)
        options.easing   = .EaseOut
        discard .app().animator.animateRectangleBorrowed(me,
                                                         AnimationChannel.from("Gui.Tab.SelectionRail"),
                                                         ref .selectionRail,
                                                         ref destination,
                                                         func|tab=me|(_, value)
                                                         {
                                                             tab.selectionRail = value
                                                         },
                                                         options)

        .sigSelectionChanged.call(me)

        .sendResizeEvent()
        .invalidate()
    }

    // Returns the selected item, or null when the control is empty.
    mtd const selectedItem()->maybe *TabItem
    {
        if .selectedIndex >= .items.count
        {
            return null
        }

        return unwrap .items[.selectedIndex]
    }
}

private impl Tab
{
    mtd closePopups()
    {
        if .popup
        {
            .hidePopup()
        }

        if .buttonPopup
        {
            .buttonPopup.destroy()
            .buttonPopup = null
        }
    }
}
