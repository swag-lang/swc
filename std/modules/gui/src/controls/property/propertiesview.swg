using Core, Pixel

// Hosts layout, painting, and keyboard navigation for property rows.
#[Swag.Opaque]
struct PropertiesView
{
    public
    {
        using stackWnd: StackLayoutCtrl     // Embedded stack layout behavior and presentation.
    }

    // The grid this view paints for. 'Properties' establishes it when it builds the view.
    #[Swag.View]
    late ed: *Properties
}

internal impl IWnd for PropertiesView
{
    // The edView owns the keyboard focus while navigating the grid; forward keys
    // to the owning Properties so it can move the selection and start edition.
    mtd impl onKeyEvent(evt: *KeyEvent)
    {
        if .ed != null
        {
            .ed.navKeyEvent(evt)
        }
        else
        {
            evt.accepted = false
        }
    }

    mtd impl onResizeEvent(evt: *ResizeEvent)
    {
        .stackWnd.IWnd.onResizeEvent(evt)
        // Nothing is laid out while structures are still being added.
        if .ed == null or not .ed.items.count or .ed.buildHolds
        {
            return
        }

        .ed.refreshGridColumnLayout()

        // List mode: every row owns the complete useful width (selection/hot/hit-test), and
        // the name/description labels re-wrap over the full content width. The value editors
        // keep their own maxSize cap, so they don't stretch with the row.
        if not .ed.isGridLike()
        {
            let cw       = .ed.listUsefulWidth()
            let contentW = .ed.listContentWidthFromUseful(cw)
            for itemIt in .ed.items
            {
                let item = unwrap itemIt
                item.line.maxSize.x = cw
                let rowW = Math.max(contentW - .ed.listIndent(item), 1.0)
                if item.label != null
                {
                    item.label.position.width = rowW
                }

                if item.labelDesc != null
                {
                    item.labelDesc.position.width = rowW
                }
            }

            .ed.resizePanelCaptions(contentW)
        }

        .computeLayout()

        var lastItem: maybe *PropertiesItem
        for itemIt in .ed.items
        {
            // A row folded or filtered away is laid out when it is shown again: showing it goes
            // through a resize of the view.
            let item = unwrap itemIt
            if not item.line.isLocallyVisible()
            {
                continue
            }

            if item.label != null
            {
                item.label.updateAutomaticHeight()
            }

            if item.labelDesc != null
            {
                item.labelDesc.updateAutomaticHeight()
            }

            item.sigResize.call(item)
            item.line.applyLayout()

            // Line list-mode row action buttons up with the right edge of the value column
            // now that the row label has its final size (grid docks them, so this is a no-op).
            if item.arrayAddButton != null
            {
                .ed.positionListActionButton(item, item.arrayAddButton)
            }

            // The validation bar is sized to the editor column (and, in grid mode, grows the
            // row) only once the value widgets are positioned, so do it after the first pass
            // and lay the row out again when it changed the sizing.
            if item.validationLabel != null and .ed.syncValidationBar(item)
            {
                item.line.applyLayout()
            }

            item.line.sendResizeEvent()
            lastItem = item
        }

        .computeLayout()

        // Vertical size is the bottom position of the last line
        if lastItem
        {
            .ed.scrollWnd.setScrollSize(0, lastItem.line.position.bottom() + 10)
        }
        else
        {
            .ed.scrollWnd.setScrollSize(0, 0)
        }
    }
}
