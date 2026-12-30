using Core

internal impl Properties
{
    func setDescEditBox(item: *PropertiesItem)
        where ends any EditBox.children
    {
        let arrData = cast(*Array!{u8}, unwrap item.data)
        item.editBox.setText(Format.toString("% elements", arrData.count))
    }

    mtd reconstructArray(item: *PropertiesItem)
    {
        let valueType        = unwrap Reflection.dynamicArrayElementType(item.type)
        let arrData          = cast(*Array!{u8}, unwrap item.data)
        let countItemsBefore = .items.count
        let itemIdx          = Slice.findLinear(.items.toSlice(), item)
        let insertItemIdx    = itemIdx + item.numChilds + 1
        let lineIdx          = Slice.findLinear(.edView.children.toSlice(), item.line)

        // Reconstruct all items (add the end)
        var newData = arrData.buffer
        for i in arrData.count
        {
            let name = Format.toString("%", i)
            var subValue: Swag.TypeValue
            subValue.name        = name.toString()
            subValue.pointedType = valueType
            .addValue(subValue, newData, item)
            newData += valueType.sizeof
        }

        // Move all newly reconstructed items at the right place
        let numAddedChilds = cast(u32, (.items.count - countItemsBefore))
        for i in numAddedChilds
        {
            .items.insertAt(insertItemIdx + i, .items[.items.count - numAddedChilds + i])
        }

        .items.truncate(.items.count - numAddedChilds)

        .edView.moveLastChildrenTo(lineIdx + item.numChilds + 1, numAddedChilds)

        // Remove all old items and children. An editor that loses the keyboard still commits to its row.
        for _ in item.numChilds
        {
            let gone = unwrap .items[itemIdx + 1]
            .forgetRow(gone, item)
            gone.line.destroyNow()
            .items.destroy(gone)
            .items.removeAtOrdered(itemIdx + 1)
        }

        // The rows above count every row under them
        var above = item.parent
        while above
        {
            if above.numChilds >= item.numChilds
            {
                above.numChilds += numAddedChilds
                above.numChilds -= item.numChilds
            }

            above = above.parent
        }

        // Update state of all newly added items
        item.numChilds = numAddedChilds
        for i in item.numChilds
        {
            .updateItemState(unwrap .items[itemIdx + i + 1])
        }

        .updateGroups()
    }

    // Lets go of a row that is about to be destroyed; the selection goes back to the row above it.
    mtd forgetRow(gone: *PropertiesItem, above: *PropertiesItem)
        where .selItem keeps above
    {
        if .selItem == gone
        {
            .selItem = above
        }

        if .hotItem == gone
        {
            .hotItem = null
        }

        if .menuItem == gone
        {
            .menuItem = null
        }

        if .dragItem == gone
        {
            .endItemDrag()
        }
    }

    mtd refreshArray(item: *PropertiesItem)
    {
        let arrData = cast(*Array!{u8}, unwrap item.data)
        if arrData.count == item.arrayElementCount
        {
            return
        }

        item.arrayElementCount = arrData.count

        .reconstructArray(item)
        setDescEditBox(item)
        .edView.sendResizeEvent()
    }

    mtd clearArray(item: *PropertiesItem)
    {
        let valueType = unwrap Reflection.dynamicArrayElementType(item.type)
        Reflection.clearDynamicArray(item.data, valueType)
        .refreshArray(item)
        .commitItemChange(item)
    }

    // True when 'item' wraps an array value: a fixed-size [N]T or a dynamic Core.Array.
    mtd isArrayItem(item: *PropertiesItem)->bool => item.type and (Reflection.isStaticArray(item.type) or Reflection.isDynamicArray(item.type))

    // Buffer base, element type and element count of an array item (static or dynamic).
    mtd arrayElementInfo(arrayItem: *PropertiesItem)->struct { base: maybe [*] u8, valueType: maybe typeinfo, count: u64 }
        where result from arrayItem
    {
        if Reflection.isDynamicArray(arrayItem.type)
        {
            let vt  = unwrap Reflection.dynamicArrayElementType(arrayItem.type)
            let arr = cast(*Array!{u8}, unwrap arrayItem.data)
            return {base: arr.buffer, valueType: vt, count: arr.count}
        }

        let typeArr = assume cast(*const Swag.TypeInfoArray, arrayItem.type)
        return {base: cast(maybe [*] u8, arrayItem.data), valueType: typeArr.pointedType, count: typeArr.count}
    }

