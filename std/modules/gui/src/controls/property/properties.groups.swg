#global public

using Core, Pixel, Swag

// Groups: the rows of a nested structure. In every presentation a group is a header row with a
// chevron and the structure's name over its fields, which stand one step in. A pale guide runs
// under the chevron down to the last visible field, so the extent of the group reads without a
// box. A group folds; the first level is open and deeper levels start folded, and the grid keeps
// each group's state across rebuilds. When the structure has an `enabled` flag, its check box
// moves into the header and its own row is hidden. A group switched off says so on the right
// and fades the words of its fields, which stay editable. A folded group sums its content up on
// the right, and the Arc dot of a change it hides climbs onto its header.
internal impl Properties
{
    // Reports whether `item` folds: any row with descendants in grid presentations, a group in all.
    mtd canCollapse(item: *PropertiesItem)->bool => item.numChilds > 0 and (.isGridLike() or item.flags.has(.Group))

    // Reports whether a press at `pt` (grid coordinates) or `surfacePos` falls on the chevron of `item`.
    mtd hitsDisclosure(item: *PropertiesItem, pt: Math.Point, surfacePos: Math.Point)->bool
    {
        if not .canCollapse(item)
        {
            return false
        }

        if .isGridLike()
        {
            return pt.x < cast(f32, .leftMargin) + .itemIndent(item)
        }

        let local = item.line.surfaceToLocal(surfacePos)
        return local.x < .groupGuideX(item) + .groupSlot() * 0.5
    }

    // Number of groups `item` stands in, itself included.
    mtd groupDepth(item: maybe *PropertiesItem)->u32
    {
        var depth = 0_u32
        var scan  = item
        while scan
        {
            if scan.flags.has(.Group)
            {
                depth += 1
            }

            scan = scan.parent
        }

        return depth
    }

    // Width of the chevron slot before the name of a group, in list and panel presentations.
    mtd groupSlot()->f32
    {
        let metrics = .themeMetrics()
        return metrics.chevron_Size + 2 * metrics.btnCheck_Padding
    }

    // Room the switch of a group header takes before its name.
    mtd groupSwitchWidth()->f32
    {
        let metrics = .themeMetrics()
        return metrics.btnCheck_Size + metrics.btnCheck_Padding
    }

    // Horizontal step of a list or panel row: one chevron slot per enclosing group.
    mtd listIndent(item: *PropertiesItem)->f32
    {
        if .isGridLike()
        {
            return 0
        }

        return cast(f32, .groupDepth(item.parent)) * .groupSlot()
    }

    // Moves a list or panel row in by the groups that hold it.
    mtd indentListRow(item: *PropertiesItem)
    {
        if .isGridLike()
        {
            return
        }

        item.line.padding.x = .leftMargin + .listIndent(item)
    }

    // The group path of `item`, which keeps its open state across rebuilds.
    mtd groupKey(item: *PropertiesItem)->String
    {
        var names: Array!{string}
        var scan = cast(maybe *PropertiesItem, item)
        while scan
        {
            names.add(scan.typeValue.name orelse "")
            scan = scan.parent
        }

        var key: String
        for i in reversed(names.count)
        {
            key.append(names[i])
            key.append("/")
        }

        return key
    }

    // Records the open state of every group before the rows go.
    mtd rememberGroups()
    {
        for it in .items
        {
            let item = unwrap it
            if item.flags.has(.Group)
            {
                discard .groupExpansion.add(.groupKey(item), item.flags.has(.Expanded))
            }
        }
    }

    // Completes the header row of a nested structure once its fields are built: its open state,
    // its words, and the `enabled` flag it hoists.
    mtd finishGroup(item: *PropertiesItem, index: u64)
    {
        var expanded = .groupDepth(item) <= 1 and not .groupsStartFolded
        if let entry = .groupExpansion.tryFind(.groupKey(item))
        {
            expanded = entry.value
        }

        if expanded
        {
            item.flags.add(.Expanded)
        }

        if item.label != null and not .isGridLike()
        {
            var textPadding = item.label.textPadding
            textPadding.x = .groupSlot()
            item.label.setTextPadding(textPadding)
            if item.labelDesc != null
            {
                item.labelDesc.setTextPadding({.groupSlot(), 0, 0, 0})
            }
        }

        if item.numChilds == 0
        {
            return
        }

        for i in index + 1 until index + 1 + item.numChilds
        {
            let child = unwrap .items[i]
            if child.parent == item and
               child.checkBox != null and
               child.typeValue.name == "enabled"
            {
                .hoistGroupSwitch(item, child)
                break
            }
        }
    }

