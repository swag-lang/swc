using Core, Pixel

// Selects how a popup menu is positioned around its anchor point.
public enum PopupPosition
{
    TopLeft                // Places the popup's top-left corner at the anchor.
    TopRight               // Places the popup's top-right corner at the anchor, for a menu opened from the end of a line.
    AnchorTopCenter        // Centers the popup below the anchor.
    AnchorBottomCenter     // Centers the popup above the anchor.
}

// Selects the side on which a popup menu opens its child menus.
public enum SubmenuDirection
{
    Automatic     // Opens right when it fits, otherwise left.
    Left          // Opens child menus on the left and points their markers left.
    Right         // Opens child menus on the right and points their markers right.
}

// Configures menu presentation.
#[Swag.EnumFlags]
public enum MenuFlags
{
    None = 0          // Shows command shortcut labels.
    HideShortcuts     // Hides command shortcut labels.
}

// Answers the label of a menu item every time the menu computes its layout.
//
// An item built from a literal keeps the wording it was built with, because the string is
// copied into the item once. An item built from a resolver reads its label again on every
// layout, the way an item driven by a command identifier already does, which is what lets a
// menu bar follow a language switch.
public alias MenuLabelResolver = func()->string

// Draws the picture of a column header inside 'rect', in the local coordinates of 'menu'.
public alias MenuArtPainter = func(menu: *MenuCtrl, painter: *Pixel.Painter, rect: Math.Rectangle)

// Stores one command, submenu, or separator in a [[Gui.MenuCtrl]].
public struct PopupMenuItem
{
    public
    {
        using item: Item       // Embedded label, icon, identifier, and user data.
        shortcut:   String     // Optional shortcut, drawn as key caps at the end of the entry.

        // Re-reads 'name' on every layout, or `null` when the label was set once.
        nameResolver: maybe MenuLabelResolver

        // A second, fainter line under the label: what choosing the entry gives.
        //
        // Set it before the menu is shown. Only popup menus draw it.
        detail: String

        #[Swag.View]
        late popup: *MenuCtrl     // Child menu this item opens, for a submenu item.
        pos:        f32           // Leading edge along the menu axis, set by the layout pass.
        size:       f32           // Extent along the menu axis, set by the layout pass.
        rg:         CommandStateEvent.RenderingHint     // Rendering hint, such as membership of an exclusive group.
        separator:  bool          // Whether the item is a separator.
        label:      bool          // Whether the item is the label opening a group of a popup, never chosen.
        disabled:   bool          // Whether the item cannot be chosen.
        checked:    bool          // Whether the item shows a check or radio mark.
        hidden:     bool          // Whether the item is left out of the menu.
        critical:   bool          // Whether the item destroys something: its words take the critical ink.
    }

    submenuOpensLeft: bool     // Resolved opening side used by layout and painting.
    arguments:        Array!{String}
    commandId:        String         // Owns a dynamically supplied identifier for as long as this item exists.
    note:             bool           // Readable information in a popup, never chosen.
    #[Swag.View]
    widget:           maybe *Wnd     // Interactive child placed in this popup row.
    dismissOnClick:   bool           // Whether a click in the child dismisses the popup.
    widgetFullWidth:  bool           // Whether the child spans the popup content instead of the text column.
    collapsed:        bool           // Whether the entry is a separator with nothing to separate, which takes no room.
    columnBreak:      bool           // Whether the entry is the marker that opens the next column.
    art:              maybe MenuArtPainter     // Picture drawn above the label of a column header.
    artSize:          Math.Vector2   // Width and height of that picture.
    column:           u32            // Column the layout pass put the entry in.
    columnLeft:       f32            // Leading edge of that column, from the content edge.
    columnWidth:      f32            // Width of that column.
}

public impl PopupMenuItem
{
    // Copies the command-line tokens posted when the item is chosen.
    //
    // With tokens, the item keeps its own label, icon, shortcut and check mark.
    // The command still supplies visibility and availability. An empty slice
    // restores ordinary command presentation. A popup opened with command dispatch
    // disabled returns only the selected identifier.
    mtd setArguments(arguments: [..] const string)
        where ends .arguments
    {
        .arguments.clear()
        for argument in arguments
        {
            .arguments.add(argument)
        }
    }
}

// Displays either a persistent menu bar or a modal popup menu.
public struct MenuCtrl
{
    public
    {
        using frameWnd: FrameWnd     // Embedded frame behavior and presentation.

        sigCommandSelected: SigArray!{func||(*Wnd, WndId)}            // Emitted after a command is selected.
        onPrepareItem:      maybe func(*MenuCtrl, *PopupMenuItem)     // Updates an item before menu layout is computed.

        readonly
        {
            flags: MenuFlags = None             // Active presentation options.
            submenuDirection: SubmenuDirection = SubmenuDirection.Automatic     // Preferred side for child menus.
            items: ArrayPtr!{PopupMenuItem}     // Commands, submenus, and separators in display order.
        }
    }

    paddingSel:              f32        = 4                // Selection-background padding.
    hotIdx:                  u32        = Swag.U32.Max     // Item currently under the pointer.
    selectedIdx:             u32        = Swag.U32.Max     // Item selected by keyboard navigation.
    bar:                     bool                          // Whether this control is a persistent menu bar.
    endModal:                bool                          // Whether the active modal loop should end.
    endModalArguments:       Array!{String}
    endModalResult:          maybe WndId                   // Selected command, or `null` when dismissed.
    #[Swag.View]
    ownerMenu:               maybe *MenuCtrl               // Parent menu for a submenu.
    #[Swag.View]
    subVisible:              maybe *MenuCtrl               // Currently visible submenu.
    #[Swag.View]
    timer:                   maybe *Timer                  // Delayed submenu-opening timer.
    dirtyLayout:             bool                          // Whether item bounds need recomputing.
    paintByFrame:            bool                          // Whether the frame paints an anchored popup.
    popupBarItemIdx:         u32        = Swag.U32.Max     // Owning menu-bar item for an anchored popup.
    popupBarItemSurfaceRect: Math.Rectangle                // Owning menu-bar item bounds in surface coordinates.
    #[Swag.View]
    popupAnchorButton:       maybe *IconButton             // Icon button identified while its popup is open.
    popupButtonOpensUp:      bool                          // Whether an anchored menu opens above its button.
    #[Swag.View]
    accessKeyRestoreFocus:   maybe *Wnd = null             // Focus to restore when an access-key-opened bar menu closes.
    ignoreNextRelease:       bool                          // Whether to ignore the release that opened the popup.
    popupHasGlyphs:          bool                          // Whether visible popup entries need the shared glyph column.
    columnCount:             u32        = 1                // Columns the layout pass found.
    #[Swag.View]
    widgetHoverTarget:       maybe *Wnd                    // Deepest hosted child currently under the pointer.
    widgetPointerPos:        Math.Point                    // Last pointer position delivered to the hosted child.
}

public impl IWnd for MenuCtrl
{
    private mtd paintBar(painter: *Painter)
    {
        let theme   = .theme()
        let colors  = .themeColors()
        let rects   = .themeRects()
        let metrics = .themeMetrics()

        if .dirtyLayout
        {
            .dirtyLayout = false
            .computeLayoutBar()
        }

        // Back
        let clientRect = .clientRect()
        if .backgroundStyle != .Transparent
        {
            theme.drawSubRect(painter, clientRect, ref rects.menuBar_Bk, colors.menuBar_Bk)
            theme.drawSubRect(painter, clientRect, ref rects.menuBar_Border, colors.menuBar_Border)
        }

        var labelPos:       Math.Rectangle
        var colorText:      Color
        var colorRightText: Color

        for i, idx in .items
        {
            let it = unwrap i
            if it.hidden
            {
                continue
            }

            if it.separator
            {
                continue
            }

            labelPos = .getBarLabelRect(i)

            var format: RichStringFormat
            colorText      = it.disabled ? colors.popupItem_DisabledText : colors.popupItem_Text
            colorRightText = it.disabled ? colors.popupItem_DisabledText : colors.popupItem_RightText

            // Back selection
            let selected = not it.disabled and (.hotIdx == idx or .selectedIdx == idx)
            var colorSel: Color
            if selected
            {
                colorSel       = colors.menuBar_SelectedBk
                colorText      = colors.menuBar_SelectedText
                colorRightText = colors.popupItem_HotRightText
            }

            var backPos = labelPos
            backPos.x     -= metrics.menuBar_SpaceBetween * 0.5
            backPos.width += metrics.menuBar_SpaceBetween
            if selected
            {
                theme.drawSubRect(painter, backPos, ref rects.menuBar_SelectedBk, colorSel)
            }

            // Icon
            if it.icon.isValid()
            {
                var icon = it.icon
                icon.sizeX, icon.sizeY = metrics.menuPopup_IconSize
                icon.paint(painter, labelPos.x, opticalTop(.font(), labelPos.vertCenter(), icon.sizeY), colorText)
            }

            // Text
            theme.setTextColors(ref format, colorText)
            format.horzAlignment = .Left
            format.vertAlignment = .Center
            format.flags         = .Clip
            format.font          = .font()
            drawAccessKeyText(painter, labelPos, ref it.name, format, it.accessKey, .showsAccessKeys())
        }
    }