    // Ordinal of an array element among the array's direct children. Robust for struct arrays,
    // whose element rows are interleaved with their field rows in the flat item list.
    mtd arrayElementIndex(elemItem: *PropertiesItem)->u64
    {
        var idx = 0_u64
        for it in .items
        {
            if it == elemItem
            {
                break
            }

            if it!.parent == elemItem.parent
            {
                idx += 1
            }
        }

        return idx
    }

    // Resolve the array element row (a direct child of an array) from the clicked item or one
    // of its ancestors, so right-clicking a struct element's field still targets the element.
    mtd resolveArrayElement(item: *PropertiesItem)->maybe *PropertiesItem
        where result from item
    {
        var scan = cast(maybe *PropertiesItem, item)
        while scan and scan.parent
        {
            if .isArrayItem(scan.parent)
            {
                return scan
            }

            scan = scan.parent
        }

        return null
    }

    // Reorder an array element by one slot (dir = -1 up, +1 down). Allowed for both static and
    // dynamic arrays — a reorder never changes the element count.
    mtd moveArrayValue(elemItem: *PropertiesItem, dir: s32)
    {
        let arrayItem = unwrap elemItem.parent
        let info      = .arrayElementInfo(arrayItem)
        let idx       = .arrayElementIndex(elemItem)
        let target    = cast(s64, idx) + dir
        if target < 0 or target >= cast(s64, info.count)
        {
            return
        }

        Reflection.swapRuntimeValues(info.base, info.valueType, idx, cast(u64, target))

        // The other edited instances of a static array move their own elements.
        for i in 1 until arrayItem.dataInstances.count
        {
            Reflection.swapRuntimeValues(cast([*] u8, arrayItem.dataInstances[i]), info.valueType, idx, cast(u64, target))
        }

        .recordItemChange(arrayItem)
    }

    mtd removeArrayValue(item: *PropertiesItem)
    {
        let parentItem = unwrap item.parent
        let valueType  = unwrap Reflection.dynamicArrayElementType(parentItem.type)
        let removeIdx  = .arrayElementIndex(item)

        Reflection.removeDynamicArrayElement(parentItem.data, valueType, removeIdx)

        .refreshArray(parentItem)
        .commitItemChange(parentItem)
    }

    mtd appendArrayValue(item: *PropertiesItem)
    {
        let valueType = unwrap Reflection.dynamicArrayElementType(item.type)

        discard Reflection.appendDynamicArrayElement(item.data, valueType)

        .refreshArray(item)
        .commitItemChange(item)
    }

    mtd constructArray(value: Swag.TypeValue, data: maybe *u8, parentItem: maybe *PropertiesItem)
    {
        let item = .addItem(value, data, parentItem)
        let numItemsBefore = .items.count
        item.flags.add(.NoSeparator)

        let valueType = unwrap Reflection.dynamicArrayElementType(item.type)
        let arrData   = cast(*Array!{u8}, unwrap data)
        var newData   = arrData.buffer

        item.arrayElementCount = arrData.count

        for i in arrData.count
        {
            let name = Format.toString("%", i)
            var subValue: Swag.TypeValue
            subValue.name        = name.toString()
            subValue.pointedType = valueType
            .addValue(subValue, newData, item)
            newData += valueType.sizeof
        }

        let parentForBtn = .isGridLike() ? item.line : cast(maybe *Wnd, item.label)
        let addBtn       = IconButton.create(unwrap parentForBtn, .theme().icon(ThemeIcons.Plus, 20), {0, 0, 24, 24})
        addBtn.dockStyle = .isGridLike() ? .Right : .None
        addBtn.setForm(IconButtonForm.Circle)
        item.arrayAddButton = addBtn
        if not .isGridLike()
        {
            item.label.wndFlags.remove(.ClipChildren)
        }

        addBtn.sigPressed += func|prop = me, item|(_) { prop.appendArrayValue(item) }

        with let editBox = EditBox.create(item.line, "")
        {
            // Grid rows dock the read-only count field to the left of the cell; list
            // rows stack it under the name label (the row is a StackLayoutCtrl), where
            // docking would overlap the label — anchor the width instead.
            if me.isGridLike()
            {
                .dockStyle = .Left
            }
            else
            {
                .anchorStyle = .Right
            }

            .setForm(.Transparent)
            .enable(false)
        }

        item.assignEditBox(editBox)

        setDescEditBox(item)
        item.numChilds += cast(u32, (.items.count - numItemsBefore))
    }
}
