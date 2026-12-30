#global public

using Core, Pixel

// Shows a location as clickable breadcrumb levels or as an editable full path.
//
// The host owns navigation and fills child menus through [[Gui.BreadcrumbCtrl.sigFillMenu]].
// Clicking the current level edits the path. In a window's title strip, the space after the
// last level drags the window and opens the editor on a double-click. Elsewhere a single click
// on the empty area edits the path.
// Enter submits the path and Escape restores the breadcrumbs. A click outside the editor or loss
// of focus cancels without submitting.
struct PathBar
{
    public
    {
        using wnd: Wnd     // Embedded window behavior and presentation.

        readonly
        {
            #[Swag.View]
            late breadcrumb: *BreadcrumbCtrl     // Levels and child menus; tags carry host-defined locations.
            #[Swag.View]
            late pathScroll: *ScrollWnd          // Viewport keeping the current level visible.
            #[Swag.View]
            late edit:       *EditBox            // Full path while editing.
        }

        sigNavigate:     SigArray!{func||(*Wnd, string)}     // Requests navigation to a breadcrumb tag.
        sigSubmitted:    SigArray!{func||(*Wnd, string)}     // Requests navigation to the submitted full path.
        sigEditFinished: SigArray!{func||(*Wnd)}             // Enter or Escape finished editing; the host may restore focus.
    }

    location:    String
    editing:     bool
    returnFocus: bool
    #[Swag.View]
    internal externalEditor: maybe *EditBox     // Shared full-width editor when embedded inside a path field.
}

impl PathBar
{
    // Creates a path bar without a location; call [[Gui.PathBar.setPath]] to populate it.
    #[Swag.Discardable]
    func create(parent: *Wnd, id: maybe WndId = null)->*PathBar
    {
        with let result = Wnd.create!{PathBar}(parent, id)
        {
            .backgroundStyle = .Transparent
        }

        with result.pathScroll = Wnd.create!{ScrollWnd}(result)
        {
            .dockStyle = .Center
            .updateFlags(.TransparentBars | .DisableHorizontal)
            .setFrameFlags(remove: .Borders)
        }

        with result.breadcrumb = BreadcrumbCtrl.create(result.pathScroll)
        {
            .backgroundStyle = .Transparent
            .fitToWidth      = true
            .ancestorIcon    = result.theme().icon(.Folder, result.themeMetrics().menuPopup_IconSize)
            .style.setFont(result.theme().createDefaultFontFs(result.themeMetrics().defaultFontSize), .Regular)
            .sigItemPressed += func|result|(path, index)
            {
                if index + 1 == path.items.count
                {
                    result.beginEdit()
                }
                else
                {
                    let target = String.from(path.items[index].tag)
                    result.sigNavigate.call(result, target.toString())
                }
            }

            .sigMenuSelected += func|result|(_, _, path)
            {
                result.sigNavigate.call(result, path.toString())
            }

            .sigEmptyPressed += func|result|(_)
            {
                result.beginEdit()
            }
        }

        result.pathScroll.setView(result.breadcrumb)

        with result.edit = EditBox.create(result, "", flags: .ReleaseFocusOnEnterOrEscape)
        {
            .dockStyle = .Center
            .hide()
            .sigSubmitted += func|result|(edit)
            {
                result.returnFocus = true
                result.sigSubmitted.call(result, edit.text())
            }

            .sigCancelled += func|result|(_)
            {
                result.returnFocus = true
            }

            .sigFocusLost += func|result|(_)
            {
                result.endEdit()
            }
        }

        return result
    }

    // Sets the full editable location without changing host-defined breadcrumb levels.
    mtd setText(path: string)
    {
        .location = path
    }

    // Builds all levels of a slash-separated path, including its root and current folder.
    //
    // This operation does no filesystem I/O. Each level's tag is its absolute or relative path.
    mtd setPath(path: string)
        where ends .breadcrumb.items
    {
        .setText(path)

        // The path can be the tag of a level that goes now.
        var normalized = String.from(path)
        .breadcrumb.clear()
        Path.normalize(ref normalized)
        var ancestors: Array!{String}
        var current = normalized.toString()
        while current.count
        {
            ancestors.add(current)
            let parent = Path.directoryName(current) orelse ""
            if not parent.count or parent == current
            {
                break
            }

            current = parent
        }

        for ancestor in ancestors.reversed()
        {
            let full = ancestor.toString()
            let name = Path.fileName(full) orelse full
            .breadcrumb.addItem(name.count ? name : full, tag: full)
        }

        .refreshPath()
    }

    // Recomputes level bounds after the host changes them, keeping the current folder in view.
    mtd refreshPath()
    {
        if .breadcrumb == null
        {
            return
        }

        .breadcrumb.layout()
        .pathScroll.setScrollSize(0, 0)
        .pathScroll.setScrollPos(0, 0)
        .breadcrumb.invalidate()
    }

    // Selects the full location and gives the keyboard to the editor, without submitting it.
    mtd beginEdit()
    {
        if .externalEditor
        {
            .externalEditor.setText(.location)
            .externalEditor.setFocus()
            .externalEditor.selectAll()
            return
        }

        if .editing
        {
            return
        }

        .editing     = true
        .returnFocus = false
        .app().registerHookEvents(me)
        .edit.setText(.location, notify: false)
        .pathScroll.hide()
        .edit.show()
        .applyLayout()
        .edit.setFocus()
        .edit.selectAll()
    }

    // Cancels editing and restores the breadcrumb view.
    mtd endEdit()
    {
        if not .editing
        {
            return
        }

        // Clearing focus calls back through the editor's focus-loss signal.
        .editing = false
        .app().unregisterHookEvents(me)

        // Hiding a focused control advances Tab traversal. Leave focus to the click instead.
        if .edit.hasFocus()
        {
            .surface!.clearFocus()
        }

        .edit.hide()
        .pathScroll.show()
        .applyLayout()
        .refreshPath()
        .invalidate()
        if .returnFocus
        {
            .returnFocus = false
            .sigEditFinished.call(me)
        }
    }
}

impl IWnd for PathBar
{
    mtd impl onHookEvent(evt: IEvent)
    {
        if not .editing
        {
            return
        }

        if evt is MouseEvent as mouse where mouse.kind == .Pressed
        {
            if mouse.target != .edit and not .edit.isOwnerOf(mouse.target)
            {
                .endEdit()
            }
        }
        else if evt is NotifyEvent as notify where notify.kind == .PressedElsewhere
        {
            .endEdit()
        }
    }

    mtd impl onResizeEvent(_: *ResizeEvent)
    {
        .applyLayout()
        .refreshPath()
    }

    mtd impl onMouseEvent(evt: *MouseEvent)
    {
        if evt.kind == .Pressed and evt.button == .Left
        {
            .beginEdit()
        }
        else
        {
            evt.accepted = false
        }
    }
}