    private mtd paintPopup(painter: *Painter)
    {
        let theme   = .theme()
        let colors  = .themeColors()
        let rects   = .themeRects()
        let metrics = .themeMetrics()

        // The body floats beside its opener. The opener stays on its original surface;
        // an additional shadow around it would give it a different elevation from the menu.
        if not .paintByFrame
        {
            let subRect      = ref theme.rects.menuPopup_Shadow
            let anchorHeight = .getPopupBarAnchorHeight()
            let shadowY      = .popupButtonOpensUp ? 0 : anchorHeight
            theme.drawSubRect(painter, Math.Rectangle{0, shadowY, .position.width, .position.height - anchorHeight}, subRect, colors.menuPopup_Shadow)
        }

        // Back
        var clientRect = .getPopupBodyRect()
        if not .paintByFrame
        {
            theme.drawSubRect(painter, clientRect, ref rects.menuPopup_Bk, colors.menuPopup_Bk)
            theme.drawSubRect(painter, clientRect, ref rects.menuPopup_Border, colors.menuPopup_Border, interpol: .Pixel)
        }

        .paintPopupBarAnchor(painter)
        clientRect.applyPadding(.padding)

        var labelPos:       Math.Rectangle
        var colorText:      Color
        var colorRightText: Color

        for i, idx in .items
        {
            let it = unwrap i
            if it.hidden
            {
                continue
            }

            if it.columnBreak
            {
                let ruleX = clientRect.x + it.columnLeft - metrics.menuPopup_SeparatorHeight * 0.5
                painter.drawLine(ruleX, clientRect.y, ruleX, clientRect.bottom(), Pen.createSolid(colors.menuPopup_Separator))
                continue
            }

            if it.collapsed
            {
                continue
            }

            labelPos      = .itemRect(i)
            let spanRight = labelPos.right()

            if it.separator
            {
                let inset = metrics.menuPopup_SeparatorInset
                painter.drawLine(labelPos.x + inset, labelPos.vertCenter(), labelPos.right() - inset, labelPos.vertCenter(), Pen.createSolid(colors.menuPopup_Separator))
                continue
            }

            // A heading starts with the leftmost signs of its rows: glyphs when present, or
            // wording otherwise. Submenu markers stay at the trailing edge in either direction.
            if it.art
            {
                let art = Math.Rectangle{labelPos.x + (labelPos.width - it.artSize.x) * 0.5, labelPos.y, it.artSize.x, it.artSize.y}
                it.art(me, painter, art)
                let labelFont = theme.createDefaultFont(metrics.sectionLabel_FontSize, .SemiBold)
                let labelText = it.name.text.toUpper(.Unicode)
                let wording   = Painter.shapeRun(labelText, labelFont, letterSpacing: metrics.sectionLabel_LetterSpacing).metrics.width
                var caption   = labelPos
                caption.y      += it.artSize.y
                caption.height -= it.artSize.y
                caption.x      += (caption.width - wording) * 0.5
                caption.width  = wording + 1
                SectionLabel.paint(me, painter, caption, it.name.text)
                continue
            }

            if it.label
            {
                labelPos.x     += metrics.menuPopup_IconMargin
                labelPos.width -= metrics.menuPopup_IconMargin
                SectionLabel.paint(me, painter, labelPos, it.name.text)
                continue
            }

            colorText      = it.note ? colors.popupItem_Text : (it.disabled ? colors.popupItem_DisabledText : (it.critical ? colors.critical : colors.popupItem_Text))
            colorRightText = it.disabled ? colors.popupItem_DisabledText : colors.popupItem_RightText

            // Back selection
            var colorSel: Color
            let isHot = (.hotIdx == idx or .selectedIdx == idx) and not it.disabled
            if isHot
            {
                colorSel       = colors.popupItem_HotBk
                colorText      = it.critical ? colors.critical : colors.popupItem_HotText
                colorRightText = colors.popupItem_HotRightText
            }

            let markerColor  = it.disabled ? colors.popupItem_DisabledMarker : (isHot ? colors.popupItem_HotMarker : colors.popupItem_Marker)
            let submenuColor = it.disabled ? colors.popupItem_DisabledSubmenuMarker : (isHot ? colors.popupItem_HotSubmenuMarker : colors.popupItem_SubmenuMarker)

            var backPos = labelPos
            backPos.y      -= metrics.menuPopup_SpaceLines * 0.5
            backPos.height += metrics.menuPopup_SpaceLines
            backPos.inflate(.paddingSel, 0)
            theme.drawSubRect(painter, backPos, ref rects.menuPopup_HotBk, colorSel)

            var iconPos = labelPos
            iconPos.x += metrics.menuPopup_IconMargin

            var submenuMarkerX: f32
            labelPos.moveLeft(.popupHasGlyphs ? metrics.menuPopup_IconMargin + metrics.menuPopup_IconTextMargin + metrics.menuPopup_IconSize : metrics.menuPopup_IconMargin)
            labelPos.width -= metrics.menuPopup_IconSize

            if it.popup != null
            {
                labelPos.width -= metrics.chevron_Size + metrics.menuPopup_IconTextMargin
                submenuMarkerX = spanRight - metrics.chevron_Size + metrics.menuPopup_IconMargin * 0.5
            }

            // With a second line, the label takes the top of the row and the glyph, the mark and
            // the submenu arrow stay centred on the whole of it.
            let rowCenterY = labelPos.vertCenter()
            var detailPos  = labelPos
            if not it.detail.isEmpty()
            {
                let line = Math.max(.font().regular!.height, metrics.menuPopup_ItemHeight - metrics.menuPopup_SpaceLines)
                detailPos.y      += line - metrics.menuPopup_DetailOverlap
                detailPos.height -= line - metrics.menuPopup_DetailOverlap
                labelPos.height  = line
            }

            // Text
            var format: RichStringFormat
            theme.setTextColors(ref format, colorText)
            format.horzAlignment = .Left
            format.vertAlignment = .Center
            format.flags         = .Clip
            format.font          = .font()
            drawAccessKeyText(painter, labelPos, ref it.name, format, it.accessKey, .showsAccessKeys())

            // Everything standing on the entry's line — the check mark, the glyph, the
            // submenu arrow — is levelled with the wording, not with the row.
            let textCenterY = it.detail.isEmpty() ? labelPos.vertCenter() : rowCenterY

            if not it.detail.isEmpty()
            {
                let detailFont = theme.createDefaultFont(metrics.menuPopup_DetailSize)
                var shaped     = Painter.shapeRun(it.detail.toString(), detailFont)
                painter.pushClippingRect(detailPos)
                painter.drawShapedRun(detailPos.x, detailFont.opticalLineTop(detailPos.vertCenter()), ref shaped, detailFont,
                                      Brush.createSolid(it.disabled ? colors.popupItem_DisabledText : (isHot ? colors.popupItem_HotRightText : colors.popupItem_RightText)))
                painter.popClippingRect()
            }

            // Marker: a check mark for an option that is on, the dot of a radio button for the
            // entry of an exclusive group that is chosen. The other entries of the group carry
            // nothing: a ring on every one of them would say "choice" as many times as there
            // are entries, where the one dot already says which is taken.
            //
            // The mark closes the row at its trailing edge, in the column a submenu arrow takes,
            // so the wording of every entry starts at the same place whether it is on or not and
            // the leading column belongs to glyphs alone.
            if it.checked
            {
                var checkPos: Math.Rectangle
                checkPos.x = spanRight - metrics.menuPopup_IconSize + metrics.menuPopup_IconMargin * 0.5
                checkPos.y = opticalTop(.font(), textCenterY, metrics.menuPopup_IconSize)
                checkPos.width, checkPos.height = metrics.menuPopup_IconSize

                if it.rg.has(.ExclusiveGroup)
                {
                    theme.drawSubRect(painter, checkPos, ref rects.btnRadio_CheckedMark, markerColor)
                }
                else
                {
                    theme.drawSubRect(painter, checkPos, ref rects.btnCheck_CheckedMark, markerColor)
                }
            }

            if it.icon.isValid()
            {
                var icon = it.icon
                icon.sizeX, icon.sizeY = metrics.menuPopup_IconSize
                icon.paint(painter, iconPos.x, opticalTop(.font(), textCenterY, icon.sizeY), colorText)
            }

            if it.widget
            {
                continue
            }

            if not .flags.has(.HideShortcuts) and not it.shortcut.isEmpty()
            {
                let keysX = labelPos.right() - keyCapsWidth(me, it.shortcut)
                paintKeyCaps(me, painter, keysX, labelPos.vertCenter(), it.shortcut, isHot or it.disabled ? colorRightText : Color{})
            }

            // Submenu marker
            if it.popup != null
            {
                let glyph = it.submenuOpensLeft ? ThemeIcons.ChevronLeft : ThemeIcons.ChevronRight
                let icon  = theme.icon(glyph, metrics.chevron_Size)
                icon.paint(painter, submenuMarkerX, opticalTop(.font(), textCenterY, icon.sizeY), submenuColor)
            }
        }
    }

    mtd impl onPaint(evt: *PaintEvent)
    {
        .frameWnd.IWnd.onPaint(evt)
        if .bar
        {
            .paintBar(evt.paintContext.painter)
        }
        else
        {
            .paintPopup(evt.paintContext.painter)
        }
    }

    mtd impl onTimerEvent(_: *TimerEvent)
    {
        .hideSubVisible()
        .removeTimer()
        .showHotPopup()
    }

    // A resolver is read while the layout is computed, and a menu bar only recomputes it
    // when something marks it dirty. A longer translation also changes where every entry
    // after it starts, so the whole bar has to be measured again.
    mtd impl onNotifyEvent(evt: *NotifyEvent)
    {
        if evt.kind == .LanguageChanged
        {
            .dirtyLayout = true
        }
    }

    mtd impl onKeyEvent(evt: *KeyEvent)
    {
        .handleKeyboard(evt)
    }

