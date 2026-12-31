#global #[Swag.StrictSafety]
#global internal
#global namespace Viewers.Midi

using Core, Gui

private const RollNode = Accessibility.NodeId{.Grid, 0}
private const NoteSnapshotLimit   = 256_u64
private const NoteNavigationLimit = 4096_u64

impl RollView
{
    mtd const noteOnTrack(note: *const Note)->bool => .selectedTrack == Swag.U32.Max or note.track == .selectedTrack

    mtd noteBounds(note: *const Note)->Math.Rectangle
    {
        let height = Math.max(.rowHeight - 2, 1)
        return {.plotLeft() + cast(f32, note.startTick) * .pixelsPerTick,
                .plotTop + cast(f32, cast(s32, .highKey) - note.key) * .rowHeight + 1,
                note.isHit() ? height : Math.max(cast(f32, note.endTick - note.startTick) * .pixelsPerTick, 2), height}
    }

    mtd noteInViewport()->u64
    {
        let viewport = .noteViewport()
        let first    = .firstNoteReaching(.plotLeft(), viewport.x, Math.max(.rowHeight - 2, 1))
        let end      = Math.min(first + NoteNavigationLimit, .document.notes.count)
        for index in first until end
        {
            let note   = ref .document.notes[index]
            let bounds = .noteBounds(note)
            if bounds.x >= viewport.right()
            {
                break
            }

            if .noteOnTrack(note) and not Math.Rectangle.intersect(viewport, bounds).isEmpty()
            {
                return index
            }
        }

        return Swag.U64.Max
    }

    mtd noteAtPosition(position: Math.Point)->u64
    {
        let viewport = .noteViewport()
        if not viewport.contains(position)
        {
            return Swag.U64.Max
        }

        let first = .firstNoteReaching(.plotLeft(), position.x, Math.max(.rowHeight - 2, 1))
        let end   = Math.min(first + NoteNavigationLimit, .document.notes.count)
        var found = Swag.U64.Max
        for index in first until end
        {
            let note   = ref .document.notes[index]
            let bounds = .noteBounds(note)
            if bounds.x > position.x
            {
                break
            }

            if .noteOnTrack(note) and bounds.contains(position)
            {
                found = index
            }
        }

        return found
    }

    mtd selectNote(index: u64, reveal = true)->bool
    {
        if index >= .document.notes.count or not .noteOnTrack(ref .document.notes[index])
        {
            return false
        }

        .selectedNote = index
        if reveal
        {
            let bounds   = .noteBounds(ref .document.notes[index])
            let viewport = .noteViewport()
            let dx       = bounds.x - Math.clamp(bounds.x, viewport.x, Math.max(viewport.x, viewport.right() - 2))
            let dy       = bounds.y - Math.clamp(bounds.y, viewport.y, Math.max(viewport.y, viewport.bottom() - bounds.height))
            .scroll.setScrollPos(.scrollPos.x + dx, .scrollPos.y + dy)
        }

        .invalidate()
        return true
    }

    mtd selectTimeNeighbour(direction: s64)
    {
        var at = cast(s64, .selectedNote) + direction
        for _ in NoteNavigationLimit where at >= 0 and cast(u64, at) < .document.notes.count
        {
            if .selectNote(cast(u64, at))
            {
                return
            }

            at += direction
        }
    }

    // Within the visible time interval, prefer the nearest pitch in that direction and then
    // the closest onset. A repeated pitch is still independently reachable in note order.
    mtd selectPitchNeighbour(direction: s32)
    {
        let selected = ref .document.notes[.selectedNote]
        let viewport = .noteViewport()
        let first    = .firstNoteReaching(.plotLeft(), viewport.x, Math.max(.rowHeight - 2, 1))
        let end      = Math.min(first + NoteNavigationLimit, .document.notes.count)
        var closest  = Swag.U64.Max
        var pitch    = Swag.S32.Max
        var time     = Swag.U64.Max
        for index in first until end
        {
            let note   = ref .document.notes[index]
            let bounds = .noteBounds(note)
            if bounds.x >= viewport.right()
            {
                break
            }

            let distance = (cast(s32, note.key) - selected.key) * direction
            if distance <= 0 or
               distance > pitch or
               bounds.right() <= viewport.x or
               not .noteOnTrack(note)
            {
                continue
            }

            let onset = Math.max(note.startTick, selected.startTick) - Math.min(note.startTick, selected.startTick)
            if distance < pitch or onset < time
            {
                closest = index
                pitch   = distance
                time    = onset
            }
        }

        discard .selectNote(closest)
    }
}

