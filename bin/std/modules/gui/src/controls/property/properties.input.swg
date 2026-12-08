#global #[Swag.Proven(.BoundCheck)]
#global public

using Core, Pixel

// Input handling for the property control: hit-testing, the container-level child-event hook
// (mouse wheel routing, column resize, hover/tooltip, keyboard-nav interception), and the
// per-row event handler that opens the context menu and drives the row background paint.
// Keyboard navigation/edition itself lives in properties.keyboard.swg; the context menu in
// properties.menu.swg; the row painting in properties.paint.swg.
internal impl Properties
{
    // True when the event target belongs to the row area (the edView or anything inside
    // it). The scroll bars are drawn by the scroll window itself, so a click or hover on
    // them targets the scrollWnd and is excluded — scrolling never selects or hot-tracks
    // a row through the bar.
    mtd isOverRows(target: maybe *Wnd)->bool
    {
        if not target or .edView == null
        {
            return false
        }

        let view = cast(*Wnd, .edView)
        return target == view or view.isAncestorOf(target)
    }

    mtd hitTest(ptLoc: Math.Point)->maybe *PropertiesItem
    {
        let pt = ptLoc + .scrollWnd.scrollPosition()
        for itemIt in .items
        {
            let item = unwrap itemIt
            if not item.line.isVisible()
            {
                continue
            }

            if item.line.position.contains(pt)
            {
                return item
            }
        }

        return null
    }

