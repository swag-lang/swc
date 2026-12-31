#global public

using Core, Pixel

// Rendering of the property control: the per-row background/focus/hot chrome, the live column
// resize rule, and the disclosure icon. The control-level onPaint (separator-color
// animation) is in properties.swg with the other IWnd events; the inline validation bar this
// draws lives in validation.swg (paintValidationBar).
internal impl Properties
{
    mtd disclosureIconPosition(item: *PropertiesItem, r: Math.Rectangle, icon: Icon)->Math.Point
    {
        // A group of a list or a panel keeps its chevron in the slot before its name.
        if not .isGridLike() and item.label != null
        {
            let x = .groupGuideX(item) - icon.sizeX * 0.5
            return Math.Point{Math.round(x), Math.round(.headLineCenterY(item) - icon.sizeY * 0.5)}
        }

        let iconX       = r.x + .itemIndent(item) + Math.max(.leftMargin - icon.sizeX, 0.0) * 0.5
        let iconCenterY = (item.label != null) ? item.label.position.vertCenter() : r.vertCenter()
        return Math.Point{iconX, iconCenterY - icon.sizeY * 0.5}
    }

    mtd paintBackItem(painter: *Painter, item: *PropertiesItem, wndItem: *Wnd)
    {
        // Spacer decorator: a pure vertical gap — no background, border or content.
        if item.flags.has(.Spacer)
        {
            return
        }

        var colBkBk, colBk: Color

        let theme   = .wnd.theme()
        let colors  = .wnd.themeColors()
        let metrics = .wnd.themeMetrics()
        if .rowGrounds and item == .selItem
        {
            colBk = colors.prop_FocusBk
        }
        else if .rowGrounds and .hotItem == item and .hotItem!.line.isEnabled()
        {
            colBk = colors.prop_HotBk
        }

        item.aniFocusBk.apply(wndItem, colBk)

        // Use the same bounds as the row's controls and hit test, leaving its margins clear.
        let r = wndItem.clientRect()

        // HelpBox note decorator: a soft info bar spanning the row. The styled label (built with the
        // info icon + text color) paints on top; no grid border, separator or disclosure.
        if item.flags.has(.Note)
        {
            var bar = r
            bar.inflate(-3)
            painter.fillRect(bar, colors.embInfo_InformationBk)
            return
        }

        // When a validation bar grows the grid row, the row chrome (background, border, focus
        // box) wraps the whole thing so the bar reads as part of the row. The column separator
        // is the exception: it must stop at the value cell, since the bar spans full width.
        var valueCellBottom = r.bottom()
        if .isGridLike() and item.validationLabel != null and item.validationLabel.isVisible()
        {
            valueCellBottom = item.validationLabel.position.y - .valBarGap
        }

        // Background. Group headers (section/category) get a band; data rows stay transparent —
        // nesting depth is carried by the label indent, not a per-level tint (which turns muddy
        // past a couple of levels). The hovered branch is marked by the guide bar drawn below.
        if .isGridLike() and item.flags.has(.Section)
        {
            colBkBk = colors.prop_SectionBk
        }
        else if .isGridLike() and item.flags.has(.Category | .Header)
        {
            colBkBk = colors.prop_CategBk
        }

        painter.fillRect(r, colBkBk)

        // Inset the hot and focus ground so it leaves space around the row's content and edges.
        var stateRect = r
        stateRect.inflate(-metrics.property_ControlInset, -metrics.property_ControlInset)
        theme.drawSubRect(painter, stateRect, ref theme.rects.selectionBox_Bk, item.aniFocusBk.cur())

        // A search marks what it found in the name, on the highlight ground, under the words.
        if not .stringFilter.isEmpty()
        {
            .paintNameMatch(painter, item)
        }

        // The column boundary is visible only while it is being targeted. Extend that live rule
        // through the layout margins so adjacent row segments meet without clipped ends.
        if .isGridLike() and not item.flags.has(.NoSeparator) and (.cursorSet or .resizingColumn)
        {
            let top  = r.y - wndItem.margin.y
            let bot  = valueCellBottom + wndItem.margin.w
            let x    = .columnPosition() - item.line.position.x
            let rect = Math.Rectangle{x - 1, top, 2, Math.max(bot - top, 1.0)}
            painter.fillRect(rect, .aniBar.cur())
        }

        // The guides of the groups the row stands in run under everything else it draws.
        .paintGroupGuides(painter, item, wndItem, r)

        // Read-only fields show a lock; editable fields changed from their default show a dot.
        // An open group leaves the dot to the changed fields it shows.
        if item.data and .isItemReadOnly(item)
        {
            .paintNameMark(painter, item, modified: false)
        }
        else if item.isModified and
                .revertButtonsVisible and
                not (item.flags.has(.Group) and item.flags.has(.Expanded))
        {
            .paintNameMark(painter, item, modified: true)
        }

        // A section label in a panel is followed by one hairline to the end of the row: the
        // label and the line already say where a group starts, so no band stands behind it.
        if .kind == .Panel and .sectionRules and item.flags.has(.Category) and item.label != null
        {
            // The words are tracked out, so their run is wider than the face alone measures it.
            let label    = item.label
            let font     = unwrap label.font().regular
            let caption  = Painter.shapeRun(label.text(), font, letterSpacing: metrics.sectionLabel_LetterSpacing)
            let width    = caption.metrics.width + label.textPadding.x
            let left     = label.position.x + width + metrics.dialog_BtnPadding
            let y        = Math.round(label.position.vertCenter())
            let right    = wndItem.paddedClientRect().right()
            if left < right
            {
                painter.fillRect(Math.Rectangle{left, y, right - left, metrics.separator_HairlineSize}, colors.line)
            }
        }

        // Validation feedback: a dot in the tone and the message in the tone under the value
        // cell, with a critical ring around the editor of a failure.
        .paintValidationBar(painter, item)

        // Expand/Collapse: a small faint chevron before a section label. The title of a whole
        // structure needs none: it is the grid's own heading.
        if item.flags.has(.Group)
        {
            .paintGroupHeader(painter, item, wndItem)
        }

        if .canCollapse(item) and not item.flags.has(.Section)
        {
            let expand    = .theme().icon(item.flags.has(.Expanded) ? .ChevronDown : .ChevronRight, .themeMetrics().chevron_Size)
            let iconColor = item.line.isDisabled() ? colors.label_DisabledIcon : colors.faintText
            let iconPos   = .disclosureIconPosition(item, r, expand)
            expand.paint(painter, iconPos.x, iconPos.y, iconColor)
        }
    }

