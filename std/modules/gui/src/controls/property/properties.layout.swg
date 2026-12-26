#global public

using Core, Pixel

// Layout geometry of the property control: grid/condensed column metrics, list useful/content
// widths, and the condensed-cell adaptations. Split out of properties.swg so the geometry lives
// in one place. See also properties.paint.swg and the two-pass resize loop in propertiesview.swg.
internal impl Properties
{
    // The window into which a row's trailing action widgets are placed. Grid docks them on the row
    // cell; list places them on the name label in local content coordinates. Null for rows with no
    // label in list mode.
    mtd rowActionArea(item: *PropertiesItem)->maybe *Wnd
        where result from item => .isGridLike() ? item.line : cast(maybe *Wnd, item.label)
}

impl Properties
{
    // Returns whether the presentation belongs to the grid family, `Grid` or `Condensed`.
    //
    // Both share the column-based layout, the expand and collapse behavior, and the column
    // separator; only their metrics differ.
    mtd isGridLike()->bool => .kind == .Grid or .kind == .Condensed

    // In condensed mode the value editors fill the whole value cell (both axes),
    // staying flat and edge-to-edge instead of floating as a smaller bordered box.
    internal mtd adaptCondensedControl(wnd: *Wnd)
    {
        if .kind != .Condensed
        {
            return
        }

        wnd.dockStyle = .Center
        wnd.maxSize.x = 0
    }

    // The closed value follows the condensed pitch. Opening it gives the standard-height
    // field and its keyboard focus outline room before the drop-down is anchored.
    internal mtd adaptCondensedCombo(item: *PropertiesItem, combo: *ComboBox)
        where combo.popupLayout keeps item
        where combo.popupLayout keeps me
    {
        if .kind != .Condensed
        {
            return
        }

        combo.dockStyle = .Center
        if not combo.flags.has(.Segmented)
        {
            combo.maxSize.x = 0
        }

        combo.minSize.y = 0
        combo.quietCell = true
        let restingHeight = item.valueCellHeight
        combo.popupLayout = func|prop = me, item, restingHeight|(field, open)
        {
            if item.line.isPendingDestroy
            {
                return
            }

            let metrics = field.themeMetrics()
            let inset   = open ? Math.ceil(metrics.focusRing_Offset + metrics.focusRing_Size) : 0
            let height  = open ? Math.max(restingHeight, metrics.comboBox_Height + 2 * inset) : restingHeight
            field.margin.y, field.margin.w = inset
            item.valueCellHeight           = height
            item.line.position.height      = height + item.line.padding.w
            item.line.preferredSize.y      = item.line.position.height
            prop.edView.sendResizeEvent()
            if open
            {
                prop.ensureItemVisible(item)
            }
        }
    }

    // Flatten an edit box for the condensed cell look: no background/border at
    // rest (only when invalid), with a small horizontal padding so the text does
    // not touch the column separator.
    internal mtd flattenCondensedEdit(ed: *EditBox)
    {
        if .kind != .Condensed
        {
            return
        }

        ed.setForm(.Transparent)
        let inset = ed.themeMetrics().property_FieldGap
        ed.setAllPaddings({inset, 0, inset, 0})
    }

    // Sets the requested label-column width in grid layouts; other presentations ignore it.
    mtd setNameColumnWidth(width: s32)
        where ends any Label.name
    {
        if not .isGridLike()
        {
            return
        }

        .gridColumnSizeReq = Math.max(width, .gridMarginColumn)
        .refreshGridColumnLayout()
        .applyLayout()
        .invalidate()
    }

    // Re-clamps the grid label column to the current control width.
    internal mtd refreshGridColumnLayout()
    {
        if not .isGridLike()
        {
            return
        }

        var width = .gridColumnSizeReq
        if width == 0
        {
            width = cast(s32, .automaticGridColumnWidth())
        }

        .gridColumnSize = .clampColumnSize(width)
        .syncColumnLabels()
    }
}

internal impl Properties
{
    // List/Panel geometry: rows, labels and descriptions span the whole control, so the
    // useful row width (selection/hot/hit-test) tracks the live view width; editorWidth
    // is only the build-time fallback, before the first layout has sized the view. The
    // value editors keep their own cap (editorWidth / the EditSize attribute), so only
    // the texts stretch — the look of an editor's settings page.
    mtd listUsefulWidth()->f32
    {
        Swag.assert(not .isGridLike())
        var width = cast(f32, .editorWidth)
        if .edView.position.width > 0
        {
            width = .edView.position.width
        }

        return Math.max(width, cast(f32, (.leftMargin + .rightMargin)) + 1.0)
    }

