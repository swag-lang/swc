#global internal
#global namespace Viewers.Trace

using Core, Gui, Pixel

struct TrackDisplay
{
    firstRow: u32 = NoIndex
    group:    u32
    hidden, expanded, selected, pinned, shown, matchesFilter: bool
}

struct DisplayRow
{
    track, row:  u32     // NoIndex identifies a process heading.
    top, height: f32     // Logical pixels from the top of the track list.
}

struct TrackGroup
{
    firstTrack, endTrack: u32
    collapsed: bool
}

impl Timeline
{
    mtd indexTrackGroups()
        where ends .groups
    {
        var previousProcess = NoIndex
        for ref track, index in .document.tracks
        {
            if track.process != previousProcess
            {
                .groups.add({cast(u32, index), cast(u32, index), false})
                previousProcess = track.process
            }

            .groups.backPtr().endTrack += 1
            .tracks[index].group       = cast(u32, .groups.count - 1)
            .tracks[index].expanded    = track.role == .Counter and not .thumbnail
        }
    }

    mtd layoutTracks()
    {
        .rows.clear()
        .visibleTracks = 0
        .contentHeight = 0

        let size         = .themeMetrics()
        let groupHeight  = Math.ceil(2 * size.inspector_RowGap)
        let eventPitch   = .eventHeight() + .eventGap()
        let labelHeight  = Math.ceil(.headingFont.height + .monoFont.height + TraceSpacing)
        let headerHeight = Math.max(size.control_InspectorHeight, Math.max(eventPitch, labelHeight))
        let filter       = .trackFilter.toString()
        for ref display, index in .tracks
        {
            display.firstRow = NoIndex
            let track = ref .document.tracks[index]
            display.matchesFilter = not filter.count or
                                    Utf8.indexOf(track.label, filter, comparisonType: .UnicodeNoCase) != Swag.U64.Max or
                                    Utf8.indexOf(track.group, filter, comparisonType: .UnicodeNoCase) != Swag.U64.Max or
                                    Utf8.indexOf(track.id, filter, comparisonType: .UnicodeNoCase) != Swag.U64.Max or
                                    Utf8.indexOf(.document.names[track.process], filter, comparisonType: .UnicodeNoCase) != Swag.U64.Max
            display.shown = not display.hidden and
                            (display.matchesFilter or index == .revealedTrack) and
                            (display.pinned or
                             not .groups[display.group].collapsed or
                             index == .revealedTrack)
            if display.shown and display.pinned
            {
                .appendTrackRows(cast(u32, index), headerHeight, eventPitch)
            }
        }

        .pinnedRowCount = .rows.count
        .pinnedHeight   = .contentHeight
        for ref group in .groups
        {
            var heading = false
            for index in group.firstTrack until group.endTrack
            {
                let display = ref .tracks[index]
                if display.pinned or display.hidden
                {
                    continue
                }

                if not heading and (display.shown or (group.collapsed and display.matchesFilter))
                {
                    if .groupHasHeading(group)
                    {
                        .rows.add({index, NoIndex, .contentHeight, groupHeight})
                        .contentHeight += groupHeight
                    }

                    heading = true
                }

                if display.shown
                {
                    .appendTrackRows(index, headerHeight, eventPitch)
                }
            }
        }

        .clearHover()
        .scrollRows(.rowOffset)
        .scrollRows(.pinnedOffset, pinned: true)
        .invalidate()
    }

    private mtd appendTrackRows(index: u32, headerHeight, eventPitch: f32)
    {
        let display = ref .tracks[index]
        display.firstRow = cast(u32, .rows.count)
        .visibleTracks   += 1
        let track       = ref .document.tracks[index]
        let count       = display.expanded ? track.rows.count : 1
        let tallerChart = track.role == .Counter and display.expanded and not .thumbnail
        let firstHeight = tallerChart ? headerHeight + 2 * eventPitch : headerHeight
        for row in count
        {
            let height = row ? eventPitch : firstHeight
            .rows.add({index, cast(u32, row), .contentHeight, height})
            .contentHeight += height
        }
    }

    mtd rowsArea(plot: Math.Rectangle, pinned: bool)->Math.Rectangle
    {
        let height = Math.min(.pinnedHeight, plot.height * (.pinnedRowCount < .rows.count ? 0.6 : 1))
        if pinned
        {
            return {plot.x, plot.y, plot.width, height}
        }

        return {plot.x, plot.y + height, plot.width, plot.height - height}
    }

    mtd visibleRowAt(plot: Math.Rectangle, y: f32)->u64
    {
        if y < plot.y or y >= plot.bottom()
        {
            return .rows.count
        }

        let fixed  = .rowsArea(plot, true)
        let pinned = y < fixed.bottom()
        let local  = pinned ? y - plot.y + .pinnedOffset : y - fixed.bottom() + .pinnedHeight + .rowOffset
        let index  = .rowAt(local)
        return pinned and index >= .pinnedRowCount ? .rows.count : index
    }