    mtd impl onMouseEvent(evt: *MouseEvent)
    {
        // The child takes mouse capture when it opens. Keep the parent's hover if
        // the resulting Leave event still points at the same row.
        if evt.kind == .Leave and
           .subVisible and
           .hotIdx < .items.count and
           .hitTest(evt.surfacePos) == .hotIdx
        {
            return
        }

        // The pointer can have entered a hosted child before the menu receives Leave.
        // That event ends the menu's hover and must not be sent to the new target.
        let widgetItem = evt.kind == .Leave ? null : .widgetItemAt(evt.surfacePos)
        var widgetTarget: maybe *Wnd
        if widgetItem
        {
            let pos    = .surfaceToLocal(evt.surfacePos)
            let widget = unwrap widgetItem.widget
            widgetTarget = widget.windowAt(pos.x, pos.y, includeDisabled: false)
        }

        .updateWidgetHover(widgetTarget, evt.surfacePos)
        if widgetItem
        {
            .removeTimer()
            .hotIdx = Swag.U32.Max
            if evt.kind != .Move or evt.delta.x != 0 or evt.delta.y != 0
            {
                .selectedIdx = Swag.U32.Max
            }

            .invalidate()

            if widgetTarget
            {
                let menuHadCapture = .mouseCapture() == me
                let originalTarget = evt.target
                evt.target = widgetTarget
                widgetTarget.processEvent(evt)
                evt.target = originalTarget

                // Restore a popup's capture after an icon button handles the event. An
                // embedded menu leaves the pointer with the button for the usual click.
                if menuHadCapture and
                   widgetTarget is IconButton and
                   not .endModal and
                   (.mouseCapture() == null or .mouseCapture() == widgetTarget)
                {
                    .captureMouse()
                }
            }

            if widgetItem.dismissOnClick and evt.kind == .Released and evt.button == .Left
            {
                .setEndModal(null)
            }

            evt.accepted = true
            return
        }

        let hit = evt.kind == .Leave ? Swag.U32.Max : .hitTest(evt.surfacePos)
        if (evt.kind != .Move or evt.delta.x != 0 or evt.delta.y != 0) and hit != .hotIdx
        {
            // Timer to auto open/hide sub menus
            if not .bar
            {
                if not .timer
                {
                    .timer = .surface!.app.addTimer(300_ms, me)
                }

                .timer.restart()
            }

            let keepSubmenuSelection = hit == Swag.U32.Max and
                                       .subVisible and
                                       .selectedIdx < .items.count and
                                       .items[.selectedIdx]!.popup == .subVisible
            .hotIdx = hit
            if not keepSubmenuSelection
            {
                .selectedIdx = Swag.U32.Max
            }

            .invalidate()

            if hit != Swag.U32.Max
            {
                var p = .ownerMenu
                while p
                {
                    p.removeTimer()
                    p = p.ownerMenu
                }
            }
        }

        evt.accepted = true
        if .ignoreNextRelease and evt.kind == .Released and evt.button == .Left
        {
            .ignoreNextRelease = false
            return
        }

        if .hotIdx == Swag.U32.Max and .ownerMenu
        {
            .ownerMenu.onMouseEvent(evt)
            return
        }

        if .hotIdx == Swag.U32.Max and .bar and not .subVisible
        {
            evt.accepted = false
            return
        }

        // If this is a bar, then track sub popup if one is currently open
        if .bar and .subVisible and .hotIdx != Swag.U32.Max
        {
            .hideSubVisible()
            .removeTimer()
            .showHotPopup()
        }

        else if .bar and evt.kind == .Pressed and evt.button == .Left and .hotIdx != Swag.U32.Max
        {
            .hideSubVisible()
            .removeTimer()
            .showHotPopup()
            if .subVisible
            {
                .subVisible.ignoreNextRelease = true
            }
        }

        else if .bar and
                evt.kind == .Released and
                evt.button == .Left and
                .hotIdx != Swag.U32.Max and
                not .subVisible
        {
            .hideSubVisible()
            .removeTimer()
            .showHotPopup()
        }
        // On a popup menu, just react to press button
        else if evt.kind == .Released and evt.button == .Left
        {
            if .hotIdx != Swag.U32.Max
            {
                let hotItem = unwrap .items[.hotIdx]
                if hotItem.popup != null
                {
                    .hideSubVisible()
                    .removeTimer()
                    .showHotPopup()
                }
                else if not hotItem.separator and not hotItem.disabled
                {
                    .setEndModal(hotItem.id, hotItem.arguments.toSlice())
                }
            }
            else
            {
                .setEndModal(null)
            }
        }
    }
}

private impl MenuCtrl
{
    // Finds a hosted child row under a surface point.
    mtd widgetItemAt(surfacePos: Math.Point)->maybe *PopupMenuItem
    {
        let index = .hitTestPopup(surfacePos)
        if index == Swag.U32.Max
        {
            return null
        }

        let item = .items[index]
        if item and item.widget
        {
            return item
        }

        return null
    }

    // Gives the hosted child under the pointer its normal enter, move, and leave events.
    mtd updateWidgetHover(target: maybe *Wnd, surfacePos: Math.Point)
    {
        if target == .widgetHoverTarget
        {
            .widgetPointerPos = surfacePos
            return
        }

        if .widgetHoverTarget
        {
            var leave = MouseEvent{kind: .Leave, surfacePos: surfacePos}
            leave.target = .widgetHoverTarget
            .widgetHoverTarget.processEvent(ref leave)
        }

        .widgetHoverTarget = target
        .widgetPointerPos  = surfacePos
        if target
        {
            var enter = MouseEvent{kind: .Enter, surfacePos: surfacePos}
            enter.target = target
            target.processEvent(ref enter)
        }
    }

    mtd clearWidgetHover()
    {
        .updateWidgetHover(null, .widgetPointerPos)
    }
}

impl MenuCtrl
{
    private mtd shouldOpenSubmenuLeft(surfaceRect: Math.Rectangle, submenuWidth: f32)->bool
    {
        if .submenuDirection == .Left
        {
            return true
        }

        if .submenuDirection == .Right
        {
            return false
        }

        let popupParent   = unwrap .parent
        let bounds        = popupParent.clientRect()
        let metrics       = .themeMetrics()
        let parentTopLeft = popupParent.surfaceToLocal(Math.Point{surfaceRect.x, surfaceRect.y})
        let openRight     = parentTopLeft.x + surfaceRect.width - 2 * metrics.menuPopup_ShadowSize
        let openLeft      = parentTopLeft.x - submenuWidth + 2 * metrics.menuPopup_ShadowSize
        let margin        = metrics.menuPopup_WindowMargin
        if openRight + submenuWidth <= bounds.right() - margin
        {
            return false
        }

        if openLeft >= bounds.x + margin
        {
            return true
        }

        return parentTopLeft.x - bounds.x > bounds.right() - parentTopLeft.x - surfaceRect.width
    }

    private mtd resolveSubmenuDirections()
    {
        // Every submenu of a menu opens on one side, the side its widest one fits: chevrons that
        // point both ways on neighbouring entries read as two kinds of entry.
        let surfaceRect = .surfaceRect()
        var widest      = 0_f32
        for i in .items where i!.popup != null and not i.hidden
        {
            let item = i
            item.popup.updateState()
            item.popup.computeLayoutPopup()
            widest = Math.max(widest, item.popup.position.width)
        }

        let opensLeft = widest > 0 and .shouldOpenSubmenuLeft(surfaceRect, widest)
        for i in .items where i!.popup != null and not i.hidden
        {
            i.submenuOpensLeft = opensLeft
        }

        .invalidate()
    }

    private mtd hasPopupBarAnchor()->bool => (.popupBarItemIdx != Swag.U32.Max and .ownerMenu and .ownerMenu.bar) or .popupAnchorButton != null

    private mtd clearPopupBarAnchor()
    {
        .popupBarItemIdx = Swag.U32.Max
        .popupBarItemSurfaceRect.clear()
        .popupAnchorButton  = null
        .popupButtonOpensUp = false
    }

    private mtd setPopupBarAnchor(itemIdx: u32, itemSurfaceRect: Math.Rectangle)
    {
        .popupBarItemIdx         = itemIdx
        .popupBarItemSurfaceRect = itemSurfaceRect
    }

    private mtd setPopupButtonAnchor(button: *IconButton)
    {
        .popupAnchorButton       = button
        .popupBarItemSurfaceRect = button.surfaceRect()
        .popupButtonOpensUp      = button.arrowPosition == .RightUpward
    }

    internal mtd getPopupBarAnchorHeight()->f32
    {
        if not .hasPopupBarAnchor()
        {
            return 0
        }

        let gap = .popupAnchorButton ? .popupAnchorButton.menuAnchorGap(.popupButtonOpensUp) : .themeMetrics().menuPopup_AnchorGap
        return .popupBarItemSurfaceRect.height + gap
    }

    // The body must keep its gap and window clearance on the preferred side.
    private mtd popupButtonAnchorFits()->bool
    {
        let parent = unwrap .parent
        let shadow = .themeMetrics().menuPopup_ShadowSize
        let anchor = .popupBarItemSurfaceRect
        let local  = parent.surfaceToLocal(Math.Point{anchor.x, anchor.y})

        if .popupButtonOpensUp
        {
            return local.y - (.position.height - anchor.height - shadow) >= .themeMetrics().menuPopup_WindowMargin
        }

        return local.y - shadow + .position.height - shadow <= parent.position.height - .themeMetrics().menuPopup_WindowMargin
    }

    // Flip before abandoning the anchor when neither side has room for the complete menu.
    private mtd fitPopupButtonAnchor()
    {
        if .popupButtonAnchorFits()
        {
            return
        }

        .popupButtonOpensUp = not .popupButtonOpensUp
        .computeLayoutPopup()
        if .popupButtonAnchorFits()
        {
            return
        }

        .clearPopupBarAnchor()
        .computeLayoutPopup()
    }

    private mtd getPopupBarAnchorLocalRect()->Math.Rectangle
    {
        var result: #returntype = .popupBarItemSurfaceRect
        let surfaceRect         = .surfaceRect()
        result.x -= surfaceRect.x
        result.y -= surfaceRect.y
        return result
    }

    private mtd getBarItemHeight()->f32 => Math.min(.clientRect().height, .themeMetrics().menuBar_Height)

