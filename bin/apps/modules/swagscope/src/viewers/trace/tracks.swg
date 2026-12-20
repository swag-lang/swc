#global internal
#global namespace Viewers.Trace

using Core, Gui, Pixel

struct TrackDisplay
{
    firstRow: u32
    hidden, expanded, selected: bool
}

struct DisplayRow
{
    track, row: u32     // NoIndex identifies a process heading.
    top, units: u32     // Layout units independent of the window scale.
}

impl Timeline
{
    mtd layoutTracks()
    {
        .rows.clear()
        .visibleTracks = 0
        .contentUnits  = 0
        var previousProcess = NoIndex
        for ref track, index in .document.tracks where not .tracks[index].hidden
        {
            let display    = ref .tracks[index]
            let trackIndex = cast(u32, index)
            if track.process != previousProcess
            {
                if not track.group.isEmpty() and track.group != track.label
                {
                    .rows.add({trackIndex, NoIndex, .contentUnits, 2})
                    .contentUnits += 2
                }

                previousProcess = track.process
            }

            .visibleTracks   += 1
            display.firstRow = cast(u32, .rows.count)
            let count = display.expanded ? track.rows.count : 1
            for row in count
            {
                let units = row ? 2_u32 : 4_u32
                .rows.add({trackIndex, cast(u32, row), .contentUnits, units})
                .contentUnits += units
            }
        }

        .clearHover()
        .scrollRows(.rowOffset)
        .invalidate()
    }

    mtd const rowAt(position: f32)->u64
    {
        var low  = 0_u64
        var high = .rows.count
        while low < high
        {
            let middle = low + (high - low) / 2
            let row    = ref .rows[middle]
            if cast(f32, row.top + row.units) <= position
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
    {
        let display  = ref .tracks[location.track]
        let eventRow = .document.event(location).row
        if display.hidden or (eventRow and not display.expanded)
        {
            display.hidden   = false
            display.expanded = display.expanded or eventRow != 0
            .layoutTracks()
        }

        let row    = ref .rows[display.firstRow + eventRow]
        let top    = cast(f32, row.top) * .rowUnit()
        let bottom = top + cast(f32, row.units) * .rowUnit()
        let height = .plot().height
        if top < .rowOffset
        {
            .scrollRows(top)
        }
        else if bottom > .rowOffset + height
        {
            .scrollRows(bottom - height)
        }
    }

    mtd trackAt(position: Math.Point)->u32
    {
        let plot = .plot()
        if position.x >= plot.x or position.y < plot.y or position.y >= plot.bottom()
        {
            return NoIndex
        }

        let index = .rowAt((position.y - plot.y + .rowOffset) / .rowUnit())
        if index < .rows.count and .rows[index].row != NoIndex
        {
            return .rows[index].track
        }

        return NoIndex
    }

    mtd selectTrack(track: u32, modifiers: Input.KeyModifiers)
    {
        if modifiers & .Shift and .trackAnchor != NoIndex
        {
            let first = Math.min(track, .trackAnchor)
            let last  = Math.max(track, .trackAnchor)
            for ref display, index in .tracks where not display.hidden
            {
                let inRange = index >= first and index <= last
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
        case TraceCommands.ShowTracks:
            return .visibleTracks == .tracks.count

        case TraceCommands.HideTracks:
            for ref display in .tracks where display.selected and not display.hidden
            {
                return false
            }

        default:
            let expand = id == TraceCommands.ExpandTracks or id == TraceCommands.ExpandAllTracks
            let all    = id == TraceCommands.ExpandAllTracks or id == TraceCommands.CollapseAllTracks
            for ref display, index in .tracks where not display.hidden and (all or display.selected)
            {
                if .document.tracks[index].rows.count > 1 and display.expanded != expand
                {
                    return false
                }
            }
        }

        return true
    }

    mtd runTrackCommand(id: string)
    {
        switch id
        {
        case TraceCommands.ShowTracks:
            for ref display in .tracks
            {
                display.hidden = false
            }

        case TraceCommands.HideTracks:
            for ref display in .tracks where display.selected
            {
                display.hidden   = true
                display.selected = false
            }

            .trackAnchor = NoIndex
            if .selection.track != NoIndex and .tracks[.selection.track].hidden
            {
                .select({})
            }

        default:
            let expand = id == TraceCommands.ExpandTracks or id == TraceCommands.ExpandAllTracks
            let all    = id == TraceCommands.ExpandAllTracks or id == TraceCommands.CollapseAllTracks
            for ref display, index in .tracks where not display.hidden and (all or display.selected)
            {
                display.expanded = expand and .document.tracks[index].rows.count > 1
            }
        }

        .stopTimer(ref .pickTimer)
        .layoutTracks()
    }

    mtd paintTrackHeader(painter: *Painter, index: u32, left, y, room, height: f32)
    {
        let track    = ref .document.tracks[index]
        let size     = .themeMetrics()
        let colors   = .themeColors()
        let gap      = size.action_Gap
        let dot      = size.corner_Control
        let iconSlot = size.menuPopup_IconSize + gap
        if not .thumbnail and track.rows.count > 1
        {
            let icon = .theme().icon(.tracks[index].expanded ? .ChevronDown : .ChevronRight, size.chevron_Size)
            icon.paint(painter, left + (size.menuPopup_IconSize - icon.sizeX) * 0.5, y + (height - icon.sizeY) * 0.5, colors.softText)
        }

        let dotX   = left + (.thumbnail ? 0 : iconSlot)
        let textX  = dotX + dot + 2 * gap
        let width  = Math.max(0, left + room - textX)
        let detail = track.displayDetail()
        let top    = detail.isEmpty() ? y + (height - .labelFont.height) * 0.5 : y + gap
        painter.fillRoundRect({dotX, top + (.labelFont.height - dot) * 0.5, dot, dot},
                              size.corner_Chip,
                              size.corner_Chip,
                              colors.series[track.palette])
        let label = Painter.elideString(track.label, .headingFont, width)
        painter.drawString(textX, top, label, .headingFont, colors.text)
        if not detail.isEmpty()
        {
            let extra = Painter.elideString(detail, .monoFont, width)
            painter.drawString(textX, top + .labelFont.height, extra, .monoFont, colors.softText)
        }
    }
}