    mtd rowTop(plot: Math.Rectangle, index: u64)->f32
    {
        let row = ref .rows[index]
        return index < .pinnedRowCount ? plot.y + row.top - .pinnedOffset :
               .rowsArea(plot, false).y + row.top - .pinnedHeight - .rowOffset
    }

    mtd visibleRows(plot: Math.Rectangle, pinned: bool)->{first, end: u64}
    {
        let area   = .rowsArea(plot, pinned)
        let offset = pinned ? .pinnedOffset : .pinnedHeight + .rowOffset
        let limit  = pinned ? .pinnedRowCount : .rows.count
        return {Math.min(limit, .rowAt(offset)), Math.min(limit, .rowAt(offset + area.height) + 1)}
    }

    mtd const rowAt(position: f32)->u64
    {
        var low  = 0_u64
        var high = .rows.count
        while low < high
        {
            let middle = low + (high - low) / 2
            let row    = ref .rows[middle]
            if row.top + row.height <= position
            {
                low = middle + 1
            }
            else
            {
                high = middle
            }
        }

        return low
    }

    mtd revealTrack(location: Location)
        where ends any Application.toolTip
    {
        let display  = ref .tracks[location.track]
        let eventRow = .document.event(location).row
        let wasShown = display.shown
        if not display.shown or (eventRow and not display.expanded)
        {
            display.hidden   = false
            display.expanded = display.expanded or eventRow != 0
            .revealedTrack   = location.track
            .layoutTracks()
        }

        .scrollToTrack(location.track, eventRow)
        if not wasShown
        {
            .sigAnalysisInput.call(me)
        }
    }

    mtd scrollToTrack(track: u32, eventRow = 0_u32)
        where ends any Application.toolTip
    {
        let display = ref .tracks[track]
        if not display.shown
        {
            return
        }

        let index  = display.firstRow + eventRow
        let plot   = .plot()
        let area   = .rowsArea(plot, display.pinned)
        let top    = .rowTop(plot, index)
        let bottom = top + .rows[index].height
        let offset = display.pinned ? .pinnedOffset : .rowOffset
        if top < area.y
        {
            .scrollRows(offset + top - area.y, pinned: display.pinned)
        }
        else if bottom > area.bottom()
        {
            .scrollRows(offset + bottom - area.bottom(), pinned: display.pinned)
        }
    }

    mtd trackAt(position: Math.Point)->u32
    {
        let plot = .plot()
        if position.x >= plot.x
        {
            return NoIndex
        }

        let index = .visibleRowAt(plot, position.y)
        if index < .rows.count and .rows[index].row != NoIndex
        {
            return .rows[index].track
        }

        return NoIndex
    }

    mtd const groupHasHeading(group: *const TrackGroup)->bool
    {
        let first = ref .document.tracks[group.firstTrack]
        return not first.group.isEmpty() and (first.group != first.label or group.endTrack - group.firstTrack > 1)
    }

    mtd setGroupCollapsed(group: u32, collapsed: bool)
    {
        if .groups[group].collapsed != collapsed
        {
            .groups[group].collapsed = collapsed
            .revealedTrack = NoIndex
            .layoutTracks()
            .sigAnalysisInput.call(me)
        }
    }

    mtd setTrackFilter(query: string)
    {
        if .trackFilter != query
        {
            .trackFilter   = query
            .revealedTrack = NoIndex
            .layoutTracks()
            .sigAnalysisInput.call(me)
        }
    }

    mtd selectTrack(track: u32, modifiers: Input.KeyModifiers)
    {
        if modifiers & .Shift and .trackAnchor != NoIndex and .tracks[.trackAnchor].shown
        {
            let first = Math.min(.tracks[track].firstRow, .tracks[.trackAnchor].firstRow)
            let last  = Math.max(.tracks[track].firstRow, .tracks[.trackAnchor].firstRow)
            for ref display in .tracks where display.shown
            {
                let inRange = display.firstRow >= first and display.firstRow <= last
                display.selected = inRange or (modifiers & .Control and display.selected)
            }
        }
        else
        {
            if not (modifiers & .Control)
            {
                for ref display in .tracks
                {
                    display.selected = false
                }
            }

            .tracks[track].selected = not .tracks[track].selected
            .trackAnchor = track
        }

        .invalidate()
        .sigAnalysisInput.call(me)
    }

    mtd openTrackMenu(position, surfacePosition: Math.Point)->bool
    {
        if not .document.count or position.x >= .plot().x
        {
            return false
        }

        let track = .trackAt(position)
        if track != NoIndex and not .tracks[track].selected
        {
            .selectTrack(track, .None)
        }

        .clearHover()
        let menu = MenuCtrl.createPopup(me, owner: me)
        for id in TrackCommands
        {
            let info = commandInfo(id)
            menu.addItem(info.title, id, .theme().icon(info.glyph), disabled: .trackCommandDisabled(id))
        }

        discard menu.doModal(surfacePosition, autoDestroy: true)
        return true
    }