private impl RollView
{
    mtd noteViewport()->Math.Rectangle
    {
        let client = .clientRect()
        let left   = .plotLeft()
        return {.scrollPos.x + left, .scrollPos.y + .plotTop,
                Math.max(client.width - left, 0), Math.max(client.height - .plotTop, 0)}
    }

    mtd accessibleNote(index: u64, bounds: Math.Rectangle)->Accessibility.Node
    {
        let note      = ref .document.notes[index]
        let drum      = note.isHit() ? percussionName(note.key) : ""
        let track     = .document.tracks[note.track].name.toString()
        let trackName = track.count ? String.from(track) : Format.toString(texts().ui_TrackName, note.track + 1)
        var result    = Accessibility.Node{id: {.Cell, index}, parent: RollNode, name: drum.count ? String.from(drum) : .pitchLabel(note.key),
                                           value: Format.toString(texts().ui_NoteDetails,
                                                                  trackName,
                                                                  note.startTick,
                                                                  note.isHit() ? 0 : note.endTick - note.startTick,
                                                                  note.velocity)}
        if bounds.isEmpty()
        {
            result.state |= .Offscreen
        }
        else
        {
            result.bounds = .localToSurface({bounds.x - .scrollPos.x, bounds.y - .scrollPos.y, bounds.width, bounds.height})
        }

        if index == .selectedNote
        {
            result.state |= .Selected
            if .hasFocus()
            {
                result.state |= .Focused
            }
        }

        if .isEnabled()
        {
            result.actions = .Focus
        }

        return result
    }
}

impl Accessibility.ISource for RollView
{
    mtd impl snapshot()->Array!{Accessibility.Node}
    {
        var result: #returntype
        if .showsTrackLanes()
        {
            return result
        }

        var root = Accessibility.Node{id: RollNode, parent: RollNode, name: texts().ui_ByPitch,
                                      value: .summaryText(), bounds: .localToSurface(.clientRect())}
        if .isEnabled()
        {
            root.actions = .Focus
        }

        if .hasFocus() and .selectedNote == Swag.U64.Max
        {
            root.state |= .Focused
        }

        result.add(#move root)
        let viewport = .noteViewport()
        let first    = .firstNoteReaching(.plotLeft(), viewport.x, Math.max(.rowHeight - 2, 1))
        let end      = Math.min(first + NoteNavigationLimit, .document.notes.count)
        var included = false
        for index in first until end where result.count <= NoteSnapshotLimit
        {
            let note   = ref .document.notes[index]
            let bounds = .noteBounds(note)
            if bounds.x >= viewport.right()
            {
                break
            }

            let clipped = Math.Rectangle.intersect(viewport, bounds)
            if .noteOnTrack(note) and not clipped.isEmpty()
            {
                result.add(.accessibleNote(index, clipped))
                included = included or index == .selectedNote
            }
        }

        if .selectedNote < .document.notes.count and .hasFocus() and not included
        {
            result.add(.accessibleNote(.selectedNote, Math.Rectangle.intersect(viewport, .noteBounds(ref .document.notes[.selectedNote]))))
        }

        return result
    }

    mtd impl perform(id: Accessibility.NodeId, action: Accessibility.Action)->bool
    {
        if .isPendingDestroy or
           not .isVisible() or
           not .isEnabled() or
           .showsTrackLanes() or
           action != .Focus
        {
            return false
        }

        if id != RollNode and (id.role != .Cell or not .selectNote(id.address))
        {
            return false
        }

        .setFocus()
        return .hasFocus()
    }
}
