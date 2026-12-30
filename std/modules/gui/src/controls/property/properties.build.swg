#global public

using Core, Pixel, Swag

// Building the grid from reflection: addItem creates a single row window; addValue dispatches a
// field to the right editor (the editor registry first, then the built-in kinds); addStructInternal
// walks a struct's fields (handling categories and the notify interface). The refresh side of each
// editor lives with the editor (values/*.swg) and is driven by Properties.refreshItem.
internal impl Properties
{
    func attributeString(value: maybe any)->string => assume cast (string, unwrap value)

    // The string an attribute declares, as the reader sees it: an attribute value is a
    // compile-time constant, so the installed resolver is what can turn it into a
    // translation. See Properties.setTextResolver.
    func attributeText(value: maybe any)->string => resolveText(attributeString(value))

    // Display name of a field: its Properties.Name attribute, or its beautified raw name.
    //
    // Both are declared in source, so both go through the text resolver and a field labels
    // itself the same way whether or not it carries an explicit name. A synthetic value
    // carries no type — a section header names itself with a string its caller already
    // chose, so it is shown as given: neither respaced nor translated a second time.
    // Public so custom editors can label their widgets the same way the built-ins do.
    public func itemDisplayName(value: Swag.TypeValue)->String
    {
        let attrName = Reflection.attributeValue(value, Properties.Name, "name")
        if attrName != null
        {
            return attributeText(attrName)
        }

        if value.pointedType == null
        {
            return String.from(value.name orelse "")
        }

        let beautified = Utf8.beautifyName(value.name orelse "")
        return resolveText(beautified.toString())
    }

    // Creates a row for the field `value` describes, bound to `data`, under `parentItem`, and returns it.
    //
    // Custom editors registered with [[Gui.Properties.registerEditor]], possibly authored in
    // another module, build their row with it the same way the built-in editors do. A zero
    // `height` uses the grid line height.
    public mtd addItem(value: Swag.TypeValue, data: maybe *u8, parentItem: maybe *PropertiesItem, height: f32 = 0, flags = PropertiesAddItemFlags.Name | PropertiesAddItemFlags.Description)->*PropertiesItem
    {
        var rowWnd: maybe *Wnd

        if .isGridLike()
        {
            rowWnd = Wnd.create!{Wnd}(.edView, Math.Rectangle{0, 0, .position.width, height != 0 ? height : .gridLineHeight})
        }
        else
        {
            let stk = StackLayoutCtrl.create(.edView, .Top, Math.Rectangle{0, 0, .position.width, height != 0 ? height : .gridLineHeight})
            stk.fitToContent = true
            rowWnd = stk
        }

        // Both paths build the row: name it once, non-null, for everything below.
        with let line = rowWnd
        {
            .wndFlags.add(.BeforeChildrenPaint)

            // Lines never take the keyboard focus themselves: navigation lives on
            // the edView and edition on the row editors. This keeps a click on a
            // row label from stealing focus away from the navigation surface.
            .focusPolicy = .None

            if me.isGridLike()
            {
                .margin.z = me.rightMargin
                .margin.y = me.gridLineMargin * 0.5
                .margin.w = me.gridLineMargin * 0.5
            }
            else
            {
                me.setListContentPadding(line)
            }
        }

        // Panel rows keep the same vertical breathing room between rows as the grid ones
        if .kind == .Panel
        {
            line.margin.y = .gridLineMargin * 0.5
            line.margin.w = .gridLineMargin * 0.5
        }

        with let item = .items.addNew()
        {
            .initialize(line, value.pointedType, value, data, parentItem)
            .level           = parentItem ? parentItem.level + 1 : 0
            .section         = parentItem ? parentItem.section : 0
            .valueCellHeight = height != 0 ? height : me.gridLineHeight
        }

        .indentListRow(item)

        line.hookOnEvent = func|prop = me, item|(wnd, evt) => prop.onItemEvent(item, wnd, evt)

        // Name
        if flags.has(.Name)
        {
            let dispName = itemDisplayName(value)

            if not dispName.isEmpty()
            {
                var labelWidth = cast(f32, .gridColumnSize)
                if not .isGridLike()
                {
                    labelWidth = .listContentWidth()
                }

                with let label = Label.create(line, dispName, Math.Rectangle{0, 0, labelWidth, item.line.position.height})
                {
                    if me.isGridLike()
                    {
                        .setTextAlignment(.Left, .OpticalCenter)
                        .updateFlags(.Ellipsis)
                        .setTextPadding(Math.Vector4{me.leftMargin, 0, 0, 0})
                        .dockStyle = .Left
                        .margin.z  = me.gridMarginColumn
                    }
                    else
                    {
                        .updateFlags(.WordWrap | .AutoHeight)
                        .setTextAlignment(.Left, .Top)
                        .margin.y = me.listNameMarginBefore
                        .margin.w = me.listNameMarginAfter
                    }

                    .style.setFont(me.fontName)
                }

                item.assignLabel(label)
                if parentItem
                {
                    item.filter += " "
                    item.filter = parentItem.filter
                    item.filter += " "
                }

                item.filter += dispName
            }
        }

        // Description
        let dispDesc = Reflection.attributeValue(value, Properties.Description, "desc")
        if dispDesc != null
        {
            let descText = attributeText(dispDesc)
            item.filter += " "
            item.filter += descText
            item.assignDescription(descText)
            if .kind == .Panel and item.label != null
            {
                item.label.toolTip = descText
            }

            if flags.has(.Description)
            {
                if not .isGridLike() and .kind != .Panel
                {
                    with let labelDesc = Label.create(line, "", Math.Rectangle{0, 0, .listContentWidth(), 0})
                    {
                        .updateFlags(.WordWrap | .AutoHeight)
                        .setTextAlignment(.Left, .Top)
                        .margin.w = me.listDescMarginAfter
                        .setText(descText)
                        me.styleListDescription(labelDesc)
                        item.assignDescriptionLabel(labelDesc)
                    }
                }
            }
        }

        return item
    }