    mtd trackCommandDisabled(id: string)->bool
    {
        switch id
        {
        case TraceCommands.FindTracks:
            return false

        case TraceCommands.ShowTracks:
            for ref display in .tracks where display.hidden
            {
                return false
            }

        case TraceCommands.HideTracks:
            for ref display in .tracks where display.selected and display.shown
            {
                return false
            }

        case TraceCommands.PinTracks, TraceCommands.UnpinTracks:
            let pinned = id == TraceCommands.PinTracks
            for ref display in .tracks where display.shown and display.selected and display.pinned != pinned
            {
                return false
            }

        default:
            let expand = id == TraceCommands.ExpandTracks or id == TraceCommands.ExpandAllTracks
            let all    = id == TraceCommands.ExpandAllTracks or id == TraceCommands.CollapseAllTracks
            for ref display, index in .tracks where display.shown and (all or display.selected)
            {
                if .trackCanExpand(index) and display.expanded != expand
                {
                    return false
                }
            }
        }

        return true
    }

    mtd runTrackCommand(id: string)
        where ends any Application
        where ends any Timer
    {
        switch id
        {
        case TraceCommands.ShowTracks:
            for ref display in .tracks
            {
                display.hidden = false
            }

        case TraceCommands.HideTracks:
            for ref display in .tracks where display.selected and display.shown
            {
                display.hidden   = true
                display.selected = false
            }

            .trackAnchor = NoIndex
            if .selection.track != NoIndex and .tracks[.selection.track].hidden
            {
                .select({})
            }

        case TraceCommands.PinTracks, TraceCommands.UnpinTracks:
            let pinned = id == TraceCommands.PinTracks
            for ref display in .tracks where display.shown and display.selected
            {
                display.pinned = pinned
            }

        default:
            let expand = id == TraceCommands.ExpandTracks or id == TraceCommands.ExpandAllTracks
            let all    = id == TraceCommands.ExpandAllTracks or id == TraceCommands.CollapseAllTracks
            for ref display, index in .tracks where display.shown and (all or display.selected)
            {
                display.expanded = expand and .trackCanExpand(index)
            }
        }

        .stopTimer(ref .pickTimer)
        .layoutTracks()
        if id == TraceCommands.HideTracks or
           id == TraceCommands.ShowTracks or
           id == TraceCommands.PinTracks or
           id == TraceCommands.UnpinTracks
        {
            .sigAnalysisInput.call(me)
        }
    }

    private mtd trackCanExpand(index: u64)->bool
    {
        let track = ref .document.tracks[index]
        return track.role == .Counter or track.rows.count > 1
    }

    mtd trackDisclosure(index: u32, y, height: f32)->Math.Rectangle
    {
        if .thumbnail or not .trackCanExpand(index)
        {
            return {}
        }

        let size = .themeMetrics()
        let left = .clientRect().x + size.inspector_LabelGap
        return {left, y, size.menuPopup_IconSize + TraceSpacing, height}
    }

    mtd paintTrackHeader(painter: *Painter, index: u32, left, y, room, height: f32)
    {
        let track      = ref .document.tracks[index]
        let size       = .themeMetrics()
        let colors     = .themeColors()
        let gap        = TraceSpacing
        let dot        = size.corner_Control
        let iconSlot   = size.menuPopup_IconSize + gap
        let detail     = track.displayDetail()
        let textHeight = .headingFont.height + (detail.isEmpty() ? 0 : .monoFont.height)
        let top        = Math.round(y + (height - textHeight) * 0.5)
        let center     = top + .headingFont.height * 0.5
        let disclosure = .trackDisclosure(index, y, height)
        if not disclosure.isEmpty()
        {
            let icon = .theme().icon(.tracks[index].expanded ? .ChevronDown : .ChevronRight, size.chevron_Size)
            icon.paint(painter,
                       Math.round(disclosure.x + (size.menuPopup_IconSize - icon.sizeX) * 0.5),
                       Math.round(center - icon.sizeY * 0.5),
                       colors.softText)
        }

        let dotX     = left + (.thumbnail ? 0 : iconSlot)
        let pinned   = .tracks[index].pinned
        let markSlot = .thumbnail ? dot : size.chevron_Size
        let markX    = dotX + (markSlot - dot) * 0.5
        let textX    = dotX + markSlot + 2 * gap
        let width    = Math.max(0, left + room - textX)
        if pinned or (track.role == .Counter and not .thumbnail)
        {
            let icon = .theme().icon(pinned ? .PlacePin : .Histogram, size.menuPopup_IconSize)
            let x    = Math.round(dotX + (markSlot - icon.sizeX) * 0.5)
            icon.paint(painter, x, Math.round(center - icon.sizeY * 0.5), colors.series[track.palette])
        }
        else
        {
            painter.fillRoundRect({markX, center - dot * 0.5, dot, dot},
                                  size.corner_Chip,
                                  size.corner_Chip,
                                  colors.series[track.palette])
        }

        let label = Painter.elideString(track.label, .headingFont, width)
        painter.drawString(textX, top, label, .headingFont, colors.text)
        if not detail.isEmpty()
        {
            let extra = Painter.elideString(detail, .monoFont, width)
            painter.drawString(textX, top + .headingFont.height, extra, .monoFont, colors.softText)
        }
    }
}
