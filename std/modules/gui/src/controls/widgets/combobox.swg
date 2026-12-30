#global public

using Core, Pixel

// Selects whether a combo box displays a selection or editable text.
enum ComboBoxMode
{
    Selection     // Displays one selected list item.
    Editable      // Embeds an editor and mirrors selected item text into it.
}

// Configures combo box presentation.
#[Swag.EnumFlags]
enum ComboBoxFlags
{
    None = 0      // Always paints the field background and border.
    Flat          // Paints the field only while hovered or open.
    TransparentBackground     // Keeps the parent background visible behind the field border.
    Segmented     // Shows every entry side by side as segments of a raised frame, chosen with a click; no list opens.
}

// Stores one selectable item or separator in a combo box.
struct ComboBoxItem
{
    public
    {
        using base:  Item     // Embedded label, icon, identifier, and user data.
        isSeparator: bool     // Whether this entry separates groups and cannot be selected.

        // The style the words of the entry are set in where the combo shows its entries as
        // segments, such as a choice of font styles lettered each in its own style.
        fontStyle = FontFamilyStyle.Regular

        // Keeps the item visible in the list or segment group while preventing selection.
        disabled: bool

        // Paints alternate content in a segmented combo; `name` remains the popup label. The
        // callback receives a borrowed painter and content rectangle.
        paint: maybe func||(*Painter, Math.Rectangle)

        // Width of the alternate segment content in logical units; zero measures `name`.
        paintWidth: f32
    }

    commandId: String     // Owns a dynamically supplied identifier for as long as this item exists.
}

// Displays a compact selection field with a drop-down list.
struct ComboBox
{
    public
    {
        using wnd: Wnd     // Embedded window behavior and presentation.

        minimumPopupWidth:  f32 = 100     // Minimum drop-down width in logical units.
        maximumPopupHeight: f32 = 300     // Maximum drop-down height in logical units.
        popupItemHeight:    f32 = 24      // Height of each selectable row in the drop-down list.
        popupIconSize:      f32 = 16      // Icon size used by drop-down entries; zero uses each icon's size.
        sigChanged:         SigArray!{func||(*Wnd, u32)}     // Emitted after a notifying selection change.
        sigPopupChanged:    SigArray!{func||(*Wnd, *PopupListCtrl, bool)}     // Emitted after opening and before closing the drop-down.

        // What the combo shows. Add items through the methods, which keep the popup and the
        // measured icon width in step, and select through [[Gui.ComboBox.setSelectedIndex]].

        readonly
        {
            mode          = ComboBoxMode.Selection     // Text interaction mode chosen at creation.
            flags         = ComboBoxFlags.None         // Active presentation options.
            items:   ArrayPtr!{ComboBoxItem}           // Entries in display order.
            selectedIndex = Swag.U32.Max               // Selected item index, or U32.Max when empty.
            #[Swag.View]
            editBox: maybe *EditBox                    // Embedded editor in editable mode, otherwise null.
            textHorizontalAlignment = StringHorzAlignment.Left     // Horizontal alignment of selected text in selection mode.
        }
    }

    // Hover state, the open popup, and the color animations of the painted parts.
    isHot:                bool                             // Whether the mouse is over the combo.
    #[Swag.View]
    popup:                maybe *PopupListCtrl             // Drop-down list while it is open.
    #[Swag.View]
    pointerFocusReturn:   maybe *Wnd                       // Focus owner restored after pointer use.
    maxIconSize:          s32                              // Widest item icon, sizing the icon column.
    hotSegment:           u32 = Swag.U32.Max               // Segment under the pointer, when segmented.
    segmentWidths:        Array!{f32}                      // Optional content widths for a hosted segmented choice.
    sigSegmentReselected: SigArray!{func||(*Wnd, u32)}     // A pressed segment that was already selected.

    internal quietCell:     bool     // Reads as an inline value while the list is closed.
    internal glyphSegments: bool     // Uses each item's glyph in place of its label when showing segments.
    internal popupLayout:   maybe func||(*ComboBox, bool)     // Lays out the field before anchoring its popup and after dismissal.