    // Returns whether the name of `item` answers the text filter.
    mtd matchesName(item: *PropertiesItem)->bool
    {
        return item.label != null and .stringFilterMatcher.isMatch(item.label.text())
    }

    // Lays the highlight ground under the characters of the name of `item` the text filter found.
    mtd paintNameMatch(painter: *Painter, item: *PropertiesItem)
        where .stringFilterMatcher.terms keeps item
        where ends painter
    {
        if not .matchesName(item)
        {
            return
        }

        let label = item.label
        if not label.isLocallyVisible()
        {
            .paintCaptionMatch(painter, item)
            return
        }

        let font = label.font().regular
        if not font
        {
            return
        }

        // The first line of the name, as the marks after it: a list name wraps from the top, a
        // grid name is centred.
        let plain = label.text()
        let left  = label.position.x + label.textPadding.x
        var top   = label.position.vertCenter() - font.height * 0.5
        switch label.textVerticalAlignment
        {
        case .Top: top = label.position.y + label.textPadding.y
        case .OpticalCenter: top = font.opticalLineTop(label.position.vertCenter())
        default:   break
        }

        .paintMatchSpans(painter, plain, font, left, top, label.position.right() - label.textPadding.z)
    }

    // The same ground for a row whose check box carries the name.
    private mtd paintCaptionMatch(painter: *Painter, item: *PropertiesItem)
        where .stringFilterMatcher.terms keeps item
        where ends painter
    {
        if item.checkBox == null
        {
            return
        }

        let check = item.checkBox
        let font  = check.font().regular
        if not font
        {
            return
        }

        let rect = check.rectRelativeTo(item.line)
        let top  = font.opticalLineTop(rect.vertCenter())
        .paintMatchSpans(painter, item.label.text(), font, rect.x + check.markerCaptionInset(), top, rect.right())
    }

