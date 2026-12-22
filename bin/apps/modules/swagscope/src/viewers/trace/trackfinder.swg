#global internal
#global namespace Viewers.Trace

using Core, Gui, Pixel

struct SavedTrack
{
    sourceKey: u64
    hidden, expanded, pinned: bool
}

struct SavedTrackLayout
{
    filter:    String
    collapsed: Array!{u32}
    tracks:    Array!{SavedTrack}
}

struct TrackLayoutTrack
{
    track, group: u32
    sourceKey:    u64
    label, id:    String
    shown, selected, hidden, expanded, pinned: bool
}

struct TrackLayoutGroup
{
    group, process:  u32
    label, sourceId: String
    collapsed:       bool
}

struct TrackLayoutReport
{
    filter: String
    tracks: Array!{TrackLayoutTrack}
    groups: Array!{TrackLayoutGroup}
}

impl Timeline
{
    mtd readTrackLayout()->TrackLayoutReport
    {
        var result = TrackLayoutReport{filter: .trackFilter}
        for ref display, index in .tracks
        {
            let track = ref .document.tracks[index]
            result.tracks.add({cast(u32, index), display.group, track.sourceKey, track.label, track.id,
                               display.shown, display.selected, display.hidden, display.expanded, display.pinned})
        }

        for ref group, index in .groups
        {
            let track = ref .document.tracks[group.firstTrack]
            result.groups.add({cast(u32, index), track.process, track.group, .document.names[track.process], group.collapsed})
        }

        return result
    }

    mtd captureTrackLayout()->SavedTrackLayout
    {
        var result = SavedTrackLayout{filter: .trackFilter}
        for ref display, index in .tracks where display.hidden or display.expanded or display.pinned
        {
            result.tracks.add({.document.tracks[index].sourceKey, display.hidden, display.expanded, display.pinned})
        }

        for ref group in .groups where group.collapsed
        {
            result.collapsed.add(.document.tracks[group.firstTrack].process)
        }

        return result
    }

    mtd restoreTrackLayout(saved: *const SavedTrackLayout)
    {
        var tracks: HashTable!{u64, SavedTrack}
        for ref entry in saved.tracks
        {
            tracks[entry.sourceKey] = deref entry
        }

        var groups: HashTable!{u32, bool}
        for process in saved.collapsed
        {
            groups[process] = true
        }

        for ref display, index in .tracks
        {
            let savedTrack = tracks.tryFind(.document.tracks[index].sourceKey)?.value orelse SavedTrack{}
            display.hidden   = savedTrack.hidden
            display.expanded = savedTrack.expanded
            display.pinned   = savedTrack.pinned
        }

        for ref group in .groups
        {
            group.collapsed = groups.tryFind(.document.tracks[group.firstTrack].process) != null
        }

        .trackFilter   = saved.filter
        .revealedTrack = NoIndex
        .layoutTracks()
        .sigAnalysisInput.call(me)
    }

    mtd focusTrack(track: u32)
    {
        .selectTrack(track, .None)
        .scrollToTrack(track)
        .setFocus()
    }

    mtd neighboringTrack(previous: bool)->u32
    {
        let current = .trackAnchor != NoIndex and .tracks[.trackAnchor].shown ?
                      .tracks[.trackAnchor].firstRow : NoIndex
        if previous
        {
            let end = current == NoIndex ? .rows.count : current
            for index in reversed(end) where .rows[index].row == 0
            {
                return .rows[index].track
            }
        }
        else
        {
            let start = current == NoIndex ? 0 : current + 1
            for index in start until .rows.count where .rows[index].row == 0
            {
                return .rows[index].track
            }
        }

        return NoIndex
    }
}

impl Panel
{
    mtd toggleTrackFinder()
    {
        if let finder = .trackFinder where finder.isLocallyVisible()
        {
            finder.hide()
            .body!.applyLayout()
            .timeline!.setFocus()
            return
        }

        if not .trackFinder
        {
            let parent = unwrap .body
            let size   = .themeMetrics()
            let finder = Wnd.create!{Wnd}(parent, "scope.trace.trackFinder", {0, 0, 0, size.editBox_Height})
            finder.dockStyle = .Top
            finder.margin.w  = size.action_Gap
            .trackFinder     = finder
            with let close = Viewer.createReadingButton(finder, .WndClose)
            {
                .dockStyle  = .Right
                .toolTip    = texts().ui_CloseTrackFinder
                .sigPressed += func|view = me|(_) { view.sendCommandEvent(TraceCommands.FindTracks) }
            }

            let field = EditBox.create(finder, "", flags: .ClearButton)
            .trackFilterBox = field
            field.dockStyle = .Center
            .translateTrackFinder()
            field.sigTextChanged += func|view = me, field|(_)
            {
                let arg = Format.toString("--query=%", field.text())
                view.sendCommandEvent(TraceCommands.FilterTracks, [arg.toString()])
            }

            field.hookOnEvent = func|view = me|(_, evt)
            {
                switch evt
                {
                case KeyEvent as key where key.kind == .Pressed and key.key == .Escape:
                    view.sendCommandEvent(TraceCommands.FindTracks)
                    key.accepted = true
                    return true

                case KeyEvent as key where key.kind == .Pressed and key.key == .Return:
                    let timeline = unwrap view.timeline
                    for ref row in timeline.rows where row.row == 0
                    {
                        let arg = Format.toString("--track=%", row.track)
                        view.sendCommandEvent(TraceCommands.SelectTrack, [arg.toString()])
                        break
                    }

                    key.accepted = true
                    return true
                }

                return false
            }
        }

        .trackFinder.show()
        .syncTrackFilter()
        .body!.applyLayout()
        .trackFilterBox!.setFocus()
        .trackFilterBox.selectAll()
    }

    mtd syncTrackFilter()
    {
        if let field = .trackFilterBox
        {
            field.setText(.timeline!.trackFilter, notify: false)
        }
    }

    mtd translateTrackFinder()
    {
        if let field = .trackFilterBox
        {
            field.setPlaceholder(texts().ui_FindTracks)
        }
    }
}