    // Moves the check box of the `enabled` field `sw` into the header of `group`. The field keeps
    // its row, hidden, which still writes the value, records the undo and answers the notify
    // interface; the header box only mirrors it.
    mtd hoistGroupSwitch(group: *PropertiesItem, sw: *PropertiesItem)
    {
        if group.label == null
        {
            return
        }

        sw.flags.add(.GroupSwitch | .NoFocus)
        group.groupSwitch = sw

        let size       = .themeMetrics().btnCheck_Size
        with let check = CheckButton.create(group.label, "", Math.Rectangle{0, 0, size, size})
        {
            .toolTip = sw.description
        }

        group.switchCheck = check
        .syncGroupSwitch(group)

        check.sigChanged += func|prop = me, group|(c)
        {
            discard prop.switchGroup(group, c.isChecked())
        }

        // A row with a refresh signal is refreshed by it alone, so the bool refresh goes first.
        sw.sigRefresh += func|prop = me, group|(it)
        {
            prop.refreshBool(it)
            prop.syncGroupSwitch(group)
        }

        group.sigResize += func|prop = me|(it)
        {
            prop.placeGroupSwitch(it)
        }

        // The words of the flag now belong to the header.
        if not sw.description.isEmpty() and group.description.isEmpty()
        {
            group.assignDescription(sw.description)
            group.filter += " "
            group.filter += sw.description
            if .kind == .List and group.labelDesc == null
            {
                with let labelDesc = Label.create(group.line, "", Math.Rectangle{0, 0, .listContentWidth(), 0})
                {
                    .updateFlags(.WordWrap | .AutoHeight)
                    .setTextAlignment(.Left, .Top)
                    .margin.w = me.listDescMarginAfter
                    .setText(sw.description)
                    me.styleListDescription(labelDesc)
                }

                group.assignDescriptionLabel(labelDesc)
            }
            else if not .isGridLike()
            {
                group.label.toolTip = sw.description
            }
        }

        // The name moves after the box.
        if not .isGridLike()
        {
            var textPadding = group.label.textPadding
            textPadding.x = .groupSlot() + .groupSwitchWidth()
            group.label.setTextPadding(textPadding)
            if group.labelDesc != null
            {
                group.labelDesc.setTextPadding({textPadding.x, 0, 0, 0})
            }
        }
    }

    // Shows the state of the hoisted flag in the header box.
    mtd syncGroupSwitch(group: *PropertiesItem)
        where ends any Application.animator.animations
    {
        let sw = group.groupSwitch
        if not sw or group.switchCheck == null
        {
            return
        }

        var state = CheckState.Unchecked
        if sw.checkBox.isIndeterminate()
        {
            state = .Indeterminate
        }
        else if sw.checkBox.isChecked()
        {
            state = .Checked
        }

        group.switchCheck.setState(state)
        group.switchCheck.invalidate()
        group.line.invalidate()
    }

    // Reports whether the hoisted flag of `group` is off.
    mtd isGroupOff(group: *PropertiesItem)->bool
    {
        let sw = group.groupSwitch
        if not sw
        {
            return false
        }

        return not sw.checkBox.isChecked() and not sw.checkBox.isIndeterminate()
    }

    // Places the header box after the chevron, level with the first line of the name.
    mtd placeGroupSwitch(group: *PropertiesItem)
    {
        if group.switchCheck == null or group.label == null
        {
            return
        }

        let check = group.switchCheck
        let size  = check.position.height
        let label = group.label
        check.position.x = Math.round(label.textPadding.x - .groupSwitchWidth())
        check.position.y = Math.round(.headLineCenterY(group) - label.position.y - size * 0.5)
    }

    // Vertical center of the first line of the name of `item`, in row coordinates.
    mtd headLineCenterY(item: *PropertiesItem)->f32
    {
        let label = item.label
        if label.textVerticalAlignment != .Top
        {
            return label.position.vertCenter()
        }

        let font = label.font().regular
        if not font
        {
            return label.position.vertCenter()
        }

        return label.position.y + label.textPadding.y + font.height * 0.5 + font.opticalOffset()
    }

    // Horizontal center of the chevron of `group`, in row coordinates. Every row of the grid
    // shares the same horizontal origin, so the guide of a group lands at the same place in the
    // rows it runs through.
    mtd groupGuideX(group: *PropertiesItem)->f32
    {
        if .isGridLike()
        {
            return Math.round(.itemIndent(group) + .leftMargin * 0.5)
        }

        return Math.round(.leftMargin + .listIndent(group) + .groupSlot() * 0.5)
    }