    private mtd getBarLabelRect(item: *PopupMenuItem)->Math.Rectangle
    {
        let clientRect = .clientRect()
        let height     = .getBarItemHeight()
        return Math.Rectangle{
            item.pos,
            clientRect.y + (clientRect.height - height) * 0.5,
            item.size,
            height}
    }

    private mtd getBarItemRect(item: *PopupMenuItem)->Math.Rectangle
    {
        let metrics = .themeMetrics()
        var result  = .getBarLabelRect(item)
        result.x     -= metrics.menuBar_SpaceBetween * 0.5
        result.width += metrics.menuBar_SpaceBetween
        return result
    }

    internal mtd getPopupBodyRect()->Math.Rectangle
    {
        let metrics             = .themeMetrics()
        var result: #returntype = .clientRect()
        let anchorHeight        = .getPopupBarAnchorHeight()
        if anchorHeight
        {
            result.height -= anchorHeight
            if not .popupButtonOpensUp
            {
                result.y += anchorHeight
            }
        }

        if not .paintByFrame
        {
            result.inflate(-metrics.menuPopup_ShadowSize)
        }

        return result
    }

    private mtd paintPopupBarAnchor(painter: *Painter)
    {
        if not .hasPopupBarAnchor()
        {
            return
        }

        let theme   = .theme()
        let colors  = .themeColors()
        let metrics = .themeMetrics()

        let anchorRect = .getPopupBarAnchorLocalRect()
        if anchorRect.isEmpty()
        {
            return
        }

        paintPopupOpener(me, painter, anchorRect, .popupAnchorButton)
        if .popupAnchorButton
        {
            .popupAnchorButton.paintMenuAnchorContent(painter, anchorRect, colors.menuBar_SelectedText)
            return
        }

        let i        = unwrap .ownerMenu!.items[.popupBarItemIdx]
        var labelPos = anchorRect
        labelPos.x     += metrics.menuBar_SpaceBetween * 0.5
        labelPos.width -= metrics.menuBar_SpaceBetween

        var format: RichStringFormat
        let colorText = i.disabled ? colors.popupItem_DisabledText : colors.menuBar_SelectedText
        theme.setTextColors(ref format, colorText)
        format.horzAlignment = .Left
        format.vertAlignment = .Center
        format.flags         = .Clip
        format.font          = .font()

        if i.icon.isValid()
        {
            var icon = i.icon
            icon.sizeX, icon.sizeY = metrics.menuPopup_IconSize
            icon.paint(painter, labelPos.x, opticalTop(.font(), labelPos.vertCenter(), icon.sizeY), colorText)
        }

        drawAccessKeyText(painter, labelPos, ref i.name, format, i.accessKey, .showsAccessKeys())
    }

    mtd setEndModal(result: maybe WndId, arguments: [..] const String = [])
    {
        .clearWidgetHover()
        .hideSubVisible()
        var p = me
        while p.ownerMenu
        {
            p.removeTimer()
            p.hide()
            p = p.ownerMenu
        }

        p.removeTimer()
        p.endModal       = true
        p.endModalResult = result
        p.endModalArguments.clear()
        for argument in arguments
        {
            p.endModalArguments.add(argument)
        }

        // A transient root disappears in the same input event as its selected leaf. Mark it
        // visually hidden now, but leave teardown to doModal: unregistering it while its mouse
        // event is still being dispatched can prevent the selected command from being posted.
        if not p.bar
        {
            p.wndFlags.add(.Hidden)
            p.parent!.invalidate()
        }

        if result != null
        {
            .sigCommandSelected.call(me, result)
        }

        if .bar
        {
            .hideSubVisible()
            let restore = .accessKeyRestoreFocus
            let surface = .surface
            .accessKeyRestoreFocus = null
            if restore and
               surface and
               surface.containsWindow(restore) and
               restore.focusPolicy != .None and
               restore.isEnabled() and
               restore.isVisible()
            {
                restore.setFocus()
            }
            else
            {
                .setFocus()
            }
        }

        if p.bar
        {
            p.selectedIdx = Swag.U32.Max
            p.hotIdx      = Swag.U32.Max
            p.subVisible  = null
            p.postSelectedCommand(p)
        }
    }

    private mtd postSelectedCommand(target: *Wnd)
    {
        let arguments = CommandLine.argumentViews(.endModalArguments.toSlice())
        target.postCommandEvent(.endModalResult, arguments.toSlice())
    }

    mtd hideSubVisible()
    {
        let capture = .mouseCapture()
        var submenuHadCapture = false
        while .subVisible
        {
            if capture == .subVisible or .subVisible.isAncestorOf(capture)
            {
                submenuHadCapture = true
            }

            .subVisible.ignoreNextRelease = false
            .subVisible.removeTimer()
            .subVisible.hide()
            .subVisible = .subVisible.subVisible
        }

        .selectedIdx = Swag.U32.Max

        // A hover timer can call this with no open submenu, including in an embedded panel.
        if .bar
        {
            .releaseMouse()
        }
        else if submenuHadCapture and not .mouseCapture()
        {
            .captureMouse()
        }
    }

    mtd removeTimer()
        where ends any Application.timersToDelete
    {
        if not .timer
        {
            return
        }

        .surface!.app.removeTimer(.timer)
        .timer = null
    }

    // Refreshes every item from the command state its identifier computes.
    //
    // The label, icon, shortcut, and flags an answer updates replace those of the item.
    public mtd updateState()
        where ends any PopupMenuItem.name
        where ends any PopupMenuItem.shortcut
    {
        var layoutChanged = false
        for i in .items
        {
            let it = unwrap i
            if it.widget
            {
                continue
            }

            let evt = .sendComputeCommandStateEvent(it.id)
            if evt.updatedFields.has(.Disabled)
            {
                it.disabled = evt.disabled
            }

            if evt.updatedFields.has(.Hidden)
            {
                it.hidden     = evt.hidden
                layoutChanged = true
            }

            if not it.arguments.isEmpty()
            {
                continue
            }

            if evt.updatedFields.has(.Icon)
            {
                it.icon       = evt.icon
                layoutChanged = true
            }

            if evt.updatedFields.has(.LongName)
            {
                it.name       = evt.longName
                layoutChanged = true
            }
            else if evt.updatedFields.has(.Name)
            {
                it.name       = evt.name
                layoutChanged = true
            }

            if evt.updatedFields.has(.Shortcut)
            {
                it.shortcut   = evt.shortcut
                layoutChanged = true
            }

            if evt.updatedFields.has(.Checked)
            {
                it.checked = evt.checked
            }

            if evt.updatedFields.has(.RenderingHint)
            {
                it.rg       = evt.renderingHint
                it.critical = evt.renderingHint.has(.Critical)
            }
        }

        if layoutChanged
        {
            .dirtyLayout = true
            .invalidate()
        }
    }

    mtd showSubVisible(ptSurface: Math.Point)
    {
        with let submenu = unwrap me.subVisible
        {
            let pt = .parent!.surfaceToLocal(ptSurface)
            .setPosition(Math.Rectangle{pt.x, pt.y, .position.width, .position.height})
            .resolveSubmenuDirections()
            .bringToFront()
            .show()
            .captureMouse()
            submenu.hotIdx      = Swag.U32.Max
            submenu.selectedIdx = Swag.U32.Max
            submenu.subVisible  = null
        }
    }

    mtd showHotPopupBar()
    {
        .selectedIdx = .hotIdx
        let hotItem = unwrap .items[.hotIdx]
        let metrics = .themeMetrics()

        var anchorRect = .localToSurface(.getBarItemRect(hotItem))

        var pos = anchorRect
        pos.x -= metrics.menuPopup_ShadowSize
        pos.y -= metrics.menuPopup_ShadowSize
        let sub = hotItem.popup
        .subVisible = sub
        sub.ignoreNextRelease = false
        sub.setPopupBarAnchor(.hotIdx, anchorRect)

        // Keep the popup body in the client area. Its shadow may fall outside the parent; clamping
        // the whole window moves the attached body away from the bar at the top and side edges.
        sub.updateState()
        sub.computeLayoutPopup()

        // A caption menu is a sibling of the application view. Clamping it in topView space
        // shifts its anchor down by the whole caption/client inset, so the opening tab grows a
        // false stem as tall as the command row below it. The popup's actual parent owns both
        // the caption and the client area, and is therefore the coordinate space that can keep
        // the popup inside the surface without moving it away from its bar item.
        let popupParent = unwrap sub.parent
        let bounds      = popupParent.clientRect()
        var pt          = popupParent.surfaceToLocal(Math.Point{pos.x, pos.y})
        let subPos      = sub.position
        let shadow      = metrics.menuPopup_ShadowSize
        pt.x = Math.clamp(pt.x, bounds.x + metrics.menuPopup_WindowMargin - shadow, Math.max(bounds.right() - metrics.menuPopup_WindowMargin - subPos.width + shadow, bounds.x + metrics.menuPopup_WindowMargin - shadow))
        pt.y = Math.clamp(pt.y, bounds.y - shadow, Math.max(bounds.bottom() - subPos.height + shadow, bounds.y - shadow))

        pt = popupParent.localToSurface(pt)
        .showSubVisible(pt)
    }