    aniBk:     BlendColor     // Color animation of the background.
    aniBorder: BlendColor     // Color animation of the border.
    aniText:   BlendColor     // Color animation of the label.
}

private func paintComboBoxFrame(theme: *Theme, painter: *Painter, fieldRect: Math.Rectangle, fill, border: Color, strong, transparent: bool)
{
    let rects = ref theme.rects
    if not transparent
    {
        theme.drawSubRect(painter, fieldRect, ref rects.edit_SquareBk, fill)
    }

    let borderRect = strong ? ref rects.edit_SquareStrongBorder : ref rects.edit_SquareBorder
    theme.drawSubRect(painter, fieldRect, borderRect, border)
}

private func paintComboBoxGlyph(painter: *Painter, icon: Icon, center: Math.Point, ink: Color)
{
    icon.paint(painter, center.x - icon.sizeX * 0.5, center.y - icon.sizeY * 0.5, ink)
}

impl IWnd for ComboBox
{
    mtd impl onFocusEvent(evt: *FocusEvent)
    {
        switch evt.kind
        {
        case .Gained:

            // Keyboard traversal keeps a visibly focused combo available for keyboard selection.
            // Pointer activation is transient: remember the document or control that must resume
            // receiving keys once the drop-down interaction ends.
            .pointerFocusReturn = .hasVisibleFocus() ? null : evt.other

        case .Lost:

            // A click elsewhere made an explicit focus choice; closing the popup must not undo it.
            if evt.other != .popup
            {
                .pointerFocusReturn = null
            }

        default:
            break
        }
    }

    mtd impl onResizeEvent(_: *ResizeEvent)
    {
        if .editBox
        {
            let metrics    = .themeMetrics()
            var clientRect = .clientRect()
            clientRect.width -= metrics.comboBox_RightMargin
            clientRect.moveLeft(metrics.comboBox_Padding)
            .editBox.setPosition(clientRect)
        }
    }

    mtd impl onPaint(evt: *PaintEvent)
    {
        let bc      = evt.paintContext
        let painter = evt.paintContext.painter
        if .showsSegments()
        {
            .paintSegments(painter, bc.isDisabled)
            return
        }

        let theme   = .theme()
        let colors  = .themeColors()
        let metrics = .themeMetrics()
        let rects   = .themeRects()

        var colorBk:     Color
        var colorBorder: Color
        var colorText:   Color

        .focusRingRadius = rects.edit_SquareBk.radius

        switch
        {
        case bc.isDisabled:
            colorBorder = colors.comboBox_DisabledBorder
            colorBk     = colors.comboBox_DisabledBk
            colorText   = colors.comboBox_DisabledText

        // An open list is where the reader is acting, so the field wears the two-pixel ring of
        // what acts, exactly as a focused field does.
        case .popup != null:
            colorBorder = colors.comboBox_SelectedBorder
            colorBk     = colors.comboBox_SelectedBk
            colorText   = colors.comboBox_SelectedText

        case .isHot:
            colorBorder = colors.comboBox_HotBorder
            colorBk     = colors.comboBox_HotBk
            colorText   = colors.comboBox_HotText

        default:
            colorBorder = colors.comboBox_Border
            colorBk     = colors.comboBox_Bk
            colorText   = colors.comboBox_Text
        }

        .aniBk.apply(me, colorBk)
        .aniBorder.apply(me, colorBorder)
        .aniText.apply(me, colorText)

        var fieldRect = .clientRect()
        if .quietCell and .popup
        {
            fieldRect.width = Math.min(fieldRect.width, .popup.position.width)
        }

        // An inline value uses its parent's hover ground. When editing, the field uses the
        // width of the opened list instead of filling the whole cell with a frame.
        let framed = .popup != null or (not .quietCell and (not .flags.has(.Flat) or .isHot))
        if framed
        {
            paintComboBoxFrame(theme, painter, fieldRect, .aniBk.cur(), .aniBorder.cur(), not bc.isDisabled and .popup != null, .flags.has(.TransparentBackground))
        }

        let textInset = .quietCell ? metrics.property_FieldGap : metrics.comboBox_Padding
        var valueEnd  = fieldRect.x + textInset
        if not .editBox and .selectedIndex < .items.count
        {
            var format: RichStringFormat
            let item     = unwrap .items[.selectedIndex]
            var itemRect = fieldRect
            itemRect.width -= metrics.comboBox_RightMargin
            itemRect.moveLeft(textInset)

            // Plainly centered, like the field's own marker below: the entry beside it is
            // centered on its capitals, so both sit on the middle of the field whatever face
            // the field is set in.
            if item.icon.isValid()
            {
                item.icon.paint(painter, itemRect.x, itemRect.vertCenter() - item.icon.sizeY * 0.5, .aniText.cur())
            }

            if .maxIconSize
            {
                itemRect.moveLeft(.maxIconSize + metrics.comboBox_IconTextMargin)
            }

            theme.setTextColors(ref format, .aniText.cur())
            format.horzAlignment = .textHorizontalAlignment
            format.vertAlignment = .OpticalCenter
            format.flags         = .quietCell ? .Clip | .Ellipsis : .Clip
            format.font          = .font()
            painter.drawRichString(itemRect, ref item.name, format)
            valueEnd = Math.max(itemRect.x, item.name.boundRect.right())
        }

        // The right margin is the band the field reserves for its marker, so the marker is
        // centered in that band rather than hung off its leading edge: the glyph then keeps
        // the same air on both sides whatever size the theme gives it.
        // The marker only says a list opens: faint at rest, in the ink of the words once the
        // pointer or the open list engages the field.
        let icon  = theme.icon(ThemeIcons.ChevronDown, metrics.chevron_Size)
        var iconX = fieldRect.right() - (metrics.comboBox_RightMargin + icon.sizeX) * 0.5
        if .quietCell and not .popup
        {
            iconX = Math.min(iconX, valueEnd + metrics.quiet_ChevronGap)
        }

        let iconColor = bc.isDisabled or .isHot or .popup ? colorText : colors.faintText
        paintComboBoxGlyph(painter, icon, {iconX + icon.sizeX * 0.5, fieldRect.vertCenter()}, iconColor)
    }