    mtd styleListDescription(label: *Label)
        where label.style keeps me
        where ends any FontCache.fonts
        where ends any FontCache.glyphCaches
    {
        let theme = .theme()
        label.style.setFont(theme.createDefaultFontFamily(Math.max(theme.metrics.defaultFontSize, 2) - 1))
        label.style.addStyleSheetColors("label_Text $softText")
    }

    mtd addValue(value: Swag.TypeValue, data: maybe [*] u8, parentItem: maybe *PropertiesItem)
    {
        // The editor registry is the single dispatch for custom representations: the built-in
        // struct editors (Color, the vector family) register here too, and a later registration
        // for the same type overrides them. The matched editor wires its own item.sigRefresh,
        // which refreshItem then drives.
        let reg = findEditor(value.pointedType)
        if reg
        {
            let item = reg.itf.construct(me, value, data, parentItem)
            Swag.assert(item != null)
            item.sigRefresh.call(item)
            return
        }

        // Value
        switch
        {
        case Reflection.isStaticArray(value.pointedType):
            let item           = .addItem(value, data, parentItem)
            let typeArr        = assume cast(*const Swag.TypeInfoArray, value.pointedType)
            let numItemsBefore = .items.count

            var newData = data
            for i in typeArr.count
            {
                let name = Format.toString("%", i)
                var subValue: Swag.TypeValue
                subValue.name        = name.toString()
                subValue.pointedType = typeArr.pointedType
                .addValue(subValue, newData, item)
                newData += typeArr.pointedType.sizeof
            }

            item.numChilds += cast(u32, (.items.count - numItemsBefore))

        case Reflection.isEnum(value.pointedType):
            let typeEnum = assume cast(*const Swag.TypeInfoEnum, value.pointedType)
            .constructEnum(value, typeEnum, data, parentItem)

        case value.pointedType == Core.String:
            .constructDynamicString(value, data, parentItem)

        case Reflection.isString(value.pointedType):
            .constructStaticString(value, data, parentItem)

        case Reflection.isBool(value.pointedType):
            .constructBool(value, data, parentItem)

        case Reflection.isInteger(value.pointedType) or Reflection.isFloat(value.pointedType):
            let typeNative = assume cast(*const Swag.TypeInfoNative, value.pointedType)
            .constructNative(value, typeNative, data, parentItem)

        case value.pointedType == Array:
            .constructArray(value, data, parentItem)

        case Reflection.isStruct(value.pointedType):
            let typeSubStruct = assume cast(*const Swag.TypeInfoStruct, value.pointedType)
            if typeSubStruct.fromGeneric == Array
            {
                .constructArray(value, data, parentItem)
                break
            }

            // A field embedded with 'using' is a flattened namespace in the language; mirror
            // that here and expand its fields inline, without a group row. The parent keeps its
            // own notify interface (the outer struct owns the row tree).
            if value.flags.has(.HasUsing)
            {
                .addStructInternal(typeSubStruct, data, parentItem, bindNotify: false)
                break
            }

            // A plain (non-registered) struct expands inline into one row per field. Custom
            // struct editors (Color, the vector family, ...) are handled by the editor registry
            // at the top of this method and never reach here.
            parentItem!.flags.add(.NoSeparator | .NoFocus)
            let item = .addItem(value, data, parentItem)
            item.flags.add(.Group)
            let numItemsBefore = .items.count
            .addStructInternal(typeSubStruct, data, item)
            item.numChilds = cast(u32, (.items.count - numItemsBefore))
            .finishGroup(item, numItemsBefore - 1)
        }
    }

