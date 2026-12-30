using Core

// Returns the shortest fixed-point text that reads back as `value`.
//
// Formatting widens an `f32` to `f64` first, which writes the binary error of the narrower type:
// 0.05 would show as 0.05000000074505806.
internal func f32Text(value: f32)->String
{
    for digits in 13
    {
        var spec: String = "%{f"
        spec += Format.toString("%", digits)
        spec += "}"
        let text = Format.toString(spec.toString(), value)
        let back = catch StrConv.toF32(text.toString()) orelse Swag.F32.NaN
        if back == value
        {
            return text
        }
    }

    return Format.toString("%", value)
}

internal impl Properties
{
    mtd refreshNative(item: *PropertiesItem)
    {
        let typeNative = assume cast(*const Swag.TypeInfoNative, item.typeValue.pointedType)
        let data       = item.data

        if item.sliderBox != null
        {
            #[Swag.Mixin]
            func setEd!{T}()
            {
                let p = cast(*T, unwrap data)
                item.sliderBox.setValue(cast(f32, deref p), notify: false)
            }

            item.sliderBox.invalidate()
            switch typeNative.nativeKind
            {
            case .U8:  setEd!{u8}()
            case .U16: setEd!{u16}()
            case .U32: setEd!{u32}()
            case .U64: setEd!{u64}()
            case .S8:  setEd!{s8}()
            case .S16: setEd!{s16}()
            case .S32: setEd!{s32}()
            case .S64: setEd!{s64}()
            case .F32: setEd!{f32}()
            case .F64: setEd!{f64}()
            default:   break
            }

            .setEditMixed(item, item.sliderBox.edit, short: true)
        }
        else if item.editBox != null
        {
            #[Swag.Mixin]
            func setEd!{T}()
            {
                let p = cast(*T, unwrap data)
                #static if T == f32
                {
                    item.editBox.setText(f32Text(deref p))
                }
                else
                {
                    item.editBox.setText(Format.toString("%", deref p))
                }
            }

            item.editBox.invalidate()
            switch typeNative.nativeKind
            {
            case .U8:  setEd!{u8}()
            case .U16: setEd!{u16}()
            case .U32: setEd!{u32}()
            case .U64: setEd!{u64}()
            case .S8:  setEd!{s8}()
            case .S16: setEd!{s16}()
            case .S32: setEd!{s32}()
            case .S64: setEd!{s64}()
            case .F32: setEd!{f32}()
            case .F64: setEd!{f64}()
            default:   break
            }

            .setEditMixed(item, item.editBox)
        }
    }

    mtd validateNative(item: *PropertiesItem)
    {
        let typeNative = assume cast(*const Swag.TypeInfoNative, item.typeValue.pointedType)
        let data       = item.data

        if item.sliderBox != null
        {
            #[Swag.Mixin]
            func setEd!{T}()
            {
                var p = cast(*T, unwrap data)
                deref p = cast(T, item.sliderBox.slider.value())
            }

            switch typeNative.nativeKind
            {
            case .U8:  setEd!{u8}()
            case .U16: setEd!{u16}()
            case .U32: setEd!{u32}()
            case .U64: setEd!{u64}()
            case .S8:  setEd!{s8}()
            case .S16: setEd!{s16}()
            case .S32: setEd!{s32}()
            case .S64: setEd!{s64}()
            case .F32: setEd!{f32}()
            case .F64: setEd!{f64}()
            default:   break
            }
        }
        else if item.editBox != null
        {
            #[Swag.Mixin]
            func setEd!{T}()
            {
                var p = cast(*T, unwrap data)
                deref p = catch StrConv.toNum!{T}(txt) orelse 0
            }

            let txt = item.editBox.text()
            switch typeNative.nativeKind
            {
            case .U8:  setEd!{u8}()
            case .U16: setEd!{u16}()
            case .U32: setEd!{u32}()
            case .U64: setEd!{u64}()
            case .S8:  setEd!{s8}()
            case .S16: setEd!{s16}()
            case .S32: setEd!{s32}()
            case .S64: setEd!{s64}()
            case .F32: setEd!{f32}()
            case .F64: setEd!{f64}()
            default:   break
            }
        }

        .commitItemChange(item)
    }

