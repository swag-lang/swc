#global #[Swag.Proven(.BoundCheck)]
using Core, Pixel

// Keyboard navigation and edition for the property grid.
//
// Two modes share the same keyboard focus model:
//
//  - Navigation mode: the edView (PropertiesView) holds the focus and a row is
//    highlighted (selItem). Up/Down/Home/End/PageUp/PageDown move the highlight
//    over the navigable rows; Enter/F2 (or Space/Right) start editing the row;
//    Space toggles a bool; Left/Right collapse/expand a grid group.
//
//  - Edition mode: the row's editor (editbox/slider/combo) holds the focus and
//    handles its own keys (caret, Left/Right value steps, typing, ...). The
//    grid intercepts a few keys *before* the editor sees them so navigation is
//    always possible while editing: Up/Down commit and move to the next/previous
//    row (back to navigation), Enter commits and Escape cancels the pending text edit,
//    Tab/Shift+Tab commit and start editing the next/previous editable row.
//
// The interception is done in Properties.onHookChildEvent (which the framework
// calls for every descendant event, before the editor processes it), so the
// editors need no special cooperation beyond responding to their own keys.

public impl Properties
{
    // Gives the keyboard focus to the grid in navigation mode.
    //
    // When no row is selected yet and `fallbackToFirst` is true, the first navigable row is selected.
    mtd focusNavigation(fallbackToFirst = true)
    {
        if .edView == null
        {
            return
        }

        // Keep the current selection (e.g. the row just clicked, even when it is a
        // header/value row); only fall back to the first row when nothing is set.
        // A mouse click on empty space opts out (fallbackToFirst false): selecting the
        // first row would ensure-visible it and yank the scroll back to the top.
        if not .selItem and fallbackToFirst
        {
            .setSelItem(.firstNavigable(forward: true))
        }

        .edView.setFocus()
        .invalidate()
    }
}

internal impl Properties
{
    // Navigation-mode key handling, driven by PropertiesView.onKeyEvent (the
    // edView owns the focus while navigating).
    mtd navKeyEvent(evt: *KeyEvent)
    {
        evt.accepted = false
        if evt.kind != .Pressed
        {
            return
        }

        // Undo/redo shortcuts, available in navigation mode (an editor with the focus keeps
        // its own Ctrl+Z for in-place text editing). Ctrl+Y and Ctrl+Shift+Z both redo.
        if evt.modifiers.has(.Control)
        {
            let shift = evt.modifiers.has(.Shift)
            switch evt.key
            {
            case .Z:
                if shift
                {
                    .redo()
                }
                else
                {
                    .undo()
                }

                evt.accepted = true
                return

            case .Y:
                .redo()
                evt.accepted = true
                return

            default:
                break
            }
        }

        // An open combo drop-down is driven here (the grid keeps the focus), so the
        // arrows move the popup selection instead of the grid rows or the page.
        if .selItem and .selItem.comboBox != null and .selItem.comboBox.popup
        {
            let popup = .selItem.comboBox.popup
            switch evt.key
            {
            case .Up:             popup.moveHighlight(-1)
            case .Down:           popup.moveHighlight(1)
            case .Home:           popup.highlightFirst()
            case .End:            popup.highlightLast()
            case .Return, .Space: popup.commitHighlighted()
            case .Escape:         popup.cancel()
            default:              return
            }

            evt.accepted = true
            return
        }

        if not .selItem or not .isNavigable(.selItem)
        {
            .setSelItem(.firstNavigable(forward: true))
        }

        switch evt.key
        {
        case .Up:
            .moveSel(-1)

        case .Down:
            .moveSel(1)

        case .Home:
            .setSelItem(.firstNavigable(forward: true))

        case .End:
            .setSelItem(.firstNavigable(forward: false))

        case .PageUp:
            .pageMove(-1)

        case .PageDown:
            .pageMove(1)

        case .Return, .F2:
            .activateSel()

        case .Space:
            if .selItem and (.selItem.checkBox != null)
            {
                .selItem.checkBox.toggle()
            }
            else
            {
                .activateSel()
            }

        case .Right:

            // A slider steps right away (and stays focused for further steps), so
            // the very first press already changes the value.
            if .selItem and (.selItem.sliderBox != null)
            {
                .selItem.sliderBox.slider.setFocus()
                .selItem.sliderBox.slider.stepBy(1)
            }
            else if .isGridLike() and
                    .selItem and
                    .selItem.numChilds > 0 and
                    not .selItem.flags.has(.Expanded)
            {
                .selItem.flags.add(.Expanded)
                .updateStates()
            }
            else
            {
                .activateSel()
            }

        case .Left:
            if .selItem and (.selItem.sliderBox != null)
            {
                .selItem.sliderBox.slider.setFocus()
                .selItem.sliderBox.slider.stepBy(-1)
            }
            else if .isGridLike() and .selItem and .selItem.numChilds > 0 and .selItem.flags.has(.Expanded)
            {
                .selItem.flags.remove(.Expanded)
                .updateStates()
            }

        default:
            return
        }

        evt.accepted = true
    }