    mtd addStructInternal(typeStruct: *const Swag.TypeInfoStruct, addr: maybe [*] u8, parentItem: maybe *PropertiesItem, bindNotify = true)
    {
        var newParent = parentItem

        // If the struct has implemented the notify interface, store it
        if parentItem and bindNotify
        {
            parentItem.ntfyItf = Swag.makeInterface(addr, typeStruct, IPropertyNotify)
        }

        // Currently open category path (nested subgroups). Each entry pairs a "/"-split name segment
        // with the header row created for it, so consecutive fields sharing a common prefix reuse the
        // same headers instead of recreating them.
        var categPath: Array!{struct { name: maybe string, item: maybe *PropertiesItem }}

        // Walk order: declaration order, except when 'usingFieldsLast' pushes the 'using' base
        // structs after the struct's own fields — a derived type then edits its most specific
        // fields first even though the language forces the base to be declared first.
        var walkOrder: Array!{u64}
        let tsFields = unwrap typeStruct.fields
        for i in typeStruct.fields.count
        {
            if not .usingFieldsLast or not tsFields[i].flags.has(.HasUsing)
            {
                walkOrder.add(i)
            }
        }

        if .usingFieldsLast
        {
            for i in typeStruct.fields.count
            {
                if tsFields[i].flags.has(.HasUsing)
                {
                    walkOrder.add(i)
                }
            }
        }

        // A presentation dependency moves only the reflected row. Keeping the declaration intact
        // is essential for structures whose field order is also their persisted binary schema.
        for fieldIdx in typeStruct.fields.count
        {
            let after = Reflection.attributeValue(ref tsFields[fieldIdx], Properties.After, "field")
            if after == null
            {
                continue
            }

            let afterName = attributeString(after)
            var curPos    = Swag.U64.Max
            var afterPos  = Swag.U64.Max
            for value, pos in walkOrder
            {
                if value == fieldIdx
                {
                    curPos = pos
                }

                if tsFields[value].name() == afterName
                {
                    afterPos = pos
                }
            }

            if curPos == Swag.U64.Max or afterPos == Swag.U64.Max or curPos == afterPos
            {
                continue
            }

            walkOrder.removeAtOrdered(curPos)
            if curPos < afterPos
            {
                afterPos -= 1
            }

            walkOrder.insertAt(afterPos + 1, fieldIdx)
        }

        for idx in walkOrder
        {
            let value = tsFields[idx].toValue()

            if Reflection.hasAttribute(value, Properties.Hidden)
            {
                continue
            }

            // Opt-in mode (see addStructMulti 'onlyNamed'): a field participates only when it
            // carries an explicit display name. 'using' struct fields always recurse — their own
            // fields decide for themselves.
            if .buildOnlyNamed and
               not value.flags.has(.HasUsing) and
               not Reflection.hasAttribute(value, Properties.Name)
            {
                continue
            }

            // Category / nested subgroups
            let subCateg = Reflection.attributeValue(value, Properties.Category, "name")
            if subCateg != null
            {
                let segs = Tokenize.split(attributeString(subCateg), "/")

                // Keep the headers shared with the previously open path (longest common prefix),
                // drop the diverging tail, then create only the new segments.
                var common = 0_u64
                while common < categPath.count and
                      common < segs.count and
                      categPath[common].name == segs[common]
                {
                    common += 1
                }

                categPath.truncate(common)

                // Consecutive fields sharing the same category leave no new segment to
                // create (common == segs.count); an empty 'until' range is a safety
                // error, so guard the loop.
                if common < segs.count
                {
                    for i in common until segs.count
                    {
                        let parentForCateg = not categPath.isEmpty() ? categPath[categPath.count - 1].item : parentItem
                        let citem = .addCategoryHeader(segs[i], parentForCateg)
                        categPath.add({name: segs[i], item: citem})
                    }
                }

                newParent = not categPath.isEmpty() ? categPath[categPath.count - 1].item : parentItem
            }

            // A used structure files its settings under categories of its own, beside those of
            // this one, never inside the category opened last; one of the same name goes on with
            // it (see addCategoryHeader).
            if value.flags.has(.HasUsing) and subCateg == null
            {
                categPath.clear()
                newParent = parentItem
            }

            // Decorators (Space / Header / HelpBox) go above the field, under the same parent so
            // they collapse with their category. Count them together with the field's own rows so
            // every open category shows a disclosure and hides its whole block when collapsed.
            let numItemsBefore = .items.count
            .addDecorators(value, newParent)
            .addValue(value, addr + value.offset, newParent)

            let added = cast(u32, (.items.count - numItemsBefore))
            for ref c in categPath
            {
                c.item!.numChilds += added
            }
        }
    }