    mtd showHotPopupPopup()
    {
        .selectedIdx = .hotIdx
        let hotItem = unwrap .items[.hotIdx]

        let surfaceRect = .surfaceRect()
        let sdw         = .themeMetrics().menuPopup_ShadowSize
        let sub         = hotItem.popup
        .subVisible = sub
        sub.ignoreNextRelease = false
        sub.clearPopupBarAnchor()

        // Keep the submenu in the same presentation layer as the popup that owns it. Menus from
        // client content live in the top view; menus from surface chrome live above that view.
        sub.updateState()
        sub.computeLayoutPopup()
        let popupParent   = unwrap sub.parent
        let bounds        = popupParent.clientRect()
        let parentTopLeft = popupParent.surfaceToLocal(Math.Point{surfaceRect.x, surfaceRect.y})
        let subPos        = sub.position
        let openRight     = parentTopLeft.x + surfaceRect.width - 2 * sdw
        let openLeft      = parentTopLeft.x - subPos.width + 2 * sdw
        var pt            = Math.Point{hotItem.submenuOpensLeft ? openLeft : openRight, parentTopLeft.y + hotItem.pos - .padding.y - sdw}

        // Keep the complete submenu inside the window when possible, with the same outer air as
        // its root. An oversized menu is clamped on the requested side as a last resort.
        let margin = .themeMetrics().menuPopup_WindowMargin
        pt.x = Math.clamp(pt.x, bounds.x + margin, Math.max(bounds.right() - subPos.width - margin, bounds.x + margin))
        pt.y = Math.clamp(pt.y, bounds.y + margin, Math.max(bounds.bottom() - subPos.height - margin, bounds.y + margin))

        pt = popupParent.localToSurface(pt)
        .showSubVisible(pt)
    }

    mtd showHotPopup()
    {
        if .hotIdx == Swag.U32.Max or .items[.hotIdx]!.popup == null or .items[.hotIdx]!.disabled
        {
            .selectedIdx = Swag.U32.Max
            return
        }

        if .bar
        {
            .showHotPopupBar()
        }
        else
        {
            .showHotPopupPopup()
        }
    }

    mtd hitTestBar(surfacePos: Math.Point)->u32
    {
        let pos = .surfaceToLocal(surfacePos)
        for iIt, idx in .items
        {
            let i = unwrap iIt
            if i.hidden
            {
                continue
            }

            if i.separator
            {
                continue
            }

            if .getBarItemRect(i).contains(pos)
            {
                return cast(u32, idx)
            }
        }

        return Swag.U32.Max
    }

    mtd hitTestPopup(surfacePos: Math.Point)->u32
    {
        let pos             = .surfaceToLocal(surfacePos)
        let metrics         = .themeMetrics()
        let clientRect      = .clientRect()
        let sl              = metrics.menuPopup_SpaceLines
        for i, idx in .items
        {
            let it = unwrap i
            if it.hidden
            {
                continue
            }

            if it.columnBreak
            {
                continue
            }

            if it.collapsed
            {
                continue
            }

            var rect = Math.Rectangle{clientRect.x, it.pos - sl * 0.5, clientRect.width, it.size + sl}
            if .columnCount > 1
            {
                let span = .itemRect(i)
                rect.x     = span.x - .paddingSel
                rect.width = span.width + 2 * .paddingSel
            }

            if rect.contains(pos)
            {
                return cast(u32, idx)
            }
        }

        return Swag.U32.Max
    }

    mtd hitTest(surfacePos: Math.Point)->u32 => .bar ? .hitTestBar(surfacePos) : .hitTestPopup(surfacePos)

    mtd computeLayoutBar()
    {
        let metrics    = .themeMetrics()
        let clientRect = .paddedClientRect()

        var x = clientRect.x

        // Measured at the density the glyphs are really drawn at. Laid out at a scale of
        // one and drawn at another, the run comes out a touch wider than the width reserved
        // for it and the entry loses its last letter to the clip.
        let deviceScale = .deviceScale()
        var rsf: Pixel.RichStringFormat
        rsf.font = .font()

        for i in .items
        {
            let it = unwrap i
            if it.hidden
            {
                continue
            }

            if .onPrepareItem
            {
                .onPrepareItem(me, i)
            }

            if it.nameResolver
            {
                it.name.set(it.nameResolver())
            }

            it.pos = x + metrics.menuBar_SpaceBetween * 0.5
            it.name.compute()
            Pixel.Painter.computeLayout({0, 0, MaxTextLayoutExtent, MaxTextLayoutExtent}, ref it.name, rsf, deviceScale)
            it.size = it.name.boundRect.width
            x       = it.pos + it.size + metrics.menuBar_SpaceBetween * 0.5
        }
    }

    // Keeps the separators that stand between two shown entries of a column, once each.
    mtd collapseSeparators()
    {
        var pending: maybe *PopupMenuItem
        var hasEntry: bool
        for item in .items where not item!.hidden
        {
            if item.columnBreak
            {
                pending  = null
                hasEntry = false
            }
            else if item.separator
            {
                item.collapsed = true
                if hasEntry
                {
                    pending  = item
                    hasEntry = false
                }
            }
            else
            {
                if pending
                {
                    pending.collapsed = false
                }

                pending  = null
                hasEntry = true
            }
        }
    }

    // Recomputes the size of a popup menu and the position of each of its items.
    public mtd computeLayoutPopup()
        where ends any PopupMenuItem.name
    {
        let metrics = .themeMetrics()

        .collapseSeparators()

        var clientRect = .getPopupBodyRect()
        clientRect.applyPadding(.padding)

        .position.width  = 0
        .position.height = clientRect.y

        // Measured at the density the glyphs are really drawn at; see computeLayoutBar.
        let deviceScale = .deviceScale()
        var rsf: Pixel.RichStringFormat
        rsf.font = .font()

        .popupHasGlyphs = false

        // The entries stand in columns: each keeps its own width, and the sheet takes the tallest.
        var widths:     Array!{f32}
        var rowWidth:   f32
        var bottom:     f32
        var firstInRun = true
        for i in .items
        {
            let it = unwrap i
            if it.hidden
            {
                continue
            }

            if it.columnBreak
            {
                widths.add(rowWidth)
                rowWidth        = 0
                bottom          = Math.max(bottom, .position.height)
                .position.height = clientRect.y
                firstInRun      = true
                it.column       = cast(u32, widths.count)
                continue
            }

            if it.collapsed
            {
                continue
            }

            if .onPrepareItem
            {
                .onPrepareItem(me, i)
            }

            if it.nameResolver
            {
                it.name.set(it.nameResolver())
            }

            if not firstInRun
            {
                .position.height += metrics.menuPopup_SpaceLines
            }

            firstInRun = false
            it.column  = cast(u32, widths.count)
            it.pos     = .position.height

            if it.separator
            {
                it.size = metrics.menuPopup_SeparatorHeight
                .position.height += it.size
                continue
            }

            if it.icon.isValid()
            {
                .popupHasGlyphs = true
            }

            if it.widget
            {
                let sizeHint = it.widget.measure({})
                it.size          = Math.max(sizeHint.preferred.y, metrics.menuPopup_ItemHeight - metrics.menuPopup_SpaceLines)
                rowWidth         = Math.max(rowWidth, sizeHint.preferred.x)
                .position.height += it.size
                continue
            }

            // `menuPopup_ItemHeight` is the complete row pitch. The inter-entry air is
            // accounted for separately so the text box keeps only the remaining height.
            it.size = Math.max(rsf.font.regular!.height, metrics.menuPopup_ItemHeight - metrics.menuPopup_SpaceLines)

            it.name.compute()
            Pixel.Painter.computeLayout({0, 0, MaxTextLayoutExtent, MaxTextLayoutExtent}, ref it.name, rsf, deviceScale)
            var w = it.name.boundRect.width
            if it.label
            {
                let labelFont = .theme().createDefaultFont(metrics.sectionLabel_FontSize, .SemiBold)
                let labelText = it.name.text.toUpper(.Unicode)
                w = Painter.shapeRun(labelText, labelFont, letterSpacing: metrics.sectionLabel_LetterSpacing).metrics.width
            }

            if it.art
            {
                w       = Math.max(w, it.artSize.x)
                it.size += it.artSize.y
            }

            if not it.detail.isEmpty()
            {
                let detailFont = .theme().createDefaultFont(metrics.menuPopup_DetailSize)
                w       = Math.max(w, Painter.shapeRun(it.detail.toString(), detailFont).metrics.width)
                it.size += it.size - metrics.menuPopup_DetailOverlap
            }

            if not .flags.has(.HideShortcuts) and not it.shortcut.isEmpty()
            {
                w += keyCapsWidth(me, it.shortcut) + rsf.font.regular.height * 2
            }

            // A submenu row paints a chevron after the text column. Reserve that band while
            // measuring too, otherwise the row is exactly wide enough only until the chevron is
            // subtracted at paint time and its last word is clipped.
            if it.popup != null
            {
                w += metrics.chevron_Size + metrics.menuPopup_IconTextMargin
            }

            rowWidth         = Math.max(rowWidth, w)
            .position.height += it.size
        }

        widths.add(rowWidth)
        .position.height = Math.max(bottom, .position.height)
        .columnCount     = cast(u32, widths.count)

        // Add shadow size
        if not .paintByFrame
        {
            .position.width += 2 * metrics.menuPopup_ShadowSize
        }

        let leadingWidth = .popupHasGlyphs ? metrics.menuPopup_IconMargin + metrics.menuPopup_IconSize + metrics.menuPopup_IconTextMargin : metrics.menuPopup_IconMargin
        var left         = 0_f32
        for width, column in widths
        {
            let columnWidth = width + metrics.menuPopup_IconSize + leadingWidth
            for item in .items where item!.column == column and not item.hidden
            {
                item.columnLeft  = left
                item.columnWidth = columnWidth
            }

            left += columnWidth + metrics.menuPopup_SeparatorHeight
        }

        .position.width += left - metrics.menuPopup_SeparatorHeight

        if .hasPopupBarAnchor() and not .paintByFrame
        {
            let bodyWidth = .position.width - 2 * metrics.menuPopup_ShadowSize
            if bodyWidth < .popupBarItemSurfaceRect.width
            {
                .position.width += .popupBarItemSurfaceRect.width - bodyWidth
            }
        }

        if not .paintByFrame
        {
            .position.height += metrics.menuPopup_ShadowSize
        }

        // Add padding
        .position.width  += .padding.x + .padding.z
        .position.height += .padding.w
        if .popupButtonOpensUp
        {
            .position.height += .getPopupBarAnchorHeight()
        }

        clientRect = .getPopupBodyRect()
        clientRect.applyPadding(.padding)
        for item in .items where item!.widget != null
        {
            let widget    = unwrap item.widget
            var leftInset = item.widgetFullWidth ? 0 : leadingWidth
            if item.widgetFullWidth and widget is ComboBox
            {
                // What the first value shows lines up with the glyphs of the other entries.
                leftInset = metrics.menuPopup_IconMargin - metrics.choice_Padding
            }

            let span      = .itemRect(item)
            let widgetX   = span.x + leftInset
            let widgetW   = span.width - leftInset
            widget.setPosition(Math.Rectangle{widgetX, item.pos, widgetW, item.size}, computeLayout: false)
            widget.show()
        }
    }
}