    // Reports the room the widest item needs beside the icon column and the drop-down arrow.
    //
    // Every item has to be readable once selected, not only the one showing now, so the
    // widest decides. The theme combo width stays a floor, which keeps a field of short
    // entries the regular size of the surface.
    mtd impl measureContent(_: Math.Point)->Math.Point
    {
        let metrics = .themeMetrics()
        if .flags.has(.Segmented)
        {
            var width = 0_f32
            if .segmentWidths.count == .items.count
            {
                for segmentWidth in .segmentWidths
                {
                    width += segmentWidth
                }
            }
            else
            {
                for itemIt in .items
                {
                    let item = unwrap itemIt
                    if item.isSeparator
                    {
                        continue
                    }

                    width += .segmentContentWidth(item) + 2 * metrics.comboBox_Padding
                }
            }

            return Math.Point{width + 2 * metrics.comboBox_SegmentInset, metrics.comboBox_Height}
        }

        var format: RichStringFormat
        format.font = .font()

        // Measured at the density the glyphs are really drawn at, the way the label and the
        // menu bar measure theirs: a layout at a scale of one under-counts every advance,
        // and the widest entry is where that shows.
        let deviceScale = .deviceScale()

        var text = 0_f32
        for item in .items
        {
            let current = unwrap item
            if current.isSeparator
            {
                continue
            }

            current.name.compute()
            Painter.computeLayout({0, 0, MaxTextLayoutExtent, MaxTextLayoutExtent}, ref current.name, format, deviceScale)
            text = Math.max(text, current.name.boundRect.width)
        }

        // The right margin is the room the drop-down arrow is painted in, so the field
        // padding is counted again before it: without that the widest entry would read as
        // touching the arrow.
        var width = 2 * metrics.comboBox_Padding + text + metrics.comboBox_RightMargin
        if .maxIconSize
        {
            width += cast(f32, .maxIconSize) + metrics.comboBox_IconTextMargin
        }

        return Math.Point{Math.max(width, metrics.comboBox_Width), metrics.comboBox_Height}
    }

