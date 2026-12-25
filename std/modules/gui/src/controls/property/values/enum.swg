using Core

internal impl Properties
{
    // Dynamic per-value filter of an enum field (IPropertyNotify.isEnumValueVisible):
    // consulted on the host notify and along the item's parent chain, at build time.
    mtd isEnumValueShown(item: *PropertiesItem, enumValue: Swag.TypeValue)->bool
    {
        if .hostNtfy and not .hostNtfy.isEnumValueVisible(me, item, enumValue)
        {
            return false
        }

        var scan = cast(maybe *PropertiesItem, item)
        while scan
        {
            if scan.ntfyItf and not scan.ntfyItf.isEnumValueVisible(me, item, enumValue)
            {
                return false
            }

            scan = scan.parent
        }

        return true
    }

    mtd refreshEnumFlags(item: *PropertiesItem)
        where ends any Application.animator.animations
    {
        if item.checkBox != null
        {
            var val1, val2: u64
            switch item.typeValue.pointedType!.sizeof
            {
            case 1:
                val1 = cast(u64, deref cast(*const u8, unwrap item.data))
                val2 = cast(u64, deref cast(*const u8, unwrap item.typeValue.value))

            case 2:
                val1 = cast(u64, deref cast(*const u16, unwrap item.data))
                val2 = cast(u64, deref cast(*const u16, unwrap item.typeValue.value))

            case 4:
                val1 = cast(u64, deref cast(*const u32, unwrap item.data))
                val2 = cast(u64, deref cast(*const u32, unwrap item.typeValue.value))

            case 8:
                val1 = cast(u64, deref cast(*const u64, unwrap item.data))
                val2 = cast(u64, deref cast(*const u64, unwrap item.typeValue.value))
            }

            // Multi-selection: a flag whose bit disagrees across instances is indeterminate.
            if .flagBitIsMixed(item, val2)
            {
                item.checkBox.setState(.Indeterminate)
            }
            else
            {
                item.checkBox.setState(val1 & val2 ? .Checked : .Unchecked)
            }

            item.checkBox.invalidate()
        }
    }

    mtd refreshEnum(item: *PropertiesItem)
    {
        if item.comboBox != null
        {
            let typeEnum = assume cast(*const Swag.TypeInfoEnum, item.typeValue.pointedType)

            var val1, val2:   u64
            var val1s, val2s: maybe string
            switch typeEnum.rawType!.sizeof
            {
            case 1:  val1 = cast(u64, deref cast(*const u8, unwrap item.data))
            case 2:  val1 = cast(u64, deref cast(*const u16, unwrap item.data))
            case 4:  val1 = cast(u64, deref cast(*const u32, unwrap item.data))
            case 8:  val1 = cast(u64, deref cast(*const u64, unwrap item.data))
            case 16: val1s = deref cast(*const string, unwrap item.data)
            }

            var idxSel = Swag.U64.Max
            for v, idx in typeEnum.values
            {
                switch typeEnum.rawType!.sizeof
                {
                case 1:  val2 = cast(u64, deref cast(*const u8, unwrap v.value))
                case 2:  val2 = cast(u64, deref cast(*const u16, unwrap v.value))
                case 4:  val2 = cast(u64, deref cast(*const u32, unwrap v.value))
                case 8:  val2 = cast(u64, deref cast(*const u64, unwrap v.value))
                case 16: val2s = deref cast(*const string, unwrap v.value)
                }

                if val1 == val2 and val1s == val2s
                {
                    idxSel = idx
                }
            }

            // The combo may hide values (isEnumValueVisible): each combo entry carries its
            // enum value index in userData0, so map the selected enum index to its combo
            // slot. A hidden current value simply shows no selection.
            var idxCombo = Swag.U32.Max
            for cb, cbIdx in item.comboBox.items
            {
                if cast(u64, cb!.userData0) == idxSel
                {
                    idxCombo = cast(u32, cbIdx)
                    break
                }
            }

            // Multi-selection: clear the selection when the instances disagree.
            if .fieldIsMixed(item) or idxCombo == Swag.U32.Max
            {
                item.comboBox.clearSelection(notify: false)
            }
            else
            {
                item.comboBox.setSelectedIndex(idxCombo, notify: false)
            }
        }
    }