    // Panel row: a full-width self-labeled composite (labeled slider or labeled edit box)
    mtd constructNativePanel(item: *PropertiesItem, value: Swag.TypeValue, typeNative: *const Swag.TypeInfoNative)
    {
        var dispName = itemDisplayName(value)

        if Reflection.hasAttribute(value, .SliderMinMax)
        {
            // The name reads from the leading edge, as every name of a panel does, and its
            // changed mark follows it.
            with let slider = SliderCtrl.create(item.line, dispName.toString())
            {
                .anchorStyle = .Right
                .label.setTextAlignment(.Left, .Center)

                // Enough for a 3-4 digit value plus a unit; a bigger box would eat the track.
                .setLayoutMetrics(60, 64)
                .setAutomaticValueWidth(false)
            }

            item.assignSliderBox(slider)

            let unit = Reflection.attributeValue(value, .Unit, "value")
            if unit != null
            {
                slider.edit.setUnit(attributeText(unit))
            }

            let minV = assume cast (f32, unwrap Reflection.attributeValue(value, .SliderMinMax, "min"))
            let maxV = assume cast (f32, unwrap Reflection.attributeValue(value, .SliderMinMax, "max"))

            // Whole bounds read as an integer slider (no trailing decimals), even for a
            // float field whose values are conceptually whole (a size, an angle...). A span of one
            // unit or less is a fraction, never a count: an opacity from 0 to 1 has whole bounds,
            // and read as an integer it showed 0 for every value under 1.
            let whole = minV == Math.floor(minV) and maxV == Math.floor(maxV) and maxV - minV > 1

            switch typeNative.nativeKind
            {
            case .U8, .U16, .U32, .U64:
                slider.setUnsignedBounds(cast(u64, minV), cast(u64, maxV))

            case .S8, .S16, .S32, .S64:
                slider.setSignedBounds(cast(s64, minV), cast(s64, maxV))

            case .F32, .F64:
                if whole
                {
                    slider.setSignedBounds(cast(s64, minV), cast(s64, maxV))
                }
                else
                {
                    slider.setFloatBounds(minV, maxV)
                }

            default:
                break
            }

            return
        }

        with let ctrl = EditCtrl.create(item.line, dispName.toString(), "", flags: .ReleaseFocusOnEnterOrEscape)
        {
            .anchorStyle = .Right
            .setLayoutMetrics(.labelWidth, 0)
            .label.setTextHorizontalAlignment(.Left)
        }

        let unit = Reflection.attributeValue(value, .Unit, "value")
        if unit != null
        {
            ctrl.edit.setUnit(attributeText(unit))
        }

        item.assignEditBox(ctrl.edit)

        var minV, maxV: s64
        var hasMinMax = false
        if Reflection.hasAttribute(value, .MinMax)
        {
            hasMinMax = true
            minV      = assume cast (s64, unwrap Reflection.attributeValue(value, .MinMax, "min"))
            maxV      = assume cast (s64, unwrap Reflection.attributeValue(value, .MinMax, "max"))
        }

        switch typeNative.nativeKind
        {
        case .U8, .U16, .U32, .U64:
            if not hasMinMax
            {
                ctrl.edit.setUnsignedIntegerRange()
            }
            else
            {
                ctrl.edit.setUnsignedIntegerRange(cast(u64, minV), cast(u64, maxV))
            }

        case .S8, .S16, .S32, .S64:
            if not hasMinMax
            {
                ctrl.edit.setSignedIntegerRange()
            }
            else
            {
                ctrl.edit.setSignedIntegerRange(cast(s64, minV), cast(s64, maxV))
            }

        case .F32, .F64:
            if not hasMinMax
            {
                ctrl.edit.setFloatingPointRange()
            }
            else
            {
                ctrl.edit.setFloatingPointRange(cast(f64, minV), cast(f64, maxV))
            }

        default:
            break
        }
    }