    mtd impl onMouseEvent(evt: *MouseEvent)
    {
        switch evt.kind
        {
        case .Wheel:
            evt.accepted = false
            return

        case .Pressed:
            if evt.button != .Left
            {
                break
            }

            if .showsSegments()
            {
                let index = .segmentAt(.surfaceToLocal(evt.surfacePos))
                if index < .items.count and not .items[index]!.disabled
                {
                    if index == .selectedIndex
                    {
                        .sigSegmentReselected.call(me, index)
                    }
                    else
                    {
                        .applySelectedIndex(index, notify: true)
                    }
                }

                break
            }

            if .popup
            {
                .hidePopup()
            }
            else
            {
                .showPopup()
            }

        case .Move:
            if .showsSegments()
            {
                let index = .segmentAt(.surfaceToLocal(evt.surfacePos), includeDisabled: .glyphSegments)
                if index != .hotSegment
                {
                    .hotSegment = index
                    .invalidate()
                    if .glyphSegments
                    {
                        ToolTip.hide(me)
                        if index < .items.count and
                           .items[index]!.icon.isValid() and
                           not .items[index]!.paint
                        {
                            ToolTip.show(me, evt.surfacePos, .items[index]!.name.text)
                        }
                    }
                }
            }

        case .Enter:
            .isHot = true
            .invalidate()

        case .Leave:
            .isHot      = false
            .hotSegment = Swag.U32.Max
            if .glyphSegments
            {
                ToolTip.hide(me)
            }

            .invalidate()

        default:
            break
        }
    }

    // Keyboard control of the focused combo box. Up/Left and Down/Right move the
    // selection to the previous/next selectable item; Home/End jump to the first/
    // last; Space or Alt+Down opens the drop-down and Escape closes it.
    // Enter opens a closed list when the surface has no available default action.
    mtd impl onKeyEvent(evt: *KeyEvent)
    {
        evt.accepted = false
        if evt.kind != .Pressed
        {
            return
        }

        let alt = evt.modifiers.has(.Alt)

        // When the drop-down is open, the keys drive the list selection.
        if .popup
        {
            switch evt.key
            {
            case .Up:             .popup.moveHighlight(-1)
            case .Down:           .popup.moveHighlight(1)
            case .Home:           .popup.highlightFirst()
            case .End:            .popup.highlightLast()
            case .Return, .Space: .popup.commitHighlighted()
            case .Escape:         .popup.cancel()
            default:              return
            }

            evt.accepted = true
            return
        }

        // Segments are all on screen: the keys move the choice, nothing opens.
        if .showsSegments()
        {
            switch evt.key
            {
            case .Up, .Left:    .selectRelative(-1)
            case .Down, .Right: .selectRelative(1)
            case .Home:         .selectEdge(forward: true)
            case .End:          .selectEdge(forward: false)
            default:            return
            }

            evt.accepted = true
            return
        }

        let defaultButton = .surface?.defaultButton
        if evt.key == .Return and
           evt.modifiers == .None and
           defaultButton and
           defaultButton.isVisible() and
           defaultButton.isEnabled()
        {
            return
        }

        switch evt.key
        {
        case .Down where alt: .showPopup()
        case .Return, .Space: .showPopup()
        case .Up, .Left:      .selectRelative(-1)
        case .Down, .Right:   .selectRelative(1)
        case .Home:           .selectEdge(forward: true)
        case .End:            .selectEdge(forward: false)
        default:              return
        }

        evt.accepted = true
    }
}

