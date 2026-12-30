using Core, Core.Math, Pixel

internal impl Properties
{
    mtd constructVector(value: Swag.TypeValue, typeStruct: *const Swag.TypeInfoStruct, data: maybe [*] u8, parentItem: *PropertiesItem)->*PropertiesItem
    {
        // Custom struct editors keep the container row separator-less, like the inline-struct
        // path in addValue does (the registry path bypasses that, so replicate it here).
        parentItem.flags.add(.NoSeparator | .NoFocus)

        let item = .addItem(value, data, parentItem)
        item.selfPropagate = true     // each component box writes every instance itself
        var width = .position.width
        if not .isGridLike()
        {
            width = cast(f32, Reflection.attributeValue(value, .EditSize, "size", .editorWidth))
            width = .listContentWidthFromUseful(width)
        }

        let line = Wnd.create!{Wnd}(item.line, Math.Rectangle{0, 0, width, .themeMetrics().editBox_Height})
        if not .isGridLike()
        {
            line.maxSize.x = width
        }

        // Grid rows center the field row vertically in the cell; list rows stack it
        // under the name label, capped at the edit width by maxSize (an anchored width
        // would drift with the resize history).
        if .isGridLike()
        {
            line.dockStyle = .CenterKeepSizeVert
        }

        .adaptCondensedControl(line)

        for v in typeStruct.fields
        {
            let dataField   = cast(*f32, unwrap (data + v.offset))
            let fieldOffset = cast(u64, v.offset)

            // The axis is written faint inside its field, before the value, as the property
            // pictures put it, rather than standing as a word of its own between two boxes.
            with let ed = EditBox.create(line, "", Math.Rectangle{0, 0, item.line.position.height * 2.5})
            {
                .dockStyle = .Left
                .margin.z  = .themeMetrics().property_FieldGap
                .setPrefix(v.name()![0 to 0])
                .setFloatingPointRange()
                .sigCommitted += func|prop = me, item, fieldOffset|(ed)
                {
                    if not prop.takesEdit(ed, prop.subFieldIsMixed(item, fieldOffset, #sizeof(f32)))
                    {
                        return
                    }

                    // Write this component into every edited instance, leaving the others.
                    prop.writeFloatComponent(item, fieldOffset, catch StrConv.toF32(ed.text()) orelse 0)
                    prop.commitItemChange(item)
                }
            }

            me.flattenCondensedEdit(ed)

            item.sigRefresh += func|prop = me, ed, dataField, fieldOffset|(item)
            {
                ed.setText(f32Text(deref dataField))
                prop.setEditMixedSub(item, ed, fieldOffset, #sizeof(f32))
            }
        }

        return item
    }
}

// The built-in editor for the whole vector family. A single IPropertyEditor whose canEdit
// claims five related types — exactly the family-matching a type-keyed map could not express.
// constructVector only needs the field type's struct layout, which is value.pointedType, so the
// same editor serves them all.
internal struct VectorEditor {}

internal impl IPropertyEditor for VectorEditor
{
    mtd impl canEdit(type: maybe typeinfo)->bool
    {
        return type == Math.Vector2 or
               type == Math.Vector3 or
               type == Math.Vector4 or
               type == Math.Point or
               type == Math.Rectangle
    }

    mtd impl construct(list: *Properties, value: Swag.TypeValue, data: maybe [*] u8, parent: maybe *PropertiesItem)->*PropertiesItem => list.constructVector(value, assume cast(*const Swag.TypeInfoStruct, value.pointedType), data, unwrap parent)
}

#init
{
    Properties.registerEditor!{VectorEditor}()
}