    // Appends a thin horizontal separator row, drawn like a panel category divider, and returns it.
    //
    // A host appending its own rows with [[Gui.Properties.addItem]] after the generated content
    // separates them with it, then calls [[Gui.Properties.endAppendRows]]. `name` feeds the notify
    // visibility dispatch and the filter.
    public mtd addSeparator(name: maybe string = null, parentItem: maybe *PropertiesItem = null)->*PropertiesItem
    {
        let v         = Swag.TypeValue{name: name}
        with let item = .addItem(v, null, parentItem, 1, .None)
        {
            .flags.add(.NoSeparator | .NoFocus)
            .line.margin.y        = 15
            .line.margin.w        = 8
            .line.backgroundStyle = .Dialog
        }

        return item
    }

    // Updates visibility, layout, and the scroll size after rows were appended outside the reflection build.
    //
    // Call it once after the [[Gui.Properties.addItem]] and [[Gui.Properties.addSeparator]] calls.
    public mtd endAppendRows()
    {
        .updateStates()
    }

    // Create one category/subgroup header row under 'parentForCateg', named by the segment its
    // Category attribute declares. A top-level category (whose parent is the section, not another
    // category) stays at level 0 like a full-width divider; a category nested under another keeps
    // addItem's level (parent + 1) so it and its fields indent one step further.
    //
    // The row keeps the declared segment as its identity — a host looks a category up by the name
    // it wrote, and the nested-path matching in addStructInternal compares against it — so only
    // the header shown to the reader goes through the text resolver.
    mtd addCategoryHeader(name: maybe string, parentForCateg: maybe *PropertiesItem)->*PropertiesItem
    {
        // A top-level category named like the one opened last goes on with it: a structure and
        // the one it uses can both file settings under STROKE, read as one group.
        let topLevel = not parentForCateg or not parentForCateg.flags.has(.Category)
        if topLevel and
           .lastCategory and
           .lastCategory.typeValue.name == name and
           .items.count and
           .lastCategoryIsOpen()
        {
            return .lastCategory
        }

        let v    = Swag.TypeValue{name: name}
        let item = .addItem(v, null, parentForCateg)
        item.label.setText(String.from(resolveText(name orelse "")).toUpper(.Unicode))
        item.label.style.setFont(ref .fontCategory)
        item.label.style.addStyleSheetColors("label_Text $faintText")
        item.label.setLetterSpacing(.themeMetrics().sectionLabel_LetterSpacing)
        item.flags.add(.Category | .NoSeparator | .Expanded | .NoFocus)
        if .kind == .Condensed
        {
            item.line.margin.y = .themeMetrics().property_ControlInset
        }

        if not parentForCateg!.flags.has(.Category)
        {
            item.level = 0
        }

        // The rows of a dynamic array come and go: a category among them leads nowhere for long.
        if not isInDynamicArray(item)
        {
            .sections.add({item, lvl: 1})
            if topLevel
            {
                .lastCategory = item
            }
        }

        return item
    }