private impl ComboBox
{
    // Reports whether the entries stand as segments: the combo asks for it and every entry fits
    // its share of the width. A choice whose words do not fit stays a list that opens.
    mtd showsSegments()->bool
    {
        if not .flags.has(.Segmented) or .items.isEmpty()
        {
            return false
        }

        let metrics = .themeMetrics()
        if .segmentWidths.count == .items.count
        {
            var total = 2 * metrics.comboBox_SegmentInset
            for item, index in .items
            {
                let item = unwrap item
                if item.isSeparator
                {
                    return false
                }

                let width = .segmentContentWidth(item)
                if width + 2 * metrics.comboBox_Padding > .segmentWidths[index]
                {
                    return false
                }

                total += .segmentWidths[index]
            }

            return total <= .clientRect().width
        }

        let share = (.clientRect().width - 2 * metrics.comboBox_SegmentInset) / cast(f32, .items.count)
        for item in .items
        {
            let item  = unwrap item
            let width = .segmentContentWidth(item)
            if item.isSeparator or width + 2 * metrics.comboBox_Padding > share
            {
                return false
            }
        }

        return true
    }

    // Returns the rectangle of segment `index` among `count`, in local coordinates: the frame
    // shares its width evenly, inset by the gap the chosen segment keeps from the frame.
    mtd segmentRect(index, count: u64)->Math.Rectangle
    {
        let gap   = .themeMetrics().comboBox_SegmentInset
        var frame = .clientRect()
        frame.inflate(-gap)
        if .segmentWidths.count == count
        {
            var x = frame.x
            for i in index
            {
                x += .segmentWidths[i]
            }

            return Math.Rectangle{x, frame.y, .segmentWidths[index], frame.height}
        }

        let width = frame.width / cast(f32, Math.max(count, 1))
        return Math.Rectangle{frame.x + width * cast(f32, index), frame.y, width, frame.height}
    }

    // Returns the segment under `pos`, in local coordinates, or `U32.Max`.
    mtd segmentAt(pos: Math.Point, includeDisabled = false)->u32
    {
        let count = .items.count
        for i in count where .segmentRect(i, count).contains(pos)
        {
            if .items[i]!.disabled and not includeDisabled
            {
                return Swag.U32.Max
            }

            return cast(u32, i)
        }

        return Swag.U32.Max
    }

    // Paints the entries as segments: a raised frame, the chosen segment on its own ground,
    // lifted where the theme lifts it, the others in the soft ink.
    mtd paintSegments(painter: *Painter, disabled: bool)
    {
        let colors  = .themeColors()
        let metrics = .themeMetrics()
        let rects   = .themeRects()
        let theme   = .theme()
        let count   = .items.count
        let font    = unwrap .font().regular

        theme.drawSubRect(painter, .clientRect(), ref rects.tabBar_RoundBk, colors.tabBar_RoundBk)
        painter.setParams(.Antialiased)
        for item, i in .items
        {
            let item = unwrap item
            let rect = .segmentRect(i, count)
            if i == .selectedIndex
            {
                let lift = colors.tabItem_RoundLift
                if lift.a
                {
                    var shade = rect
                    shade.offset(0, 1)
                    painter.fillRoundRect(shade, rects.tabItem_RoundSelected.radius, rects.tabItem_RoundSelected.radius, lift)
                }

                theme.drawSubRect(painter, rect, ref rects.tabItem_RoundSelected, colors.tabItem_RoundSelected)
            }
            else if i == .hotSegment and not item.disabled
            {
                theme.drawSubRect(painter, rect, ref rects.tabItem_RoundSelected, colors.tabItem_ButtonHot)
            }

            var ink = i == .selectedIndex ? colors.tabItem_SelectedText : colors.tabItem_HotText
            if disabled or item.disabled
            {
                ink = colors.comboBox_DisabledText
            }

            if item.paint
            {
                var content = rect
                content.inflate(-metrics.comboBox_Padding, 0)
                item.paint(painter, content)
            }
            else if .glyphSegments and item.icon.isValid()
            {
                let glyphInk = disabled or item.disabled ? colors.comboBox_DisabledText : (i == .selectedIndex ? colors.arc : colors.softText)
                paintComboBoxGlyph(painter, item.icon, rect.center(), glyphInk)
            }
            else
            {
                let face  = .font().getFont(item.fontStyle) orelse font
                let text  = item.name.text
                let width = Painter.measureString(text, face).width
                painter.drawString(Math.round(rect.horzCenter() - width * 0.5), face.opticalLineTop(rect.vertCenter()), text, face, ink)
            }
        }
    }