    mtd listContentWidthFromUseful(width: f32)->f32
    {
        Swag.assert(not .isGridLike())
        return Math.max(width - .leftMargin - .rightMargin, 1.0)
    }

    mtd listContentWidth()->f32 => .listContentWidthFromUseful(.listUsefulWidth())

    mtd setListContentPadding(wnd: maybe *Wnd)
    {
        if .isGridLike() or not wnd
        {
            return
        }

        wnd.padding.x = .leftMargin
        wnd.padding.z = .rightMargin
        if .kind == .List
        {
            wnd.padding.w = .listContentPaddingBottom
        }
    }

    // Right edge (in row-content coordinates) of the revert/action column: anchored to
    // the value column (editorWidth), not to the full row width, so the arrows stay
    // lined up with the editors whatever the control width.
    mtd listActionRight()->f32 => .listContentWidthFromUseful(cast(f32, .editorWidth)) - PropRevertGap

    mtd positionListActionButton(item: *PropertiesItem, btn: maybe *IconButton)
    {
        if .isGridLike() or not btn or item.label == null
        {
            return
        }

        btn.position.x = Math.round(.listActionRight() - btn.position.width)
        btn.position.y = Math.round((item.label.position.height - btn.position.height) * 0.5)
    }

    // Keep the column stable across search and section filters. At narrow widths, protect
    // the value column and let the captions end in an ellipsis.
    mtd automaticGridColumnWidth()->f32
    {
        const DefaultWidth = 150_f32
        let available = .edView.position.width
        if available <= 0
        {
            return DefaultWidth
        }

        let markSpace = .nameMarkSpace()
        var width     = DefaultWidth
        for entry in .items
        {
            let item = unwrap entry
            if item.label == null or .isGridHeader(item) or item.flags.has(.Note)
            {
                continue
            }

            var caption = .captionWidth(item.label) + .itemIndent(item) + .itemLabelGutter(item)
            if item.groupSwitch
            {
                caption += .groupSwitchWidth()
            }

            width = Math.max(width, caption + markSpace)
        }

        return Math.min(width, Math.floor(available * 0.5))
    }

    mtd captionWidth(label: *Label)->f32
    {
        if not label.font().regular
        {
            return 0
        }

        // Measure the same glyphs, including fallback and device snapping, as the label paints.
        let width = label.itf.measureContent({}).x
        let inset = label.textPadding.x + label.textPadding.z + label.padding.x + label.padding.z
        return Math.ceil(Math.max(width - inset, 0))
    }

    mtd nameMarkSpace()->f32 => .themeMetrics().property_FieldGap + 2 * .themeMetrics().property_ModifiedMarkSize

    // The panel's single-line composites own their visible captions. The hidden field label
    // still carries the reflected name, but it has no place in the rendered row.
    mtd panelCaption(item: *PropertiesItem)->maybe *Label
        where result from item
    {
        if item.sliderBox != null
        {
            return item.sliderBox.label
        }

        if item.editBox != null
        {
            if item.editBox.parent is EditCtrl as edit
            {
                return edit.label
            }
        }

        if item.comboBox != null
        {
            if item.comboBox.parent is ComboCtrl as combo
            {
                return combo.label
            }
        }

        return null
    }

    mtd resizePanelCaptions(contentWidth: f32)
    {
        if .kind != .Panel
        {
            return
        }

        let markSpace = .nameMarkSpace()
        var width     = 60_f32
        for entry in .items
        {
            let item = unwrap entry
            if let label = .panelCaption(item)
            {
                width = Math.max(width, .captionWidth(label) + markSpace)
            }
        }

        width = Math.min(width, Math.floor(contentWidth * 0.45))
        for entry in .items
        {
            let item  = unwrap entry
            let label = .panelCaption(item)
            if not label
            {
                continue
            }

            label.updateFlags(.Ellipsis)
            label.setTextPadding({0, 0, markSpace, 0})
            if .captionWidth(label) + markSpace > width
            {
                label.toolTip = label.text()
            }
            else
            {
                label.toolTip = item.description
            }

            if item.sliderBox != null
            {
                let slider = item.sliderBox
                slider.setLayoutMetrics(width, slider.valueWidth, slider.spacing)
            }
            else if label.parent is EditCtrl as edit
            {
                edit.setLayoutMetrics(width, edit.editWidth, edit.spacing)
            }
            else if label.parent is ComboCtrl as combo
            {
                combo.setLayoutMetrics(width, combo.comboWidth, combo.spacing)
            }
        }
    }

    mtd clampColumnSize(size: s32)->s32
    {
        let maxSize = cast(s32, .position.width) - .gridMarginColumn - .leftMargin - .rightMargin
        if maxSize < .gridMarginColumn
        {
            return Math.max(size, .gridMarginColumn)
        }

        return Math.clamp(size, .gridMarginColumn, maxSize)
    }