public impl MenuCtrl
{
    // Gives the rectangle an entry of a popup takes, in the local coordinates of the menu.
    //
    // The layout must have been computed: a menu that has been shown has. An entry of a menu
    // in one column spans the content; with column breaks it spans its own column.
    mtd itemRect(item: *const PopupMenuItem)->Math.Rectangle
    {
        var content = .getPopupBodyRect()
        content.applyPadding(.padding)
        if .columnCount <= 1
        {
            return {content.x, item.pos, content.width, item.size}
        }

        let x     = content.x + item.columnLeft
        let width = item.column == .columnCount - 1 ? content.right() - x : item.columnWidth
        return {x, item.pos, width, item.size}
    }

    // Selects whether an enclosing frame paints the popup border and shadow.
    mtd setFramePainting(enabled: bool)
    {
        if .paintByFrame == enabled
        {
            return
        }

        .paintByFrame = enabled
        .dirtyLayout  = true
        .invalidate()
    }

    // Selects the side used by child menus and their chevron markers.
    //
    // [[Gui.SubmenuDirection.Automatic]] keeps the conventional right side while it fits and
    // switches both the child menu and its marker to the left near the window edge.
    mtd setSubmenuDirection(direction: SubmenuDirection)
    {
        if .submenuDirection == direction
        {
            return
        }

        .submenuDirection = direction
        .invalidate()
    }

    // Reports whether the current modal popup loop has ended.
    mtd const isModalEnded()->bool => .endModal

    // Returns the selected modal command, or null when dismissed or still running.
    mtd const modalResult()->maybe WndId => .endModalResult

    // Handles popup navigation when the menu or an enclosing panel owns keyboard focus.
    //
    // Up and Down skip headings, separators, notes, hidden and disabled entries, and stay in the
    // column of the selection. Left and Right open a selected submenu toward its resolved side;
    // in a menu with columns they otherwise move to the neighbouring column, at the same height;
    // and they return from a child toward its parent.
    // A hosted widget receives those arrows, Enter and Space while its row is selected. The caller
    // observes a completed choice through [[Gui.MenuCtrl.isModalEnded]] and [[Gui.MenuCtrl.modalResult]].
    mtd handleKeyboard(evt: *KeyEvent)
    {
        evt.accepted = false
        if .endModal
        {
            return
        }

        if evt.kind == .Character and evt.modifiers.has(.Alt) and not evt.modifiers.has(.Control)
        {
            evt.accepted = .activateAccessKey(evt.character)
            return
        }

        if .bar
        {
            return
        }

        if evt.kind == .Character and
           evt.character >= ' '_rune and
           not evt.modifiers.has(.Control) and
           not evt.modifiers.has(.Alt)
        {
            let letter = Format.toString("%", evt.character)
            .selectKeyboardLetter(letter.toString())
            evt.accepted = true
            return
        }

        if evt.kind != .Pressed
        {
            return
        }

        if .selectedIdx < .items.count and
           .items[.selectedIdx]!.widget and
           (evt.key == .Left or evt.key == .Right or evt.key == .Return or evt.key == .Space)
        {
            let widget = unwrap .items[.selectedIdx]!.widget
            let target = evt.target
            evt.target = widget
            widget.processEvent(evt)
            evt.target = target
            if evt.accepted
            {
                return
            }
        }

        if evt.key == .Left or evt.key == .Right
        {
            if not .bar and .moveKeyboardColumn(evt.key == .Right)
            {
                evt.accepted = true
                return
            }

            // The arrow opposite the side a child opened on returns to its parent. Preserve
            // the owning row as the parent's keyboard selection while hiding nested popups.
            if .ownerMenu and .ownerMenu.subVisible == me
            {
                let owner = .ownerMenu
                let index = owner.hotIdx
                if index < owner.items.count and owner.items[index]!.popup == me
                {
                    let item      = unwrap owner.items[index]
                    let returnKey = item.submenuOpensLeft ? Input.Key.Right : Input.Key.Left
                    if evt.key == returnKey
                    {
                        owner.hideSubVisible()
                        owner.hotIdx      = Swag.U32.Max
                        owner.selectedIdx = index
                        evt.accepted      = true
                        return
                    }
                }
            }

            // Open the selected child in the direction it is shown. The layout pass resolves
            // submenuOpensLeft from the configured direction and available room.
            if not .bar and .selectedIdx < .items.count
            {
                let item    = unwrap .items[.selectedIdx]
                let openKey = item.submenuOpensLeft ? Input.Key.Left : Input.Key.Right
                if item.popup != null and evt.key == openKey
                {
                    .hotIdx = .selectedIdx
                    .showHotPopup()
                    evt.accepted = .subVisible != null
                    return
                }
            }

            return
        }

        switch evt.key
        {
        case .Up:
            .moveKeyboardSelection(forward: false)

        case .Down:
            .moveKeyboardSelection(forward: true)

        case .Home:
            .selectKeyboardEdge(forward: true)

        case .End:
            .selectKeyboardEdge(forward: false)

        case .Escape:
            .setEndModal(null)

        case .Return, .Space:
            if .selectedIdx == Swag.U32.Max
            {
                .selectKeyboardEdge(forward: true)
            }

            if .selectedIdx < .items.count
            {
                let item = unwrap .items[.selectedIdx]
                if item.popup != null
                {
                    .hotIdx = .selectedIdx
                    .showHotPopup()
                }
                else if item.id
                {
                    .setEndModal(item.id, item.arguments.toSlice())
                }
            }

        default:
            return
        }

        evt.accepted = true
    }

    // Activates the sole enabled menu item whose explicit access key matches `key`.
    internal mtd activateAccessKey(key: rune)->bool
    {
        var match = Swag.U64.Max
        for item, index in .items
        {
            let entry = unwrap item
            if entry.hidden or entry.disabled or entry.separator or entry.note or entry.accessKey == 0
            {
                continue
            }

            if Unicode.toLower(entry.accessKey) != Unicode.toLower(key)
            {
                continue
            }

            if match != Swag.U64.Max
            {
                return false
            }

            match = index
        }

        if match == Swag.U64.Max
        {
            return false
        }

        let entry = unwrap .items[match]
        .hotIdx = cast(u32, match)
        if entry.popup != null
        {
            if .bar
            {
                .accessKeyRestoreFocus = .app().keyboardFocusWnd
            }

            .showHotPopup()
            return true
        }

        if entry.widget
        {
            entry.widget.setFocus()
            return true
        }

        if entry.id
        {
            .setEndModal(entry.id, entry.arguments.toSlice())
            return true
        }

        return false
    }

    private mtd canSelectKeyboard(index: u64)->bool
    {
        let item = unwrap .items[index]
        return not item.hidden and
               not item.disabled and
               not item.columnBreak and
               not item.separator and
               not item.note and
               (item.id != null or item.widget != null or item.popup != null)
    }

    private mtd setKeyboardSelection(index: u64)
    {
        .hotIdx      = Swag.U32.Max
        .selectedIdx = cast(u32, index)
        .invalidate()
    }

    private mtd moveKeyboardSelection(forward: bool)
    {
        let count = .items.count
        if not count
        {
            return
        }

        let current = .selectedIdx < count ? cast(u64, .selectedIdx) :
                      (.hotIdx < count ? cast(u64, .hotIdx) : (forward ? count - 1 : 0))

        // With nothing selected yet, the first column is the one walked.
        let column = .selectedIdx < count or .hotIdx < count ? .items[current]!.column : cast(u32, 0)
        for offset in count
        {
            let index = forward ? (current + offset + 1) % count : (current + count - offset - 1) % count
            if .canSelectKeyboard(index) and (.columnCount <= 1 or .items[index]!.column == column)
            {
                .setKeyboardSelection(index)
                return
            }
        }
    }

    // Moves the selection to the entry standing beside it in the next column over, and reports
    // whether it did. A submenu opening on the pressed side keeps the arrow.
    private mtd moveKeyboardColumn(right: bool)->bool
    {
        if .columnCount <= 1 or .selectedIdx >= .items.count
        {
            return false
        }

        let from = unwrap .items[.selectedIdx]
        if from.popup != null and right != from.submenuOpensLeft
        {
            return false
        }

        if right ? from.column + 1 >= .columnCount : from.column == 0
        {
            return false
        }

        let column = right ? from.column + 1 : from.column - 1
        var best   = Swag.U64.Max
        var near   = 0_f32
        for index in .items.count
        {
            let item = unwrap .items[index]
            if item.column != column or not .canSelectKeyboard(index)
            {
                continue
            }

            let distance = Math.abs(item.pos - from.pos)
            if best == Swag.U64.Max or distance < near
            {
                best = index
                near = distance
            }
        }

        if best == Swag.U64.Max
        {
            return false
        }

        .setKeyboardSelection(best)
        return true
    }

    private mtd selectKeyboardEdge(forward: bool)
    {
        let count = .items.count
        for offset in count
        {
            let index = forward ? offset : count - offset - 1
            if .canSelectKeyboard(index)
            {
                .setKeyboardSelection(index)
                return
            }
        }
    }