    // Move the selection by 'dir' (+1/-1), skipping separators and clamping at the
    // ends (no wrap-around, matching native combo boxes).
    mtd selectRelative(dir: s32)
    {
        if .items.isEmpty()
        {
            return
        }

        var idx: s32
        if .selectedIndex >= .items.count
        {
            idx = dir > 0 ? -1 : cast(s32, .items.count)
        }
        else
        {
            idx = cast(s32, .selectedIndex)
        }

        for
        {
            idx += dir
            if idx < 0 or idx >= cast(s32, .items.count)
            {
                return
            }

            if not .items[idx]!.isSeparator and not .items[idx]!.disabled
            {
                break
            }
        }

        .setSelectedIndex(cast(u32, idx))
    }

    // Select the first (forward) or last (backward) non-separator item.
    mtd selectEdge(forward: bool)
    {
        if forward
        {
            for itemIt, idx in .items
            {
                let item = unwrap itemIt
                if not item.isSeparator and not item.disabled
                {
                    .setSelectedIndex(cast(u32, idx))
                    return
                }
            }
        }
        else
        {
            for var i = cast(s32, .items.count) - 1; i >= 0; i -= 1
            {
                if not .items[i]!.isSeparator and not .items[i]!.disabled
                {
                    .setSelectedIndex(cast(u32, i))
                    return
                }
            }
        }
    }

    mtd showPopup()
    {
        let popup = PopupListCtrl.create(cast(*Wnd, me))
        .popup              = popup
        popup.minimumWidth  = .minimumPopupWidth
        popup.maximumHeight = .maximumPopupHeight
        popup.itemHeight    = .popupItemHeight
        popup.iconSize      = .popupIconSize
        popup.fitVertically = true

        for itemIt in .items
        {
            let item = unwrap itemIt
            if item.isSeparator
            {
                popup.addSeparator()
            }
            else
            {
                let popupItem = popup.addItem(item.name.text, item.id, item.icon, item.userData0, item.userData1)
                popupItem.disabled = item.disabled
            }
        }

        popup.setSelectedIndex(.selectedIndex)

        popup.sigClosed = func|combo = me|(_, idx)
        {
            if idx != Swag.U32.Max
            {
                combo.setSelectedIndex(idx)
            }

            combo.hidePopup()
        }

        if .popupLayout
        {
            .popupLayout(me, true)
        }

        let rect = .surfaceRect()
        popup.show(rect.x, rect.bottom(), .quietCell ? 0 : rect.width)
        .sigPopupChanged.call(me, popup, true)
    }

    mtd hidePopup()
    {
        let popup = .popup
        if not popup
        {
            return
        }

        let restoreFocus = .hasFocus() and not .hasVisibleFocus() ? .pointerFocusReturn : null

        // Clear the active link before notifying listeners. A close observer can itself close
        // the combo or mutate its items; those operations must not re-enter this close on the
        // same popup. Keep the captured popup alive until every observer has returned.
        .popup = null
        .sigPopupChanged.call(me, popup, false)
        popup.destroy()
        if not .popup
        {
            if .popupLayout
            {
                .popupLayout(me, false)
            }

            .pointerFocusReturn = null
        }

        // Pointer-opened command lists are temporary overlays. Once dismissed they return the
        // keyboard to its previous owner instead of leaving an invisible focus on the field.
        if not .popup and
           restoreFocus and
           not restoreFocus.isPendingDestroy and
           restoreFocus.surface == .surface and
           restoreFocus.isEnabled()
        {
            restoreFocus.setFocus()
        }
    }
}