    mtd isGridHeader(item: *PropertiesItem)->bool => .isGridLike() and item.flags.has(.Section | .Category | .Header)

    mtd gridHeaderLabelWidth(item: *PropertiesItem)->f32
    {
        var width = .edView.position.width
        if width <= 0
        {
            width = .position.width
        }

        if width <= 0
        {
            width = item.line.position.width
        }

        return Math.max(width - item.line.margin.x - item.line.margin.z - item.label.margin.x - item.label.margin.z, 1.0)
    }

    // Horizontal indent (px) of a data row's name label + disclosure triangle. Nesting depth is
    // carried by indentation (the primary hierarchy cue) rather than by a per-level background
    // tint. Headers (section/category) span the full width and are never indented. Depth 0 is a
    // top-level field (level 1); every nested struct/array level adds one gridIndentSize step.
    // Data-column depth of a row: 0 for a top-level field (level 1), +1 per nested struct/array.
    mtd itemDepth(item: *PropertiesItem)->u32 => item.level > 0 ? item.level - 1 : 0_u32

    mtd itemIndent(item: *PropertiesItem)->f32
    {
        if not .isGridLike()
        {
            return 0
        }

        // Headers (section/category/subgroup/decorator) indent by their own level: a top-level
        // header is at 0, a nested subgroup one step in — so its band label lines up with the
        // (level-1)-based indent of the fields it groups.
        if .isGridHeader(item)
        {
            return cast(f32, item.level) * cast(f32, .gridIndentSize)
        }

        return cast(f32, .itemDepth(item)) * cast(f32, .gridIndentSize)
    }

    // Does the given data-column depth show any disclosure triangle? An ancestor depth always does
    // (a parent has children), so in practice only the deepest, all-leaf levels come back false.
    // Recomputed by computeLevelMarks on every structural change.
    mtd levelReservesMark(depth: u32)->bool => depth < .gridLevelHasMark.count ? .gridLevelHasMark[depth] : false

    // Width of the disclosure-triangle slot in front of a data row's label. Full leftMargin when
    // the row's depth has any expandable item (so leaf rows stay aligned with their expandable
    // siblings); shrunk when the whole depth is mark-less, reclaiming that horizontal room so a
    // group of pure-leaf fields tucks in closer under its parent instead of leaving an empty slot.
    mtd itemLabelGutter(item: *PropertiesItem)->f32
    {
        if not .isGridLike() or item.flags.has(.Category | .Header)
        {
            return cast(f32, .leftMargin)
        }

        return .levelReservesMark(.itemDepth(item)) ? cast(f32, .leftMargin) : cast(f32, .leftMargin) * 0.5
    }

    // Recompute, per data-column depth, whether any row at that depth is expandable. Drives
    // itemLabelGutter so mark-less depths don't reserve triangle room. Cheap (one pass, tiny
    // depths), so it just runs on every structural update.
    mtd computeLevelMarks()
        where ends .gridLevelHasMark
    {
        .gridLevelHasMark.clear()
        if not .isGridLike()
        {
            return
        }

        for itemIt in .items
        {
            let item = unwrap itemIt
            if .isGridHeader(item) or not item.numChilds
            {
                continue
            }

            let depth = .itemDepth(item)
            while .gridLevelHasMark.count <= depth
            {
                .gridLevelHasMark.add(false)
            }

            .gridLevelHasMark[depth] = true
        }
    }

    mtd syncColumnLabel(item: *PropertiesItem)
    {
        if item.label == null
        {
            return
        }

        // Note rows own their layout (a full-width info bar with custom paddings), so leave them be.
        if item.flags.has(.Note)
        {
            return
        }

        if .isGridHeader(item)
        {
            var textPadding = item.label.textPadding
            textPadding.x = .itemLabelGutter(item) + .itemIndent(item)
            item.label.setTextPadding(textPadding)
            item.label.margin.z       = 0
            item.label.position.width = .gridHeaderLabelWidth(item)
        }
        else
        {
            var textPadding = item.label.textPadding
            textPadding.x = .itemIndent(item) + .itemLabelGutter(item)
            if item.groupSwitch
            {
                textPadding.x += .groupSwitchWidth()
            }

            textPadding.z = .nameMarkSpace()
            item.label.setTextPadding(textPadding)
            item.label.position.width = .gridColumnSize
        }
    }

    mtd syncColumnLabels()
    {
        for item in .items
        {
            .syncColumnLabel(unwrap item)
        }
    }

    mtd columnPosition()->f32 => .gridColumnSize + .gridMarginColumn * 0.5
}