    private mtd selectKeyboardLetter(letter: string)
    {
        let count = .items.count
        if not count
        {
            return
        }

        let current = .selectedIdx < count ? cast(u64, .selectedIdx) : count - 1
        var matcher = expect Text.NameMatcher.create(letter, {mode: .StartsWith, comparisonType: .UnicodeNoCase})
        for offset in count
        {
            let index = (current + offset + 1) % count
            if .canSelectKeyboard(index) and matcher.isMatch(.items[index]!.name.text)
            {
                .setKeyboardSelection(index)
                return
            }
        }
    }

    // Adds and removes presentation options, then invalidates cached layout.
    mtd updateFlags(add: MenuFlags = .None, remove = MenuFlags.None)
    {
        var flags = .flags
        flags.add(add)
        flags.remove(remove)
        if flags == .flags
        {
            return
        }

        .flags       = flags
        .dirtyLayout = true
        .invalidate()
    }

    // Creates a hidden popup menu in the presentation layer containing `parent`.
    //
    // The menu opens in the root content view or, when it needs to cover the chrome, in the
    // root surface window. `owner`, or `parent` when omitted, routes its commands.
    #[Swag.Discardable]
    func createPopup(parent: *Wnd, id: maybe WndId = null, owner: maybe *Wnd = null)->*MenuCtrl
        where result keeps owner
        where result keeps parent
        where ends any Wnd.children
    {
        Swag.assert(parent != null)
        with let res = Wnd.create!{MenuCtrl}(parent.popupParent(), null, {}, id)
        {
            .focusPolicy = .Click
            .wndFlags    |= .NoPointerFocus
            .owner       = owner orelse parent
            .setAllPaddings(.themeMetrics().menuPopup_Padding)
            .style.addStyleSheetColors("frameWnd_Border $menuPopup_Border")
            .wndFlags |= WndFlags.Hidden | .TopMost
        }

        return res
    }

    // Creates a persistent horizontal menu bar.
    #[Swag.Discardable]
    func createBar(parent: *Wnd, pos: Math.Rectangle = {}, id: maybe WndId = null, owner: maybe *Wnd = null)->*MenuCtrl
        where ends parent.children
        where result keeps parent
        where result keeps parent.itf
        where result keeps owner
    {
        Swag.assert(parent != null)
        with let res = Wnd.create!{MenuCtrl}(parent, null, pos, id)
        {
            .focusPolicy = .Click
            .owner       = owner
            let metrics = .themeMetrics()
            if .position.height == 0
            {
                .position.height = metrics.menuBar_Height
            }

            .setAllPaddings(metrics.menuPopup_Padding)
            .bar = true
        }

        return res
    }

    // Returns the item at `index`.
    mtd const itemAt(index: u32)->*PopupMenuItem
    {
        Swag.assert(index < .items.count, "menu item index is out of range")
        return unwrap .items[index]
    }

    // Removes one item and invalidates cached menu layout.
    mtd removeItemAt(index: u32)
        where ends .items
        where drops PopupMenuItem
    {
        Swag.assert(index < .items.count, "menu item index is out of range")
        .hideSubVisible()
        .removeTimer()
        if let widget = .items[index]!.widget where widget == .widgetHoverTarget or widget.isAncestorOf(.widgetHoverTarget)
        {
            .clearWidgetHover()
        }

        .items[index]!.widget?.hide()
        .items.deleteAt(index)
        .hotIdx      = Swag.U32.Max
        .selectedIdx = Swag.U32.Max
        .dirtyLayout = true
        .invalidate()
    }

    // Removes every command, submenu entry, and separator.
    mtd clear()
        where ends .items
        where drops PopupMenuItem
    {
        if .items.isEmpty()
        {
            return
        }

        .hideSubVisible()
        .removeTimer()
        .clearWidgetHover()
        for item in .items
        {
            item!.widget?.hide()
        }

        .items.clear()
        .hotIdx      = Swag.U32.Max
        .selectedIdx = Swag.U32.Max
        .dirtyLayout = true
        .invalidate()
    }

    // Adds a command whose label, icon, and state come from its command identifier.
    #[Swag.Discardable]
    mtd addItem(id: WndId)->*PopupMenuItem
        where ends .items => .addItem(null, id)

    // Adds commands whose labels, icons, and states come from their identifiers.
    mtd addItems(ids: [..] const WndId)
        where ends .items
    {
        for id in ids
        {
            .addItem(null, id)
        }
    }

    // Adds a command group followed by a separator.
    mtd addGroup(ids: [..] const WndId)
        where ends .items
    {
        .addItems(ids)
        .addSeparator()
    }

    // Adds a command with explicit presentation and returns its mutable item descriptor.
    //
    // Copies both the label and identifier, so temporary filesystem entries can fill a menu.
    #[Swag.Discardable]
    mtd addItem(name: maybe string, id: WndId, icon: Icon = {}, shortcut: maybe string = null, disabled = false, checked = false)->*PopupMenuItem
        where result keeps icon.imageList
        where result keeps .items
        where .items keeps icon.imageList
        where ends .items
    {
        with let mitem = me.items.allocate()
        {
            .name.set(name)
            .icon      = icon
            .commandId = id
            .id        = .commandId.toString()
            .shortcut  = shortcut orelse ""
            .disabled  = disabled
            .checked   = checked
        }

        .items.add(mitem)
        .dirtyLayout = true
        return mitem
    }

    // Adds a command of a mutually exclusive group and returns its mutable item descriptor.
    //
    // The chosen entry carries the dot of a radio button rather than a check mark, and the
    // other entries of the group carry nothing, so the reader sees one choice rather than a set
    // of independent toggles. Add every entry of the group this way, the chosen one and the
    // others alike: the group still reserves its marker column so the wording stays aligned.
    #[Swag.Discardable]
    mtd addRadioItem(name: maybe string, id: WndId, checked = false, shortcut: maybe string = null, disabled = false)->*PopupMenuItem
        where ends .items
    {
        let mitem = .addItem(name, id, shortcut: shortcut, disabled: disabled, checked: checked)
        mitem.rg = .ExclusiveGroup
        return mitem
    }

    // Adds a submenu whose presentation comes from a command identifier.
    #[Swag.Discardable]
    mtd addPopup(popup: *MenuCtrl, id: WndId)->*PopupMenuItem
        where popup.ownerMenu keeps me
        where ends .items => .addPopup(name: null, popup: popup, id: id)

    // Adds a command whose label is re-read on every layout.
    //
    // Use this rather than a literal for a label that has to follow a language switch; see
    // [[Gui.MenuLabelResolver]].
    #[Swag.Discardable]
    mtd addItem(name: MenuLabelResolver, id: WndId, icon: Icon = {}, shortcut: maybe string = null, disabled = false, checked = false)->*PopupMenuItem
        where result keeps icon.imageList
        where result keeps .items
        where .items keeps icon.imageList
        where ends .items
    {
        with let mitem = .addItem(name(), id, icon, shortcut, disabled, checked)
        {
            .nameResolver = name
        }

        return mitem
    }

    // Adds a submenu with explicit presentation and returns its mutable item descriptor.
    //
    // Copies the optional identifier so the item can outlive its source string.
    #[Swag.Discardable]
    mtd addPopup(name: maybe string, popup: *MenuCtrl, icon: Icon = {}, id: maybe WndId = null)->*PopupMenuItem
        where popup.ownerMenu keeps me
        where ends .items
    {
        with let mitem = me.items.allocate()
        {
            .name.set(name)
            .icon      = icon
            .popup     = popup
            .commandId = id orelse ""
            .id        = id ? .commandId.toString() : null
        }

        popup.ownerMenu = me
        .items.add(mitem)
        .dirtyLayout = true
        return mitem
    }

    // Adds a submenu whose label is re-read on every layout.
    //
    // This is what a menu bar uses: `addPopup(name, popup)` copies the wording into the item
    // once, so the six entries of an application bar would otherwise keep the language they
    // were built in while everything below them refreshes through the command state.
    #[Swag.Discardable]
    mtd addPopup(name: MenuLabelResolver, popup: *MenuCtrl, icon: Icon = {}, id: maybe WndId = null)->*PopupMenuItem
        where popup.ownerMenu keeps me
        where ends .items
    {
        with let mitem = .addPopup(name(), popup, icon, id)
        {
            .nameResolver = name
        }

        return mitem
    }

    // Adds and returns a label that opens a group of popup entries.
    //
    // For example, "Presentation" can label the available ways to show a view. The label is never
    // chosen as a command.
    #[Swag.Discardable]
    mtd addLabel(name: string)->*PopupMenuItem
        where ends .items
    {
        with let item = me.items.allocate()
        {
            .name.set(name)
            .label    = true
            .disabled = true
        }

        .items.add(item)
        .dirtyLayout = true
        return item
    }

    // Adds readable information to a popup without making it a command or keyboard stop.
    //
    // Unlike a disabled command, a note keeps body-text contrast; it is useful for an explanation
    // or a value that the reader needs to see but cannot choose.
    #[Swag.Discardable]
    mtd addNote(text: string)->*PopupMenuItem
        where ends .items
    {
        Swag.assert(not .bar, "notes belong in popup menus")
        with let item = me.items.allocate()
        {
            .name.set(text)
            .note     = true
            .disabled = true
        }

        .items.add(item)
        .dirtyLayout = true
        return item
    }

    // Adds an interactive child as a popup row.
    //
    // `widget` must already be a direct child of this popup and remain alive while the row is
    // registered. The menu measures it and normally positions it in the text column; set
    // `fullWidth` for a centered toolbar spanning the popup content, or for a segmented combo box,
    // whose first value then stands under the glyphs of the other entries. Pointer events reach the
    // child while the popup owns mouse capture. When the popup handles keyboard navigation, it
    // forwards Left, Right, Enter and Space to the selected widget row. The row is not an
    // ordinary command selection.
    // Removing the row hides the child but leaves it attached to the popup. Set `dismissOnClick`
    // when a left-button release inside the child should close the popup.
    #[Swag.Discardable]
    mtd addWidget(widget: *Wnd, icon: Icon = {}, dismissOnClick = false, fullWidth = false)->*PopupMenuItem
        where ends .items
        where result keeps .items
        where result keeps widget
        where result keeps icon
    {
        Swag.assert(not .bar, "interactive rows belong in popup menus")
        Swag.assert(widget != null and widget.parent == me, "the widget must be a direct child of this popup")

        with let item = me.items.allocate()
        {
            .widget          = widget
            .icon            = icon
            .dismissOnClick  = dismissOnClick
            .widgetFullWidth = fullWidth
        }

        .items.add(item)
        .dirtyLayout = true
        return item
    }