impl ComboBox
{
    // Paints the drop-down affordance for a compact, host-managed field such as a grid cell.
    //
    // The host keeps input, hit testing, focus, and popup lifecycle. `ground` is the color
    // under the flat field at rest. `applied` paints the filter mark for an active criterion.
    func paintCompactDropDown(theme: *Theme, painter: *Painter, field: Math.Rectangle, ground: Color, hot, applied: bool)
        where ends painter
    {
        let inset = theme.metrics.comboBox_SegmentInset
        let size  = Math.min(theme.metrics.chevron_Size, Math.min(field.width, field.height) - inset * 2)
        if size <= 0
        {
            return
        }

        let colors     = ref theme.colors
        var background = ground
        if hot
        {
            let fill = applied ? colors.selection : colors.comboBox_HotBk
            paintComboBoxFrame(theme, painter, field, fill, colors.comboBox_HotBorder, false, false)
            background = fill
        }

        let icon = theme.icon(applied ? .Filter : .ChevronDown, size)
        let base = applied ? colors.arc : hot ? colors.comboBox_HotText : colors.faintText
        let ink  = base.ensuredContrast(background, applied ? 4.5 : 3.0)
        paintComboBoxGlyph(painter, icon, {field.horzCenter(), field.vertCenter()}, ink)
    }

    // Closes the drop-down list, emitting `sigPopupChanged` before its borrowed popup is destroyed.
    mtd closePopup()->void => .hidePopup()

    // Aligns the selected text within the space between the icon column and the drop-down arrow.
    //
    // This affects selection mode only; editable text and popup entries keep their own layout.
    mtd setTextAlignment(horizontal: StringHorzAlignment)
    {
        if .textHorizontalAlignment == horizontal
        {
            return
        }

        .textHorizontalAlignment = horizontal
        .invalidate()
    }

    // Creates a selection or editable combo box with optional presentation flags.
    #[Swag.Discardable]
    func create(parent: *Wnd, position: Math.Rectangle = {}, id: maybe WndId = null, mode = ComboBoxMode.Selection, flags = ComboBoxFlags.None)->*ComboBox
        where result keeps parent
        where ends parent.children
    {
        Swag.assert(parent != null)
        let metrics = parent.themeMetrics()

        // The theme height is a floor, not a default. A field packed below it clips its own
        // wording and stops matching the fields it stands beside, and a caller asking for a
        // shorter row is really asking for a shorter row, not for a broken control.
        var pos = position
        pos.height = Math.max(pos.height, metrics.comboBox_Height)
        if pos.width == 0
        {
            pos.width = metrics.comboBox_Width
        }

        let result = Wnd.create!{ComboBox}(parent, null, pos, id)

        result.mode        = mode
        result.flags       = flags
        result.focusPolicy = .Tab
        result.wndFlags    |= .FocusRing
        result.minSize.y   = metrics.comboBox_Height

        // An unstated width belongs to the items: the theme width above only gives the
        // field a sane size until the first layout pass measures it, and stays its floor.
        if position.width == 0
        {
            result.preferredSize.x = 0
        }
        else
        {
            result.minSize.x = pos.width
        }

        if result.mode == .Editable
        {
            // The field is the control's own writing surface, not a second stop beside it.
            result.editBox = EditBox.create(result, null, {})
            result.editBox.focusPolicy = .Inner
            result.editBox.setForm(EditBoxForm.Transparent)
        }

        result.sendResizeEvent()
        return result
    }

    // Removes every item and clears the selection without emitting [[Gui.ComboBox.sigChanged]].
    //
    // An editable combo box that had a selection also clears the text it mirrored from it.
    mtd clear()
        where ends any Application.toolTip
    {
        .hidePopup()
        if .glyphSegments
        {
            ToolTip.hide(me)
        }

        .hotSegment  = Swag.U32.Max
        .maxIconSize = 0
        .items.clear()
        .applySelectedIndex(Swag.U32.Max, notify: false)
        .invalidate()
        .invalidateLayout()
    }

    // Appends a selectable item and returns its stable heap object.
    #[Swag.Discardable]
    mtd addItem(name: maybe string, id: maybe WndId = null, icon: Icon = {}, userData0: maybe *void = null, userData1: maybe *void = null)->*ComboBoxItem
        where result keeps icon.imageList
        where result keeps .items
        where .items keeps icon.imageList
        where ends .items
    {
        with let item = .items.allocate()
        {
            .name.set(name)
            .icon      = icon
            .commandId = id orelse ""
            .id        = id ? .commandId.toString() : null
            .userData0 = userData0
            .userData1 = userData1
        }

        if item.icon.isValid()
        {
            .maxIconSize = Math.max(.maxIconSize, cast(s32, item.icon.sizeX))
        }

        .items.add(item)
        .hidePopup()
        .invalidate()
        .invalidateLayout()
        return item
    }