    // Refreshes what the groups derive from the visible rows: where each guide stops, and which
    // words fade under a group switched off.
    mtd updateGroups()
    {
        for i in .items.count
        {
            let item = unwrap .items[i]
            item.guideEnd = null
            if not item.flags.has(.Group) or item.numChilds == 0 or not item.line.isVisible()
            {
                continue
            }

            // Its summary follows the values under it.
            item.line.invalidate()

            if not item.flags.has(.Expanded) and not .hasActiveFilter()
            {
                continue
            }

            for j in i + 1 until i + 1 + item.numChilds
            {
                let child = unwrap .items[j]
                if child.line.isVisible()
                {
                    item.guideEnd = child
                }
            }
        }

        for it in .items
        {
            let item = unwrap it
            var off  = false
            var scan = item.parent
            while scan and not off
            {
                off  = .isGroupOff(scan)
                scan = scan.parent
            }

            .fadeItem(item, off)
        }
    }

    // Fades the words of `item`, or brings them back. A category keeps its own faint ink.
    mtd fadeItem(item: *PropertiesItem, fade: bool)
    {
        if item.faded == fade or item.flags.has(.Category | .Section | .Note)
        {
            return
        }

        item.faded = fade
        var words: maybe *Wnd = item.label
        if .kind == .Panel
        {
            if let caption = .panelCaption(item)
            {
                words = caption
            }
            else if item.checkBox != null
            {
                if fade
                {
                    item.checkBox.style.setStyleSheetColors("btnCheck_Text $faintText\nbtnCheck_HotText $faintText\nbtnCheck_CheckedText $faintText")
                }
                else
                {
                    item.checkBox.style.clearStyleSheetColors()
                }

                item.checkBox.invalidate()
                return
            }
        }

        if not words
        {
            return
        }

        if fade
        {
            words.style.setStyleSheetColors("label_Text $faintText")
        }
        else
        {
            words.style.clearStyleSheetColors()
        }

        words.invalidate()
    }

    // Counts the settings a group holds and those changed from their defaults. A setting is a
    // value row of its own: a nested group is not one, nor the parts of a value (the flags of
    // an enumeration, the components of a vector), nor the hoisted switch.
    mtd groupCounts(group: *PropertiesItem)->struct { settings, changed: u32 }
    {
        var result: #returntype
        var index = Swag.U64.Max
        for i in .items.count
        {
            if .items[i] == group
            {
                index = i
                break
            }
        }

        if index == Swag.U64.Max or group.numChilds == 0
        {
            return result
        }

        for i in index + 1 until index + 1 + group.numChilds
        {
            let child = unwrap .items[i]
            if child.data == null or child.flags.has(.Group | .GroupSwitch)
            {
                continue
            }

            let owner = child.parent
            if owner and owner.data != null and not owner.flags.has(.Group)
            {
                continue
            }

            result.settings += 1
            if child.isModified
            {
                result.changed += 1
            }
        }

        return result
    }

    // The words a group header says on the right: Off when switched off, otherwise, folded, how
    // many settings it holds or how many of them changed.
    mtd groupSummary(group: *PropertiesItem)->String
    {
        if .isGroupOff(group)
        {
            return String.from(strings().prop_GroupOff)
        }

        if group.flags.has(.Expanded)
        {
            return {}
        }

        let counts = .groupCounts(group)
        if counts.changed
        {
            return Format.toString(counts.changed == 1 ? strings().prop_GroupChangedOne : strings().prop_GroupChangedMany, counts.changed)
        }

        if counts.settings
        {
            return Format.toString(counts.settings == 1 ? strings().prop_GroupSettingOne : strings().prop_GroupSettingMany, counts.settings)
        }

        return {}
    }

    // Draws the guides of the groups `item` stands in, and that of its own group under its
    // chevron. A guide runs through the row and its margins, and stops at the bottom of the last
    // visible row of its group.
    mtd paintGroupGuides(painter: *Painter, item: *PropertiesItem, wndItem: *Wnd, r: Math.Rectangle)
        where ends painter
    {
        let colors  = .themeColors()
        let metrics = .themeMetrics()
        let color   = Color.lerpRgb(colors.ground, colors.line, .kind == .Condensed ? 0.55 : 0.8)
        let hair    = metrics.separator_HairlineSize

        if item.flags.has(.Group) and item.guideEnd != null and item.label != null
        {
            let x   = .groupGuideX(item)
            let top = Math.round(.headLineCenterY(item) + metrics.chevron_Size * 0.5 + 2)
            let bot = r.bottom() + wndItem.margin.w
            if bot > top
            {
                painter.fillRect(Math.Rectangle{x, top, hair, bot - top}, color)
            }
        }

        var scan = item.parent
        while scan
        {
            if scan.flags.has(.Group) and scan.guideEnd != null
            {
                let x   = .groupGuideX(scan)
                let top = r.y - wndItem.margin.y
                let bot = scan.guideEnd == item ? r.bottom() : r.bottom() + wndItem.margin.w
                painter.fillRect(Math.Rectangle{x, top, hair, bot - top}, color)
            }

            scan = scan.parent
        }
    }