    // Ends the current column of a popup: the entries added next stand in a new one, beside it.
    //
    // Columns share the glyph column of the menu, a rule divides them, and the sheet is as tall
    // as the tallest. Up and Down stay in a column; Left and Right move between them.
    mtd addColumnBreak()
        where ends .items
    {
        Swag.assert(not .bar, "columns belong in popup menus")
        let item = .items.allocate()
        item.columnBreak = true
        item.disabled    = true
        .items.add(item)
        .dirtyLayout = true
    }

    // Adds the label that opens a column, under a picture the caller draws.
    //
    // 'art' paints into a rectangle of 'artSize' centred above the label, which is written as a
    // section label. Like [[Gui.MenuCtrl.addLabel]] it is never chosen. It answers the question
    // a column of repeated words asks, such as which side each one acts on.
    #[Swag.Discardable]
    mtd addColumnHeader(name: string, artSize: Math.Vector2, art: MenuArtPainter)->*PopupMenuItem
        where ends .items
    {
        let item = .addLabel(name)
        item.art     = art
        item.artSize = artSize
        return item
    }

    // Adds a separator unless the menu is empty or already ends with one.
    //
    // Callers can therefore separate groups unconditionally without producing duplicate dividers.
    mtd addSeparator()
        where ends .items
    {
        let last = .items.last()
        if not last or last.separator or last.columnBreak
        {
            return
        }

        let item = .items.allocate()
        item.separator = true
        .items.add(item)
        .dirtyLayout = true
    }

    // Runs a popup menu anchored to a [[Gui.IconButton]] and returns its selected command, or null when dismissed.
    //
    // The menu leaves a clear gap beside its opener. Text buttons align their wording with the
    // menu entries; icon-only buttons centre the menu. Window margins take priority over that
    // alignment. A [[Gui.IconButtonArrowPosition.RightUpward]] marker prefers the upper side;
    // other markers prefer the lower side. When `autoDestroy` is true, the menu destroys
    // itself and its submenu tree after the modal loop. By default the menu also posts the
    // selected command. Pass `dispatchCommand: false` when the selected identifier is a modal
    // answer that the caller uses to build a command invocation.
    mtd doModal(button: *IconButton, autoDestroy: bool = false, dispatchCommand = true)->maybe WndId
    {
        return .doModalImpl({}, .TopLeft, autoDestroy, button, dispatchCommand)
    }

    // Runs a popup menu modally at `surfacePos` and returns its selected command, or null when dismissed.
    //
    // `pos` says how the menu is placed around `surfacePos`. When `autoDestroy` is true, the
    // menu destroys itself and its submenu tree after the modal loop ends. By default the menu
    // also posts the selected command. Pass `dispatchCommand: false` to handle the returned
    // identifier in the caller's own context.
    mtd doModal(surfacePos: Math.Point, pos = PopupPosition.TopLeft, autoDestroy: bool = false, dispatchCommand = true)->maybe WndId
    {
        return .doModalImpl(surfacePos, pos, autoDestroy, null, dispatchCommand)
    }

    private mtd doModalImpl(surfacePos: Math.Point, pos: PopupPosition, autoDestroy: bool, button: maybe *IconButton, dispatchCommand: bool)->maybe WndId
    {
        Swag.assert(not .bar)

        .clearPopupBarAnchor()
        if button
        {
            .setPopupButtonAnchor(button)
        }

        // The sheet opens with nothing chosen, even when it was closed on an entry.
        .hotIdx      = Swag.U32.Max
        .selectedIdx = Swag.U32.Max
        .updateState()

        // Every popup paints its own ground, border and shadow: a menu centred on a point is shaped
        // like any other.
        .paintByFrame = false

        .computeLayoutPopup()
        if button
        {
            .fitPopupButtonAnchor()
        }

        .position.width  = Math.ceil(.position.width)
        .position.height = Math.ceil(.position.height)

        // Be sure popup menu is in the client area of the top view
        var pt = .parent!.surfaceToLocal(surfacePos)

        if button
        {
            let anchor = button.surfaceRect()
            let sdw    = .themeMetrics().menuPopup_ShadowSize

            var y = anchor.y - sdw
            if not .hasPopupBarAnchor()
            {
                y = anchor.bottom() - sdw
            }
            else if .popupButtonOpensUp
            {
                y = anchor.y - (.position.height - anchor.height - sdw)
            }

            // A menu centred under its button lands on whole pixels, which can only split an even
            // difference of widths: one more pixel keeps the body centred instead of half a pixel off.
            let alignsText = not button.name.isEmpty() and not button.flags.has(.IconOnly)
            if not alignsText and cast(s64, Math.abs(.position.width - 2 * sdw - anchor.width)) & 1
            {
                .position.width += 1
            }

            let bodyWidth = .position.width - 2 * sdw
            var left      = anchor.horzCenter() - bodyWidth * 0.5
            if alignsText
            {
                let lead = .popupHasGlyphs ? .themeMetrics().menuPopup_IconMargin + .themeMetrics().menuPopup_IconSize + .themeMetrics().menuPopup_IconTextMargin : .themeMetrics().menuPopup_IconMargin
                left = button.menuAnchorTextLeft(anchor) - .padding.x - lead
            }

            let bounds    = .parent.clientRect()
            let margin    = .themeMetrics().menuPopup_WindowMargin
            let localLeft = .parent.surfaceToLocal(Math.Point{left, y})
            pt   = {Math.clamp(localLeft.x, bounds.x + margin, Math.max(bounds.x + margin, bounds.right() - margin - bodyWidth)), localLeft.y}
            pt.x -= sdw
            .setPosition(Math.Rectangle{pt.x, pt.y, .position.width, .position.height})
        }

        else
        {
            switch pos
            {
            case .TopLeft:
                pt -= .themeMetrics().menuPopup_ShadowSize
                .setPosition(Math.Rectangle{pt.x, pt.y, .position.width, .position.height})

            case .TopRight:
                let shadow = .themeMetrics().menuPopup_ShadowSize
                .setPosition(Math.Rectangle{pt.x - .position.width + shadow, pt.y - shadow, .position.width, .position.height})

            // Centred on the point, as every menu is shaped: no tail, since a floating surface
            // says where it came from by leaving it, not by pointing at it.
            case .AnchorTopCenter:
                pt.y += .themeMetrics().menuPopup_ShadowSize
                .setPosition(Math.Rectangle{pt.x - .position.width * 0.5, pt.y, .position.width, .position.height})
                .anchorPosition = .position.width * 0.5

            case .AnchorBottomCenter:
                pt.y -= .themeMetrics().menuPopup_ShadowSize
                .setPosition(Math.Rectangle{pt.x - .position.width * 0.5, pt.y - .position.height, .position.width, .position.height})
                .anchorPosition = .position.width * 0.5
            }
        }

        let anchored = button != null or pos == .AnchorTopCenter or pos == .AnchorBottomCenter
        let margin   = .themeMetrics().menuPopup_WindowMargin

        // Keep the original opener in place even when it touches the surface edge. The body
        // already has its own margin; only the transparent shadow may extend beyond the surface.
        let fitMargin = .hasPopupBarAnchor() ? -.themeMetrics().menuPopup_ShadowSize : margin
        .fitPosInParent(fitMargin, fitMargin, simX: not anchored, simY: true)

        // Fitting a centred popup near the right edge moves the body, not its attachment point.
        // Recompute the notch from the original anchor so it remains directly under the button.
        if anchored and not button
        {
            .anchorPosition = Math.clamp(pt.x - .position.x, 0.0, .position.width)
        }

        .resolveSubmenuDirections()

        // Paint the opener at its final position so its normal state cannot show through a
        // translating or fading copy.
        let anchorY = button ? button.surfaceRect().vertCenter() : surfacePos.y
        let travel  = .themeMetrics().motion_AnchorTravel
        .bringToFront()
        if .hasPopupBarAnchor()
        {
            .show()
        }
        else
        {
            discard .app().animator.arrive(me, {0, .surfaceRect().vertCenter() < anchorY ? travel : -travel})
        }

        .captureMouse()

        .endModal          = false
        .endModalResult    = null
        .app().inModalLoop += 1
        let srf = unwrap .surface
        while not .endModal
        {
            srf.app.runModalFrame()
        }

        .app().inModalLoop -= 1

        // setEndModal can suppress the root before this loop resumes. Clear that presentation-only
        // flag so hide performs the normal focus, input and registration teardown exactly once.
        if .wndFlags.has(.Hidden)
        {
            .wndFlags.remove(.Hidden)
        }

        .hideSubVisible()
        if autoDestroy
        {
            .hide()
        }
        else
        {
            discard .app().animator.leave(me)
        }

        if dispatchCommand and .endModalResult
        {
            let target = autoDestroy ? (.ownerOrParent() orelse me) : me
            .postSelectedCommand(target)
        }

        if autoDestroy
        {
            .destroyPopupTree()
        }

        return .endModalResult
    }

    // Submenus are surface siblings so they can escape content clipping; their logical parent
    // must retire them before it goes away, including children that were never opened.
    private mtd destroyPopupTree()
    {
        if .isPendingDestroy
        {
            return
        }

        for item in .items where item!.popup != null
        {
            item.popup.destroyPopupTree()
        }

        .destroy()
    }
}