    // Appends a non-selectable separator and returns its stable heap object.
    #[Swag.Discardable]
    mtd addSeparator()->*ComboBoxItem
        where ends .items
    {
        let item = .items.allocate()
        item.isSeparator = true
        .items.add(item)
        .hidePopup()
        .invalidate()
        .invalidateLayout()
        return item
    }

    // Removes one item while preserving order and adjusts the selection silently.
    mtd removeItemAt(index: u32)
    {
        Swag.assert(index < .items.count)
        .hidePopup()
        .items.deleteAt(index)
        .recomputeMaximumIconWidth()

        if .selectedIndex == index
        {
            .applySelectedIndex(Swag.U32.Max, notify: false)
        }
        else if .selectedIndex > index and .selectedIndex != Swag.U32.Max
        {
            .selectedIndex -= 1
        }

        .invalidate()
        .invalidateLayout()
    }

    // Returns the selected item, or null when the combo box has no selection.
    mtd const selectedItem()->maybe *ComboBoxItem
    {
        if .selectedIndex >= .items.count
        {
            return null
        }

        return .items[.selectedIndex]
    }

    // Opens the drop-down without moving keyboard focus away from the combo box.
    mtd openPopup()
    {
        if not .popup
        {
            .showPopup()
        }
    }

    // Selects one selectable item and optionally emits the change signal and command.
    mtd setSelectedIndex(index: u32, notify = true)
    {
        Swag.assert(index < .items.count)
        Swag.assert(not .items[index]!.isSeparator)
        .applySelectedIndex(index, notify)
    }

    // Removes the current selection and optionally emits the change signal.
    mtd clearSelection(notify = true)
    {
        .applySelectedIndex(Swag.U32.Max, notify)
    }

    // Adds and removes presentation options, then repaints the combo box.
    mtd updateFlags(add: ComboBoxFlags = .None, remove = ComboBoxFlags.None)
    {
        .flags.add(add)
        .flags.remove(remove)
        .invalidate()
        .invalidateLayout()
    }

    // Measures the content painted inside a segment, before its padding.
    internal mtd segmentContentWidth(item: *ComboBoxItem)->f32
    {
        if item.paintWidth > 0
        {
            return item.paintWidth
        }

        if .glyphSegments and not item.paint and item.icon.isValid()
        {
            return item.icon.sizeX
        }

        let regular = unwrap .font().regular
        let face    = .font().getFont(item.fontStyle) orelse regular
        return Painter.measureString(item.name.text, face).width
    }

    // Gives a hosted segmented combo the measured width of each item, instead of equal shares.
    // An empty list restores the usual equal-width rule.
    internal mtd setSegmentWidths(widths: Array!{f32})
        where ends .segmentWidths
    {
        .segmentWidths.clear()
        for width in widths
        {
            .segmentWidths.add(width)
        }

        .invalidate()
        .invalidateLayout()
    }
}

private impl ComboBox
{
    mtd applySelectedIndex(index: u32, notify: bool)
    {
        if index < .items.count and .items[index]!.disabled
        {
            return
        }

        if index == .selectedIndex
        {
            return
        }

        .selectedIndex = index
        let editBox = .editBox
        if editBox
        {
            if .selectedIndex < .items.count
            {
                editBox.setText(.items[.selectedIndex]!.name.text)
            }
            else
            {
                editBox.setText("")
            }
        }

        if notify
        {
            .sigChanged.call(me, .selectedIndex)
            if .selectedIndex < .items.count
            {
                .postCommandEvent(.items[.selectedIndex]!.id)
            }
        }

        .invalidate()
    }

    mtd recomputeMaximumIconWidth()
    {
        .maxIconSize = 0
        for item in .items
        {
            let current = unwrap item
            if current.icon.isValid()
            {
                .maxIconSize = Math.max(.maxIconSize, cast(s32, current.icon.sizeX))
            }
        }
    }
}