    mtd constructNative(value: Swag.TypeValue, typeNative: *const Swag.TypeInfoNative, data: maybe *u8, parentItem: maybe *PropertiesItem)
    {
        let item = .addItem(value, data, parentItem)

        if .kind == .Panel
        {
            if item.label != null
            {
                item.label.hide()
            }

            .constructNativePanel(item, value, typeNative)
        }
        else if Reflection.hasAttribute(value, .SliderMinMax)
        {
            var editWidth = cast(f32, Reflection.attributeValue(value, me.EditSize, "size", me.editorWidth))
            if not me.isGridLike()
            {
                editWidth = me.listContentWidthFromUseful(editWidth)
            }

            with let slider = SliderCtrl.create(item.line, null)
            {
                .setLayoutMetrics(0, .valueWidth, .spacing)
                .maxSize.x = editWidth
                if me.isGridLike()
                {
                    .dockStyle = .CenterKeepSizeVert
                }
                else
                {
                    // Fixed edit width: an anchored width would drift with the resize
                    // history and break the right-edge alignment across editors
                    .preferredSize.x = editWidth
                }
            }

            me.adaptCondensedControl(slider)
            me.flattenCondensedEdit(slider.edit)
            item.assignSliderBox(slider)

            let unit = Reflection.attributeValue(value, .Unit, "value")
            if unit != null
            {
                slider.edit.setUnit(attributeText(unit))
            }

            let minV = assume cast (f32, unwrap Reflection.attributeValue(value, .SliderMinMax, "min"))
            let maxV = assume cast (f32, unwrap Reflection.attributeValue(value, .SliderMinMax, "max"))

            switch typeNative.nativeKind
            {
            case .U8, .U16, .U32, .U64: slider.setUnsignedBounds(cast(u64, minV), cast(u64, maxV))
            case .S8, .S16, .S32, .S64: slider.setSignedBounds(cast(s64, minV), cast(s64, maxV))
            case .F32, .F64:            slider.setFloatBounds(minV, maxV)
            default:                    break
            }
        }
        else
        {
            let unit      = Reflection.attributeValue(value, .Unit, "value")
            var editWidth = cast(f32, Reflection.attributeValue(value, me.EditSize, "size", me.editorWidth))
            if not me.isGridLike()
            {
                editWidth = me.listContentWidthFromUseful(editWidth)
            }

            with let ed = EditBox.create(item.line, value.name)
            {
                if unit != null
                {
                    .setUnit(attributeText(unit))
                }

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

            me.adaptCondensedControl(ed)
            me.flattenCondensedEdit(ed)

            var minV, maxV: s64
            var hasMinMax = false
            if Reflection.hasAttribute(value, .MinMax)
            {
                hasMinMax = true
                minV      = assume cast (s64, unwrap Reflection.attributeValue(value, .MinMax, "min"))
                maxV      = assume cast (s64, unwrap Reflection.attributeValue(value, .MinMax, "max"))
            }

            item.assignEditBox(ed)
            switch typeNative.nativeKind
            {
            case .U8:
                if not hasMinMax
                {
                    ed.setUnsignedIntegerRange(Swag.U8.Min, Swag.U8.Max)
                }
                else
                {
                    ed.setUnsignedIntegerRange(cast(u64, minV), cast(u64, maxV))
                }

            case .U16:
                if not hasMinMax
                {
                    ed.setUnsignedIntegerRange(Swag.U16.Min, Swag.U16.Max)
                }
                else
                {
                    ed.setUnsignedIntegerRange(cast(u64, minV), cast(u64, maxV))
                }

            case .U32:
                if not hasMinMax
                {
                    ed.setUnsignedIntegerRange(Swag.U32.Min, Swag.U32.Max)
                }
                else
                {
                    ed.setUnsignedIntegerRange(cast(u64, minV), cast(u64, maxV))
                }

            case .U64:
                if not hasMinMax
                {
                    ed.setUnsignedIntegerRange(Swag.U64.Min, Swag.U64.Max)
                }
                else
                {
                    ed.setUnsignedIntegerRange(cast(u64, minV), cast(u64, maxV))
                }

            case .S8:
                if not hasMinMax
                {
                    ed.setSignedIntegerRange(Swag.S8.Min, Swag.S8.Max)
                }
                else
                {
                    ed.setSignedIntegerRange(cast(s64, minV), cast(s64, maxV))
                }

            case .S16:
                if not hasMinMax
                {
                    ed.setSignedIntegerRange(Swag.S16.Min, Swag.S16.Max)
                }
                else
                {
                    ed.setSignedIntegerRange(cast(s64, minV), cast(s64, maxV))
                }

            case .S32:
                if not hasMinMax
                {
                    ed.setSignedIntegerRange(Swag.S32.Min, Swag.S32.Max)
                }
                else
                {
                    ed.setSignedIntegerRange(cast(s64, minV), cast(s64, maxV))
                }

            case .S64:
                if not hasMinMax
                {
                    ed.setSignedIntegerRange(Swag.S64.Min, Swag.S64.Max)
                }
                else
                {
                    ed.setSignedIntegerRange(cast(s64, minV), cast(s64, maxV))
                }

            case .F32, .F64:
                if not hasMinMax
                {
                    ed.setFloatingPointRange()
                }
                else
                {
                    ed.setFloatingPointRange(cast(f64, minV), cast(f64, maxV))
                }

            default:
                break
            }
        }

        .refreshNative(item)

        if item.sliderBox != null
        {
            item.sliderBox.sigChanged += func|prop = me, item|(_) { prop.validateNative(item) }

            // Coalesce the whole drag into one undo command (see recordUndo)
            item.sliderBox.slider.sigStartChange += func|prop = me, item|(_) { prop.beginItemDrag(item) }
            item.sliderBox.slider.sigEndChange   += func|prop = me|(_) { prop.endItemDrag() }
        }
        else if item.editBox != null
        {
            item.editBox.sigCommitted += func|prop = me, item|(ed)
            {
                if ed.isValid()
                {
                    prop.validateNative(item)
                }
                else
                {
                    ed.restoreOriginalText()
                }
            }
        }
    }
}