    // Edition-mode key interception, called from onHookChildEvent before the
    // focused editor processes the key. Returns true when the key is consumed.
    mtd editKeyEvent(evt: *KeyEvent)->bool
    {
        if not .isEditing()
        {
            return false
        }

        let shift = evt.modifiers.has(.Shift)
        let alt   = evt.modifiers.has(.Alt)

        switch evt.key
        {
        // Alt+Up/Down are left to the editor (e.g. Alt+Down opens a combo popup).
        case .Up where not alt:
            .commitEdit()
            .moveSel(-1)
            return true

        case .Down where not alt:
            .commitEdit()
            .moveSel(1)
            return true

        case .Return:
            .commitEdit()
            return true

        case .Escape:
            if .focusedWindow() is EditBox as editor
            {
                editor.cancelEdit(.edView)
            }
            else
            {
                .commitEdit()
            }

            return true

        case .Tab where evt.modifiers == .None or evt.modifiers == .Shift:
            .edView.app().setFocusVisible(true)
            .commitEdit()
            .moveSel(shift ? -1 : 1)
            .activateSel()
            return true

        default:
            break
        }

        return false
    }

    // True when 'w' is an interactive value editor (by widget type). This covers the
    // built-in editors as well as the inner editboxes/combos/sliders used by custom
    // editors (color hex field, vector x/y/z, ...), but not labels, lines or the
    // popup-trigger icon buttons.
    mtd isEditorWnd(w: maybe *Wnd)->bool
    {
        if not w
        {
            return false
        }

        return w is EditBox or
               w is ComboBox or
               w is Slider or
               w is CheckButton
    }
}

private impl Properties
{
    // True when the grid currently has a focused row editor.
    mtd isEditing()->bool
    {
        let f = .focusedWindow()
        if not f or f == cast(maybe *Wnd, .edView)
        {
            return false
        }

        return .isEditorWnd(f)
    }

    // First interactive editor widget inside 'wnd' (depth-first), or null. Used to
    // start edition on rows whose editor is a composite/custom control.
    mtd firstEditorIn(wnd: maybe *Wnd)->maybe *Wnd
    {
        if not wnd
        {
            return null
        }

        for c in wnd.children
        {
            if .isEditorWnd(c)
            {
                return c
            }

            let sub = .firstEditorIn(c)
            if sub
            {
                return sub
            }
        }

        return null
    }

    // A row is navigable when it is visible and is a real value/editor row. This
    // covers the built-in editors, rows with a custom editor (which still carry a
    // data+type, e.g. color pickers), hand-appended host rows embedding their own
    // interactive editors (unless flagged NoFocus), and â€” in grid mode â€” expandable
    // group headers so they can be collapsed/expanded by keyboard. Pure
    // section/category headers (no data, no type, no editor) are skipped.
    mtd isNavigable(item: maybe *PropertiesItem)->bool
    {
        if not item or item.line == null
        {
            return false
        }

        if not item.line.isVisible()
        {
            return false
        }

        if .itemHasEditor(item)
        {
            return true
        }

        if item.data and item.type
        {
            return true
        }

        if .isGridLike() and item.numChilds > 0
        {
            return true
        }

        if not item.flags.has(.NoFocus) and .firstEditorIn(item.line)
        {
            return true
        }

        return false
    }

    mtd itemHasEditor(item: *PropertiesItem)->bool => item.editBox != null or
                                                      item.comboBox != null or
                                                      item.sliderBox != null or
                                                      (item.checkBox != null)

