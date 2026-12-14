#global public

using Core, Pixel

// The property grid's built-in context-menu commands, exposed through the shared gui action
// system (IActionUI) rather than a hardcoded addItem+doModal+switch(result). Registered on every
// Properties control in create(); the context menu (properties.menu.swg) just declares item ids,
// and doModal dispatches update()/execute() here. The target row is read from Properties.menuItem,
// so the very same commands could also be driven by a toolbar button or a keyboard shortcut
// (same WndId).
internal struct ActionProperties {}

internal impl ActionProperties
{
    const Copy         = "gui.properties.copy"
    const Paste        = "gui.properties.paste"
    const ResetDefault = "gui.properties.resetDefault"
    const MoveUp       = "gui.properties.moveUp"
    const MoveDown     = "gui.properties.moveDown"
    const Remove       = "gui.properties.remove"
    const RemoveAll    = "gui.properties.removeAll"
    const ToggleGroup  = "gui.properties.toggleGroup"
    const SwitchGroup  = "gui.properties.switchGroup"
}

internal impl IActionUI for ActionProperties
{
    mtd impl accept(cxt: ActionContext)->bool
    {
        switch cxt.id
        {
        case ActionProperties.Copy, ActionProperties.Paste, ActionProperties.ResetDefault,
             ActionProperties.MoveUp, ActionProperties.MoveDown, ActionProperties.Remove,
             ActionProperties.RemoveAll, ActionProperties.ToggleGroup, ActionProperties.SwitchGroup:
            return true
        }

        return false
    }

    // Provide each item's label, icon and enabled state from the current target row. This is the
    // logic that used to live inline in popupMenu next to each addItem.
    mtd impl update(cxt: ActionContext, evt: *CommandStateEvent)->bool
    {
        let prop = assume cast (*Properties, cxt.wnd)
        let item = prop.menuItem
        if not item
        {
            return false
        }

        let theme = prop.theme()
        let arr   = prop.menuArrayContext()

        switch cxt.id
        {
        case ActionProperties.Copy:
            evt.updatedFields |= .Name | .Icon
            evt.name = strings().prop_Copy
            evt.icon = theme.icon(.Copy)

        case ActionProperties.Paste:
            evt.updatedFields |= .Name | .Icon | .Disabled
            evt.name          = strings().prop_Paste
            evt.icon          = theme.icon(.Paste)
            evt.disabled      = not prop.canChangeItem(item) or not Clipboard.hasTypedValue(unwrap item.type)
            if prop.canChangeItem(item) and evt.disabled
            {
                evt.reason = strings().prop_NothingToPaste
                evt.updatedFields.add(.Reason)
            }

        case ActionProperties.ResetDefault:
            evt.updatedFields |= .Name | .Icon | .Disabled
            evt.name          = strings().prop_ResetDefault
            evt.icon          = theme.icon(.Undo)
            evt.disabled      = not item.isModified

        case ActionProperties.MoveUp:
            evt.updatedFields |= .Name | .Icon | .Disabled
            evt.name          = strings().prop_MoveUp
            evt.icon          = theme.icon(.ChevronUp)
            evt.disabled      = not arr.arrElem or
                                not prop.canChangeItem(unwrap arr.arrItem) or
                                prop.arrayElementIndex(arr.arrElem) == 0

        case ActionProperties.MoveDown:
            evt.updatedFields |= .Name | .Icon | .Disabled
            evt.name = strings().prop_MoveDown
            evt.icon = theme.icon(.ChevronDown)
            var atEnd = true
            if arr.arrElem
            {
                let info = prop.arrayElementInfo(unwrap arr.arrItem)
                atEnd = prop.arrayElementIndex(arr.arrElem) + 1 >= info.count
            }

            evt.disabled = not arr.arrElem or not prop.canChangeItem(unwrap arr.arrItem) or atEnd

        case ActionProperties.Remove:
            evt.updatedFields |= .Name | .Icon | .Disabled
            evt.name          = strings().prop_Remove
            evt.icon          = theme.icon(.Remove)
            evt.disabled      = not arr.arrElem or not prop.canChangeItem(unwrap arr.arrItem)

        case ActionProperties.RemoveAll:
            evt.updatedFields |= .Name | .Icon | .Disabled
            evt.name = strings().prop_RemoveAll
            evt.icon = theme.icon(.RemoveAll)
            var empty = true
            if arr.arrItem
            {
                let arrData = cast(*Array!{u8}, unwrap arr.arrItem.data)
                empty = arrData.isEmpty()
            }

            evt.disabled = not arr.arrItem or not prop.canChangeItem(arr.arrItem) or empty

        case ActionProperties.ToggleGroup:
            let open = item.flags.has(.Expanded)
            evt.updatedFields |= .Name | .Icon | .Disabled
            evt.name          = open ? strings().prop_Collapse : strings().prop_Expand
            evt.icon          = theme.icon(open ? .ChevronRight : .ChevronDown)
            evt.disabled      = not prop.canCollapse(item)

        case ActionProperties.SwitchGroup:
            evt.updatedFields |= .Name | .Disabled
            evt.name          = prop.isGroupOff(item) ? strings().prop_TurnOn : strings().prop_TurnOff
            evt.disabled      = item.groupSwitch == null or not prop.canChangeItem(item.groupSwitch)
        }

        return true
    }

    mtd impl execute(cxt: ActionContext)->bool
    {
        let prop = assume cast (*Properties, cxt.wnd)
        let item = prop.menuItem
        if not item
        {
            return false
        }

        let arr = prop.menuArrayContext()

        switch cxt.id
        {
        case ActionProperties.Copy:
            Clipboard.addTypedValue(unwrap item.data, unwrap item.type)

        case ActionProperties.Paste:
            if Clipboard.getTypedValue(unwrap item.data, unwrap item.type)
            {
                prop.refreshItem(item)
                prop.commitItemChange(item)
            }

        case ActionProperties.ResetDefault:
            prop.resetItemDefault(item)

        case ActionProperties.MoveUp:
            if arr.arrElem
            {
                prop.moveArrayValue(arr.arrElem, -1)
            }

        case ActionProperties.MoveDown:
            if arr.arrElem
            {
                prop.moveArrayValue(arr.arrElem, 1)
            }

        case ActionProperties.Remove:
            if not arr.arrElem
            {
                break
            }

            if MessageDlg.confirm(unwrap prop.wnd.surface, strings().prop_ConfirmRemove) != Dialog.BtnYes
            {
                break
            }

            prop.removeArrayValue(arr.arrElem)

        case ActionProperties.RemoveAll:
            if not arr.arrItem
            {
                break
            }

            if MessageDlg.confirm(unwrap prop.wnd.surface, strings().prop_ConfirmRemoveAll) != Dialog.BtnYes
            {
                break
            }

            prop.clearArray(arr.arrItem)

        case ActionProperties.ToggleGroup:
            prop.setItemExpanded(item, not item.flags.has(.Expanded))

        case ActionProperties.SwitchGroup:
            discard prop.switchGroup(item, prop.isGroupOff(item))
        }

        return true
    }
}