    // Draws the summary of a group header, and in a panel the hairline that follows its name.
    mtd paintGroupHeader(painter: *Painter, item: *PropertiesItem, wndItem: *Wnd)
        where ends painter
    {
        if item.label == null
        {
            return
        }

        // The summary is a caption: the regular face of the row, not the weight of the name.
        let label    = item.label
        let font     = label.font().regular
        let wordFont = wndItem.font().regular
        if not font or not wordFont
        {
            return
        }

        let colors  = .themeColors()
        let metrics = .themeMetrics()
        let summary = .groupSummary(item)
        let centerY = .headLineCenterY(item)
        let top     = Math.round(centerY - wordFont.height * 0.5)
        let right   = wndItem.paddedClientRect().right()
        let nameEnd = label.position.x + label.textPadding.x + Painter.measureString(label.text(), font).width
        let gap     = metrics.dialog_BtnPadding

        var after = nameEnd + gap
        if item.isModified and not item.flags.has(.Expanded) and .revertButtonsVisible
        {
            after += metrics.property_ModifiedMarkSize * 2
        }

        if not summary.isEmpty()
        {
            let width = Painter.measureString(summary, wordFont).width
            var x     = right - width
            if .isGridLike()
            {
                // Where the values of the column begin: a condensed value sits in from its cell.
                x = .columnPosition() - item.line.position.x + .gridMarginColumn * 0.5
                if .kind == .Condensed
                {
                    x += metrics.property_FieldGap
                }
            }
            else if .kind == .Panel
            {
                x = after
            }

            painter.drawString(Math.round(x), top, summary, wordFont, colors.faintText)
            after = x + width + gap
        }

        if .kind == .Panel and .sectionRules
        {
            let y = Math.round(centerY)
            if after < right
            {
                let color = Color.lerpRgb(colors.ground, colors.line, 0.6)
                painter.fillRect(Math.Rectangle{after, y, right - after, metrics.separator_HairlineSize}, color)
            }
        }
    }
}

impl Properties
{
    // Opens or folds `item`, a group or, in grid presentations, any row with descendants.
    //
    // A row that does not fold is left alone. Every gesture that folds a row goes through this
    // method, and [[Gui.Properties.sigExpandedChanged]] follows each change.
    mtd setItemExpanded(item: *PropertiesItem, expanded: bool)
    {
        if not .canCollapse(item) or item.flags.has(.Expanded) == expanded
        {
            return
        }

        if expanded
        {
            item.flags.add(.Expanded)
        }
        else
        {
            item.flags.remove(.Expanded)
        }

        .updateStates()
        .sigExpandedChanged.call(me)
    }

    // Turns the group `item` on or off through the `enabled` flag its header carries.
    //
    // The change is committed like an edit of the flag: undo, validation and the notify
    // interfaces see it. Returns false, changing nothing, when `item` carries no switch or the
    // flag cannot be changed.
    mtd switchGroup(item: *PropertiesItem, on: bool)->bool
    {
        let sw = item.groupSwitch
        if not sw or not .canChangeItem(sw)
        {
            return false
        }

        sw.checkBox.setState(on ? .Checked : .Unchecked)
        .validateBool(sw)
        .syncGroupSwitch(item)
        return true
    }

    // Returns the open state of the groups, one `+path` or `-path` line per group, so that a host
    // can keep it with its own settings.
    //
    // It holds the groups shown and those remembered from earlier rows. Give it back to
    // [[Gui.Properties.setGroupStates]], before or after the rows are built.
    mtd groupStates()->String
    {
        .rememberGroups()
        var lines: Array!{String}
        for key, value in .groupExpansion
        {
            var line = String.from(value ? "+" : "-")
            line.append(key.toString())
            lines.add(line)
        }

        lines.sort()
        var result: String
        for line in lines
        {
            result.append(line.toString())
            result.append("\n")
        }

        return result
    }

    // Restores the open state of the groups that [[Gui.Properties.groupStates]] returned.
    //
    // Groups already shown take their state at once; the others take it when they are built.
    // A line that is not a state is ignored.
    mtd setGroupStates(states: string)
    {
        for line in Tokenize.splitLines(states)
        {
            if line.count < 2 or (line[0] != '+' and line[0] != '-')
            {
                continue
            }

            discard .groupExpansion.add(String.from(Swag.makeString(line.buffer + 1, line.count - 1)), line[0] == '+')
        }

        var changed = false
        for it in .items
        {
            let item = unwrap it
            if not item.flags.has(.Group)
            {
                continue
            }

            if let entry = .groupExpansion.tryFind(.groupKey(item))
            {
                if entry.value != item.flags.has(.Expanded)
                {
                    item.flags.toggle(.Expanded)
                    changed = true
                }
            }
        }

        if changed
        {
            .updateStates()
        }
    }
}