    mtd firstNavigable(forward: bool)->maybe *PropertiesItem
    {
        if forward
        {
            for item in .items
            {
                if .isNavigable(item)
                {
                    return item
                }
            }
        }
        else
        {
            for var i = cast(s64, .items.count) - 1; i >= 0; i -= 1
            {
                if .isNavigable(.items[cast(u64, i)])
                {
                    return .items[cast(u64, i)]
                }
            }
        }

        return null
    }

    mtd indexOfItem(item: maybe *PropertiesItem)->s64
    {
        if not item
        {
            return -1
        }

        for it, idx in .items
        {
            if it == item
            {
                return cast(s64, idx)
            }
        }

        return -1
    }

    // Set the selected (highlighted) row, scroll it into view and repaint.
    internal mtd setSelItem(item: maybe *PropertiesItem)
    {
        .selItem = item
        if item
        {
            .ensureItemVisible(item)
        }

        .invalidate()
    }

    // Move the selection by 'dir' (+1/-1) over the navigable rows, clamped.
    mtd moveSel(dir: s32)
    {
        if .items.isEmpty()
        {
            return
        }

        let cur = .indexOfItem(.selItem)
        if cur < 0
        {
            .setSelItem(.firstNavigable(forward: dir > 0))
            return
        }

        var i = cur
        for
        {
            i += dir
            if i < 0 or i >= cast(s64, .items.count)
            {
                return
            }

            if .isNavigable(.items[cast(u64, i)])
            {
                .setSelItem(.items[cast(u64, i)])
                return
            }
        }
    }

    // Page up/down: move by roughly one viewport of rows.
    mtd pageMove(dir: s32)
    {
        let lh    = .isGridLike() ? .gridLineHeight : 40.0
        let viewH = .scrollWnd.clientRect().height
        let count = cast(u32, Math.max(1.0, Math.floor(viewH / Math.max(lh, 1.0))))
        for count
        {
            .moveSel(dir)
        }
    }

    // Start editing the selected row: focus its editor, toggle a bool in place,
    // or expand/collapse an expandable grid group.
    mtd activateSel()
    {
        let item = .selItem
        if not item
        {
            return
        }

        if item.checkBox != null
        {
            item.checkBox.toggle()
            return
        }

        if item.editBox != null
        {
            item.editBox.setFocus()
            item.editBox.selectAll()
            return
        }

        if item.comboBox != null
        {
            // Open the drop-down so the new item is chosen from the list, rather than
            // silently cycling values in place. The grid keeps the focus and forwards
            // the keys to the popup (see navKeyEvent), so they never leave the page.
            item.comboBox.openPopup()
            return
        }

        if item.sliderBox != null
        {
            // Edit the value box like a plain editbox row: focus it and select its
            // text so the value can be typed over right away. The slider track stays
            // reachable through the Left/Right steps in navigation mode.
            item.sliderBox.edit.setFocus()
            item.sliderBox.edit.selectAll()
            return
        }

        if .isGridLike() and item.numChilds > 0
        {
            item.flags.toggle(.Expanded)
            .updateStates()
            return
        }

        // Custom/composite editors (color, vector, ...) don't register a named
        // editor: focus their first inner control so they can be edited too.
        let w = .firstEditorIn(item.line)
        w?.setFocus()
    }

    // Commit the current edition and return to navigation mode. Moving the focus
    // back to edView makes the editor lose focus, which runs its commit/validate
    // path (e.g. EditBox.sigCommitted -> validateNative).
    mtd commitEdit()
    {
        if .edView != null
        {
            .edView.setFocus()
        }
    }

    // Scroll the grid so the given row is fully visible.
    mtd ensureItemVisible(item: maybe *PropertiesItem)
    {
        if not item or item.line == null
        {
            return
        }

        let lineTop       = item.line.position.y
        let lineBottom    = item.line.position.bottom()
        let sc            = .scrollWnd.scrollPosition()
        let viewH         = .scrollWnd.clientRect().height
        let visibleBottom = sc.y + viewH

        if lineTop >= sc.y and lineBottom <= visibleBottom
        {
            return
        }

        var y = lineTop
        if lineBottom > visibleBottom
        {
            y = lineBottom - viewH
        }

        .scrollWnd.setScrollPos(sc.x, y)
    }
}