    private mtd paintMatchSpans(painter: *Painter, plain: string, font: *Font, left, top, textRight: f32)
        where ends painter
    {
        for span in .stringFilterMatcher.findAll(plain)
        {
            let before = Painter.measureString(plain[until span.start], font).width
            let after  = Painter.measureString(plain[until span.start + span.length], font).width
            if left + before >= textRight
            {
                break
            }

            let right = Math.min(left + after, textRight)
            painter.fillRect(Math.Rectangle{Math.round(left + before), Math.round(top), Math.round(right - left - before), font.height}, .themeColors().highlight)
        }
    }

    // Draws a mark right after the name of `item`: the Arc dot of a value changed from its default
    // when `modified`, otherwise the faint padlock of a read-only value.
    mtd paintNameMark(painter: *Painter, item: *PropertiesItem, modified: bool)
    {
        // A self-labelled control of a panel carries its own words: the mark follows them.
        if (.kind == .Panel or (item.label != null and not item.label.isLocallyVisible())) and
           .paintSelfLabelMark(painter, item, modified)
        {
            return
        }

        // A row with no name at all, such as one flag of an enumeration, never assigned the label:
        // it is compared before it is read.
        if item.label == null
        {
            return
        }

        let label = item.label
        if label.text().count == 0 or
           not label.isLocallyVisible() or
           label.position.width <= 0
        {
            return
        }

        let font = label.font().regular
        if not font
        {
            return
        }

        // The first line of the name: a list name wraps from the top, a grid name is centred.
        let metrics = .themeMetrics()
        let size    = metrics.property_ModifiedMarkSize
        // The width of the glyphs as the screen draws them: measured at another density, the gap
        // before the mark would change with the length of the name.
        let width   = .captionWidth(label)
        let right   = label.position.right() - label.textPadding.z
        let left    = label.position.x + label.textPadding.x
        if right <= left
        {
            return
        }

        let x       = Math.min(left + width, right) + 1.5 * size
        var centerY = label.position.vertCenter()
        if not .isGridLike()
        {
            centerY = label.position.y + label.textPadding.y + font.height * 0.5 + font.opticalOffset()
        }

        .paintPropertyMark(painter, x, centerY, modified)
    }

    // A panel's mark belongs beside the caption of its editor or checkbox.
    mtd paintSelfLabelMark(painter: *Painter, item: *PropertiesItem, modified: bool)->bool
        where ends painter
    {
        let words = .panelCaption(item)
        let size  = .themeMetrics().property_ModifiedMarkSize
        var right, centerY: f32
        if words
        {
            let font = words.font().regular
            if not font or not words.isLocallyVisible()
            {
                return false
            }

            let rect  = words.rectRelativeTo(item.line)
            let width = .captionWidth(words)
            let room  = rect.width - words.textPadding.x - words.textPadding.z
            if room <= 0
            {
                return true
            }

            right   = rect.x + words.textPadding.x + Math.min(width, room)
            centerY = rect.vertCenter()
        }
        else if item.checkBox != null
        {
            let check = item.checkBox
            let font  = check.font().regular
            if not font
            {
                return false
            }

            let rect  = check.rectRelativeTo(item.line)
            let width = check.captionWidth()
            right   = rect.x + check.markerCaptionInset() + width
            centerY = rect.vertCenter() + font.opticalOffset()
            if right + .nameMarkSpace() > rect.right()
            {
                return true
            }
        }
        else
        {
            return false
        }

        .paintPropertyMark(painter, right + 1.5 * size, centerY, modified)
        return true
    }

    mtd paintPropertyMark(painter: *Painter, x, centerY: f32, modified: bool)
        where ends painter
    {
        let metrics = .themeMetrics()
        let size    = metrics.property_ModifiedMarkSize
        if modified
        {
            painter.setParams(.Antialiased)
            painter.fillCircle(x + size * 0.5, centerY, size * 0.5, .themeColors().arc)
            return
        }

        let lock = .theme().icon(.Lock, metrics.iconText_Margin + size)
        lock.paint(painter, x, centerY - lock.sizeY * 0.5, .themeColors().faintText)
    }
}
