#global public

using Core, Pixel

// Right-click context menu of the property control. The menu only declares which command ids are
// relevant for the clicked row; label/icon/enabled state and execution go through the shared gui
// action system (IActionUI) via ActionProperties (actionproperties.swg). Custom items contributed
// by IPropertyNotify.fillPopupMenu are dispatched back through Properties.onCommandEvent (in
// properties.swg) -> onPopupCommand.
internal impl Properties
{
    // Resolve, for the current context-menu row (.menuItem), the enclosing array item and the
    // clicked element row (either may be null). Right-clicking an element's field still targets
    // the element, via resolveArrayElement walking ancestors.
    mtd menuArrayContext()->struct { arrItem: maybe *PropertiesItem, arrElem: maybe *PropertiesItem }
    {
        var result: #returntype
        if not .menuItem
        {
            return result
        }

        result.arrElem = .resolveArrayElement(.menuItem)
        if .isArrayItem(.menuItem)
        {
            result.arrItem = .menuItem
        }
        else if result.arrElem
        {
            result.arrItem = result.arrElem.parent
        }

        return result
    }

    mtd popupMenu(item: *PropertiesItem, pt: Math.Point)
    {
        ToolTip.hide(item.line)

        let menu = MenuCtrl.createPopup(me)

        // Custom items first, contributed by the notify interface(s) along the parent chain.
        var scan = cast(maybe *PropertiesItem, item)
        while scan
        {
            scan.ntfyItf?.fillPopupMenu(me, item, menu)
            scan = scan.parent
        }

        // The row the commands operate on. Set before building/showing so ActionProperties.update
        // can compute each item's label/icon/enabled state, and before doModal since the command
        // is dispatched asynchronously afterwards.
        .menuItem = item

        // Built-in items: we only declare WHICH commands are relevant for this row by id. Their
        // label, icon and enabled state come from ActionProperties.update, and choosing one runs
        // ActionProperties.execute via the shared action system — no inline state, no result switch.
        let arr = .menuArrayContext()

        // A group folds, and turns on and off when its header carries a switch.
        if item.flags.has(.Group) and .canCollapse(item)
        {
            menu.addSeparator()
            menu.addItem(ActionProperties.ToggleGroup)
            if item.groupSwitch
            {
                menu.addItem(ActionProperties.SwitchGroup)
            }
        }

        if item.data and item.type
        {
            menu.addSeparator()
            menu.addItem(ActionProperties.Copy)
            menu.addItem(ActionProperties.Paste)
        }

        // Reset-to-default: only for rows that carry a comparable declared default (grayed by
        // ActionProperties.update when the value already matches that default).
        if .canReset(item)
        {
            menu.addSeparator()
            menu.addItem(ActionProperties.ResetDefault)
        }

        if arr.arrItem
        {
            if arr.arrElem
            {
                menu.addSeparator()
                menu.addItem(ActionProperties.MoveUp)
                menu.addItem(ActionProperties.MoveDown)
            }

            if Reflection.isDynamicArray(arr.arrItem.type)
            {
                menu.addSeparator()
                if arr.arrElem
                {
                    menu.addItem(ActionProperties.Remove)
                }

                menu.addItem(ActionProperties.RemoveAll)
            }
        }

        if not menu.items.count
        {
            menu.destroy()
            return
        }

        .editPopup = menu
        discard menu.doModal(pt)
        .editPopup = null
    }
}