    mtd validateEnumFlags(item: *PropertiesItem)
    {
        if item.checkBox != null
        {
            // Set/clear this one flag bit in every edited instance (other bits, which may
            // differ per instance, are left alone). The row's mask is the flag value.
            let sz   = item.typeValue.pointedType!.sizeof
            let mask = readEnumBits(cast(*u8, unwrap item.checkBox.userData), sz)
            .writeEnumBit(item, mask, item.checkBox.isChecked())
        }

        .commitItemChange(item)
    }

    mtd validateEnum(item: *PropertiesItem)
    {
        if item.comboBox != null
        {
            #[Swag.Mixin]
            func setEd!{T}()
            {
                let p  = cast(*T, unwrap item.data)
                let p1 = cast(*const T, unwrap typeEnum.values![idxEnum].value)
                deref p = deref p1
            }

            let typeEnum = assume cast(*const Swag.TypeInfoEnum, item.typeValue.pointedType)
            let sel      = item.comboBox.selectedIndex

            // A deselected combo means "mixed" was just shown (multi-selection); there is
            // no concrete value to write, so don't touch the instances.
            if sel >= item.comboBox.items.count
            {
                return
            }

            // Combo slot -> enum value index (the combo may hide values, see constructEnum)
            let idxEnum = cast(u64, item.comboBox.items[sel]!.userData0)

            switch typeEnum.rawType!.sizeof
            {
            case 1:  setEd!{u8}()
            case 2:  setEd!{u16}()
            case 4:  setEd!{u32}()
            case 8:  setEd!{u64}()
            case 16: setEd!{string}()
            }
        }

        .commitItemChange(item)
    }

    mtd constructEnumFlags(value: Swag.TypeValue, typeEnum: *const Swag.TypeInfoEnum, data: maybe *u8, parentItem: maybe *PropertiesItem)
    {
        let item = .addItem(value, data, parentItem)
        item.flags.add(.NoSeparator | .Expanded)
        var numChilds: u32

        for ref entry in typeEnum.values
        {
            let v = entry.toValue(typeEnum)

            // The host can hide values (isEnumValueVisible): skip their row entirely
            if not .isEnumValueShown(item, v)
            {
                continue
            }

            with let line = Wnd.create!{Wnd}(me.edView)
            {
                .wndFlags.set(.BeforeChildrenPaint)
                .focusPolicy = .None     // navigation lives on edView, edition on the checkbox
                if me.isGridLike()
                {
                    .margin.z = me.rightMargin
                }
                else
                {
                    .maxSize.x = me.listUsefulWidth()
                    me.setListContentPadding(line)
                }

                .margin.y = me.listNameMarginAfter
                .margin.w = me.listNameMarginAfter
            }

            with let itemB = me.items.addNew()
            {
                .initialize(line, typeEnum, v, data, item)
                .filter        = item.filter
                .level         = item.level + 1
                .section       = item.section
                .selfPropagate = true     // toggles a single bit across all instances
                .flags.add(.NoSeparator)
            }

            line.hookOnEvent = func|prop = me, itemB|(hwnd, evt) => prop.onItemEvent(itemB, hwnd, evt)
            me.indentListRow(itemB)

            let metrics     = me.themeMetrics()
            let checkHeight = me.kind == .Condensed ? PropCondensedControlHeight : me.gridLineHeight
            let checkWidth  = me.kind == .List ? metrics.btnCheck_Size + metrics.btnCheck_Padding : checkHeight
            with let ed     = CheckButton.create(line, "", Math.Rectangle{0, 0, checkWidth, checkHeight})
            {
                if me.isGridLike()
                {
                    .margin.x = me.leftMargin
                }

                .dockStyle = .Left
                .userData  = cast #unconst (maybe *void, v.value)
            }

            itemB.assignCheckBox(ed)

            let dispDesc    = Reflection.attributeValue(v, Properties.Description, "desc")
            let dispDescStr = dispDesc == null ? "" : attributeText(dispDesc)
            itemB.filter += dispDescStr

            var labelWidth = me.position.width - checkWidth
            if not me.isGridLike()
            {
                labelWidth = me.listContentWidth() - checkWidth
            }

            with let label1 = Label.create(line, "", Math.Rectangle{checkWidth, 0, Math.max(labelWidth, 1.0)})
            {
                .dockStyle = .Center
                if me.kind == .Condensed
                {
                    .margin.x = PropCondensedCheckTextGap
                }

                .updateFlags(.WordWrap | .AutoHeight)
                .setTextAlignment(.Left, .OpticalCenter)
                .setText(dispDescStr)
            }

            let minHeight = me.kind == .Condensed ? me.gridLineHeight : ed.position.height
            itemB.sigResize += func|label1, line, minHeight|(_)
            {
                label1.updateAutomaticHeight()
                line.position.height = Math.max(minHeight, label1.position.height)
                line.applyLayout()
            }

            .refreshEnumFlags(itemB)
            itemB.checkBox.sigChanged += func|prop = me, itemB|(_) { prop.validateEnumFlags(itemB) }

            numChilds += 1
        }

        item.numChilds = numChilds
    }