    func onHookChildEvent(wnd: *Wnd, evt: IEvent)->bool
    {
        let prop = assume cast (*Properties, wnd)
        if prop.editPopup
        {
            // While an editor popup (e.g. the color picker) is open the popup is anchored
            // to a fixed surface position, so the list must not scroll out from under it.
            // Swallow only wheel events aimed at the grid; let everything else through so
            // the popup can still close on an outside click and the trigger button's hover
            // state can clear normally. Wheel events inside the popup are left alone so it
            // can scroll its own content.
            if evt is MouseEvent as mouseEvt where mouseEvt.kind == .Wheel
            {
                let target = mouseEvt.target
                if not (target and (target == prop.editPopup or prop.editPopup.isAncestorOf(target)))
                {
                    return true
                }
            }

            return false
        }

        // Mouse wheel anywhere over the list scrolls it, even when the cursor is over an
        // editor (combobox/editbox/slider): those pass the wheel on, but their inner widgets
        // would otherwise swallow the bubble before it reaches the scroll view.
        if evt is MouseEvent as mouseEvt where mouseEvt.kind == .Wheel
        {
            if mouseEvt.target and prop.edView.isAncestorOf(mouseEvt.target)
            {
                let sp = prop.scrollWnd.scrollPosition()
                prop.scrollWnd.setScrollPos(sp.x, sp.y - mouseEvt.delta.y * prop.scrollWnd.verticalScrollStep)
                return true
            }
        }

        switch evt
        {
        case FocusEvent as focusEvt where focusEvt.kind == .CanGain:
            if prop.cursorSet
            {
                focusEvt.canChangeFocus = false
            }

        // While a row editor has the focus, intercept the navigation/mode keys
        // before the editor sees them so the grid is always keyboard-drivable.
        case KeyEvent as keyEvt where keyEvt.kind == .Pressed:
            if prop.editKeyEvent(keyEvt)
            {
                return true
            }

        case MouseEvent as mouseEvt where mouseEvt.kind == .Pressed:

            // A press outside the row area (on the scroll bar, typically) must not touch the
            // selection: scrolling and selecting are separate gestures.
            if not prop.isOverRows(mouseEvt.target)
            {
                break
            }

            let pt = prop.surfaceToLocal(mouseEvt.surfacePos)

            prop.selItem = prop.hitTest(pt)
            wnd.invalidate()

            if mouseEvt.button != .Left
            {
                break
            }

            // On column bar
            if prop.cursorSet
            {
                prop.resizingColumn = true
                return true
            }

            // Toggle/Expand
            if prop.isGridLike() and
               prop.selItem and
               prop.selItem.numChilds and
               pt.x < cast(f32, prop.leftMargin) + prop.itemIndent(prop.selItem)
            {
                prop.selItem.flags.toggle(.Expanded)
                prop.updateStates()
            }

            // Clicking a row (but not its editor) puts the keyboard focus on the
            // grid in navigation mode, so the arrows work right after a click. A miss
            // (the gap between two rows) must not select-and-reveal the first row —
            // that would jump the scroll back to the top.
            if not prop.isEditorWnd(mouseEvt.target)
            {
                prop.focusNavigation(fallbackToFirst: false)
            }

        case MouseEvent as mouseEvt where mouseEvt.kind == .DoubleClick and mouseEvt.button == .Left:
            if not prop.isOverRows(mouseEvt.target)
            {
                break
            }

            // Toggle/Expand
            if prop.isGridLike() and
               prop.selItem and
               prop.selItem.numChilds
            {
                prop.selItem.flags.toggle(.Expanded)
                prop.updateStates()
            }
            // Toggle checkbox
            else if prop.selItem and prop.selItem.checkBox != null
            {
                prop.selItem.checkBox.toggle()
            }

        case MouseEvent as mouseEvt where mouseEvt.kind == .Released:
            prop.resizingColumn = false

        case MouseEvent as mouseEvt where mouseEvt.kind == .Leave:
            if prop.hotItem and prop.isGridLike()
            {
                ToolTip.hide(prop.hotItem.line)
            }

            prop.hotItem = null

        case MouseEvent as mouseEvt where (mouseEvt.kind == .Move or mouseEvt.kind == .SetCursor):
            var pt = prop.surfaceToLocal(mouseEvt.surfacePos)

            // Resize of the grid column
            if prop.resizingColumn
            {
                prop.setNameColumnWidth(cast(s32, (pt.x - prop.gridMarginColumn * 0.5)))
                return true
            }

            // Hot item. The scroll bar area is not part of the rows: hovering it must not
            // keep (or make) a row hot under the bar.
            let hit = prop.isOverRows(mouseEvt.target) ? prop.hitTest(pt) : null
            if hit != prop.hotItem
            {
                // Leaving a row: drop its tooltip so it does not linger over the next row.
                if prop.hotItem
                {
                    ToolTip.hide(prop.hotItem.line)
                }

                prop.hotItem = hit

                // A notice marked in the margin says its words over the whole row.
                if hit and prop.marksInMargin(hit)
                {
                    ToolTip.show(hit.line, mouseEvt.surfacePos, hit.validationMsg)
                }
                else if hit and hit.label != null and prop.isGridLike()
                {
                    pt = hit.label.surfaceToLocal(mouseEvt.surfacePos)
                    if hit.label.clientRect().contains(pt)
                    {
                        ToolTip.show(hit.line, mouseEvt.surfacePos, hit.description)
                    }
                }

                wnd.invalidate()
            }

            // On the column size bar
            if prop.isGridLike()
            {
                let x = prop.columnPosition()
                if pt.x >= x - 3 and pt.x <= x + 3 and hit and not hit.flags.has(.NoSeparator)
                {
                    prop.app().setFrameCursor(Cursor.from(.ResizeHorizontal))
                    prop.cursorSet = true
                    prop.invalidate()
                }
                else if prop.cursorSet
                {
                    prop.cursorSet = false
                    prop.invalidate()
                }
            }
        }

        return false
    }

    mtd onItemEvent(item: *PropertiesItem, wndItem: *Wnd, evt: IEvent)->bool
    {
        if wndItem.children.isEmpty()
        {
            return false
        }

        switch evt
        {
        case MouseEvent as mouseEvt where mouseEvt.kind == .Pressed and mouseEvt.button == .Right:
            .popupMenu(item, mouseEvt.surfacePos)
            return true

        case NotifyEvent as ntfyEvt where ntfyEvt.kind == .ChildFocusChanged:
            wndItem.invalidate()
            return true

        case PaintEvent as paintEvt where paintEvt.kind == .Before:
            .paintBackItem(paintEvt.paintContext.painter, item, wndItem)
        }

        return false
    }
}