    // Reports whether `item` stands under an array that can grow or shrink.
    func isInDynamicArray(item: *PropertiesItem)->bool
    {
        var scan = item.parent
        while scan
        {
            if Reflection.isDynamicArray(scan.type)
            {
                return true
            }

            scan = scan.parent
        }

        return false
    }

    // Reports whether no other top-level category opened since the last one, so rows added now
    // still stand under it.
    mtd lastCategoryIsOpen()->bool
    {
        for i in reversed(.items.count)
        {
            let it = unwrap .items[i]
            if it == .lastCategory
            {
                return true
            }

            if it.flags.has(.Category) and it.level == 0
            {
                return false
            }
        }

        return false
    }

    // Inject the decorator rows declared on 'value' (Space, Header, HelpBox) above the field, in a
    // fixed visual order. Grid modes only — list mode already stacks its own per-row description.
    mtd addDecorators(value: Swag.TypeValue, parentItem: maybe *PropertiesItem)
    {
        if not .isGridLike()
        {
            return
        }

        if let space = Reflection.attributeValue(value, .Gap, "size")
        {
            discard .addSpacerRow(parentItem, assume cast (s32, space))
        }

        if let header = Reflection.attributeValue(value, .Heading, "text")
        {
            discard .addHeaderRow(attributeText(header), parentItem)
        }

        if let help = Reflection.attributeValue(value, .HelpBox, "text")
        {
            discard .addNoteRow(attributeText(help), parentItem)
        }
    }

    // A blank vertical gap ('size' px). It paints nothing (paintBackItem short-circuits on .Spacer).
    mtd addSpacerRow(parentItem: maybe *PropertiesItem, size: s32)->*PropertiesItem
    {
        with let item = .addItem({}, null, parentItem, cast(f32, size), .None)
        {
            .level = parentItem!.level
            .flags.add(.Spacer | .NoSeparator | .NoFocus)
        }

        return item
    }

    // A non-collapsible bold divider label spanning the row (Unity [Header]-style), aligned with the
    // sibling fields it introduces.
    mtd addHeaderRow(text: maybe string, parentItem: maybe *PropertiesItem)->*PropertiesItem
    {
        let v         = Swag.TypeValue{name: text}
        with let item = .addItem(v, null, parentItem)
        {
            if .label != null
            {
                .label.style.setFont(ref me.fontCategory)
            }

            .level = parentItem!.level
            .flags.add(.Header | .NoSeparator | .NoFocus)
        }

        return item
    }

    // An informational note spanning the row, styled like the info validation bar (icon + text on a
    // soft info background). The bar is painted by paintBackItem on the .Note flag; the label drawn
    // on top carries the icon and text.
    mtd addNoteRow(text: maybe string, parentItem: maybe *PropertiesItem)->*PropertiesItem
    {
        let item = .addItem({}, null, parentItem, 0, .None)
        item.level = parentItem!.level
        item.flags.add(.Note | .NoSeparator | .NoFocus)

        with let lbl = Label.create(item.line, text, Math.Rectangle{0, 0, .position.width, item.line.position.height})
        {
            .setTextAlignment(.Left, .Center)
            .setIconHorizontalAlignment(.Left)
            .setIconPadding(Math.Vector4{(me.valBarGlyphWidth - me.valBarIconSize) * 0.5, 0, 0, 0})
            .setTextPadding(Math.Vector4{me.valBarGlyphWidth, 0, me.valBarPaddingX, 0})
            .dockStyle = .Center
        }

        item.assignLabel(lbl)

        // Icon + colors come from the theme and are re-applied on a theme switch (applyNoteVisual),
        // exactly like the validation bar — a plain Label color field does not follow the theme, so
        // baking it here would keep the build-time theme's color (wrong on the first paint / after a
        // theme change).
        .applyNoteVisual(item)
        return item
    }
}