    mtd constructEnum(value: Swag.TypeValue, typeEnum: *const Swag.TypeInfoEnum, data: maybe *u8, parentItem: maybe *PropertiesItem)
    {
        if Reflection.hasAttribute(value.pointedType, Swag.EnumFlags)
        {
            .constructEnumFlags(value, typeEnum, data, parentItem)
            return
        }

        let item = .addItem(value, data, parentItem)

        // Panel row: a full-width labeled combo, right edge aligned with the other editors
        if .kind == .Panel
        {
            if item.label != null
            {
                item.label.hide()
            }

            with let ctrl = ComboCtrl.create(item.line, itemDisplayName(value).toString())
            {
                .anchorStyle = .Right
                .setLayoutMetrics(.labelWidth, cast(f32, Reflection.attributeValue(value, me.EditSize, "size", 0)))
                .label.setTextHorizontalAlignment(.Left)
            }

            item.assignComboBox(ctrl.combo)
        }
        else
        {
            var editWidth = cast(f32, Reflection.attributeValue(value, me.EditSize, "size", me.editorWidth))
            if not me.isGridLike()
            {
                editWidth = me.listContentWidthFromUseful(editWidth)
            }

            with let ed = ComboBox.create(item.line)
            {
                .maxSize.x = editWidth
                if me.isGridLike()
                {
                    .dockStyle = .CenterKeepSizeVert
                }
                else
                {
                    .preferredSize.x = editWidth
                }
            }

            me.adaptCondensedCombo(item, ed)
            item.assignComboBox(ed)
        }

        // An enum value can carry its own display name ('1...2...3...' for Number). The
        // host can hide values (isEnumValueVisible); each combo entry keeps its enum
        // value index in userData0 so refresh/validate stay index-agnostic.
        for ref entry, idx in typeEnum.values
        {
            let v = entry.toValue(typeEnum)
            if not .isEnumValueShown(item, v)
            {
                continue
            }

            let dn = Reflection.attributeValue(v, Properties.Name, "name")
            item.comboBox.addItem(dn == null ? resolveText(v.name orelse "") : attributeText(dn), userData0: cast(maybe *void, idx))
        }

        .segmentSmallChoice(item.comboBox)

        .refreshEnum(item)
        item.comboBox.sigChanged += func|prop = me, item|(_, _) { prop.validateEnum(item) }
    }
}
