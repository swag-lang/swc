using Core, Gui, Pixel, Swag

// The edit an undo step records, which decides the fields of `Undo` it uses.
enum UndoKind
{
    MoveBaseForm
    MoveCapture
    OffsetSelection
    MoveToFront
    MoveToBack
    MoveForward
    MoveBackward
    AlignLeft
    AlignCenter
    AlignRight
    AlignTop
    AlignMiddle
    AlignBottom
    MovePoint
    CreateForm
    DeleteSelection
    SetTypedValue
    ResetRotation
    SetFormFromModel
    SetText
    SetFont
    SetFontStyle
    Flatten
    FlattenAll
    RestoreOrg
    SetImage
    SetImageInside
    Group
    Ungroup
    SetTimeSpan
    SetTrim
}

// Editable text lives on FormText and (reusing it) FormCallout. The SetText undo
// treats both uniformly through these helpers instead of special-casing each type.
func formEditableText(f: IForm)->maybe *String
{
    switch f
    {
    case FormText as b:    return ref b.text
    case FormCallout as b: return ref b.text
    }

    return null
}

func formEditableTextDirty(f: IForm)
{
    if f is FormText as text
    {
        text.isDirty = true
    }
}

// Font name/style also live on both FormText and FormCallout; the SetFont/SetFontStyle
// undos operate on either through these helpers.
func formFontNamePtr(f: IForm)->maybe *String
{
    switch f
    {
    case FormText as b:    return ref b.fontName
    case FormCallout as b: return ref b.fontName
    }

    return null
}

func formFontStylePtr(f: IForm)->maybe *FontFamilyStyle
{
    switch f
    {
    case FormText as b:    return ref b.fontStyle
    case FormCallout as b: return ref b.fontStyle
    }

    return null
}

// FormText caches its glyph face and must be told the font changed; FormCallout rebuilds
// its render form from live fields each paint, so it needs no explicit flag here.
func formFontDirty(f: IForm)
{
    if f is FormText as text
    {
        text.isDirtyFont = true
    }
}

// One undoable edit of a capture: its kind, the selection it applied to, and the values before
// and after it. Each kind fills only the fields it needs.
struct Undo
{
    kind:     UndoKind
    capture:  maybe *Capture
    baseForm: maybe IForm

    selection: Array!{u64}

    toFreeForms: Array!{IForm}
    oldForms:    Array!{IForm}
    oldS32:      Array!{s32}
    oldU32:      Array!{u32}
    oldForm:     Array!{*BaseForm}
    oldText:     Array!{String}
    oldImage:    Array!{Image}
    oldImg:      Image
    oldImagePos: Math.Point

    newSizeX:    s32
    newSizeY:    s32
    newPosX:     s32
    newPosY:     s32
    newImg:      Image
    newImagePos: Math.Point

    minP:      s32
    maxP:      s32
    pointIdx:  u32
    valU32:    u32
    valRef:    maybe *const Swag.TypeField
    mdlType:   maybe typeinfo
    mdlValue:  maybe *BaseForm
    text:      String
    fontStyle: FontFamilyStyle

    // Group/Ungroup: `groupId` is the fresh id a Group prepends to each member;
    // `oldGroups` is the per-selection front id an Ungroup pops (0 = was ungrouped),
    // saved so undo can prepend it back.
    groupId:   u64
    oldGroups: Array!{u64}

    // SetTimeSpan: the time the span starts (`spanStart`) or ends at, or `spanClear` to show the
    // forms for the whole capture; `oldSpans` holds each form's start and end, in pairs.
    spanTime:  u64
    spanStart: bool
    spanClear: bool
    oldSpans:  Array!{u64}

    // SetTrim: the kept part of the recording after the edit, and before it.
    trimIn:     u64
    trimOut:    u64
    oldTrimIn:  u64
    oldTrimOut: u64
}

// Undo is a command of the generic gui UndoManager (owned by Capture): redo re-applies the
// action, undo reverts it. The per-kind logic lives in doIt/undoIt below.
impl IUndoCommand for Undo
{
    mtd impl redo()
    {
        .doIt()
    }

    mtd impl undo()
    {
        .undoIt()
    }
}

impl Undo
{
    // Marks the retained form renderings this command's replay changed (see FormCache).
    //
    // Pure translations, rotations, reorderings, and grouping keep their pixels. Everything that
    // changes what a form paints re-renders it — and the image forms bake the capture
    // pixels under them, so a move re-renders those it moved, and a background change
    // re-renders them all.
    mtd invalidateFormCaches()
    {
        let capture = unwrap .capture
        switch .kind
        {
        case .MoveBaseForm:
            if .newSizeX != 0 or .newSizeY != 0 or Swag.kindOf(unwrap .baseForm) == FormImage
            {
                capture.invalidateFormCache(unwrap .baseForm)
            }

        case .MovePoint:
            capture.invalidateFormCache(unwrap .baseForm)

        case .OffsetSelection, .AlignLeft, .AlignCenter,
             .AlignRight, .AlignTop, .AlignMiddle, .AlignBottom:
            foreachSelected!{FormImage}(capture, .selection)
            {
                capture.invalidateFormCache(itf)
            }

        case .SetTypedValue, .SetFormFromModel, .SetText, .SetFont,
             .SetFontStyle, .SetImageInside:

            // The retained layers are upright and turned as they are drawn.
            if .kind == .SetTypedValue and .valRef!.name() == #nameof(BaseForm.rotate)
            {
                break
            }

            foreachSelected!{BaseForm}(capture, .selection)
            {
                capture.invalidateFormCache(itf)
            }

        case .SetImage, .RestoreOrg, .Flatten, .FlattenAll:
            capture.invalidateImageFormCaches()

        case .MoveCapture, .MoveToFront, .MoveToBack, .MoveForward, .MoveBackward, .CreateForm,
             .DeleteSelection, .Group, .Ungroup, .SetTimeSpan, .SetTrim, .ResetRotation:
            break
        }
    }

    mtd opDrop()
    {
        Capture.freeForms(.toFreeForms)

        if .kind == .SetFormFromModel
        {
            if let value = .mdlValue
            {
                let view = assume cast(IForm, value)
                Memory.delete(view.buffer, Swag.kindOf(view))
            }

            for f in .oldForm
            {
                let view = assume cast(IForm, f)
                Memory.delete(view.buffer, Swag.kindOf(view))
            }
        }
    }

    mtd acceptsType(type: typeinfo)->bool
    {
        if .mdlType == null
        {
            return true
        }

        let mdlType = .mdlType orelse type
        return mdlType == type or (mdlType == FormLine and type == FormArrow)
    }

    // Saves what the command will change, before it runs for the first time.
    mtd init()
    {
        let capture = unwrap .capture
        switch .kind
        {
        case .RestoreOrg:
            .oldImagePos = capture.backImagePos
            .oldImg      = capture.backImg
            .oldForms    = capture.forms
            .oldS32.add(capture.width)
            .oldS32.add(capture.height)

        case .Flatten:
            .selection   = capture.selection
            .oldImg      = capture.backImg
            .oldImagePos = capture.backImagePos
            .oldForms    = capture.forms

        case .FlattenAll:
            .oldImg      = capture.backImg
            .oldImagePos = capture.backImagePos
            .oldForms    = capture.forms

        case .SetImage:
            .oldImg      = capture.backImg
            .oldImagePos = capture.backImagePos

        case .SetImageInside:
            .selection = capture.selection
            foreachSelected!{FormImage}(capture, .selection)
            {
                if form.kind != .Image
                {
                    continue
                }

                .oldImage.add(form.image)
            }

        case .Group:
            .selection = capture.selection
            .groupId   = capture.newGroupId()

        case .Ungroup:
            .selection = capture.selection
            foreachSelected!{BaseForm}(capture, .selection)
            {
                .oldGroups.add(Capture.formOuterGroup(itf))
            }

        case .SetText:
            .selection = capture.selection
            foreachSelected!{BaseForm}(capture, .selection)
            {
                let t = formEditableText(itf)
                if not t
                {
                    continue
                }

                .oldText.add(deref t)
            }

        case .SetFont:
            .selection = capture.selection
            foreachSelected!{BaseForm}(capture, .selection)
            {
                let np = formFontNamePtr(itf)
                let sp = formFontStylePtr(itf)
                if not np
                {
                    continue
                }

                .oldText.add(deref np)
                .oldU32.add(cast(u32, deref unwrap sp))
            }

        case .SetFontStyle:
            .selection = capture.selection
            foreachSelected!{BaseForm}(capture, .selection)
            {
                let sp = formFontStylePtr(itf)
                if not sp
                {
                    continue
                }

                .oldU32.add(cast(u32, deref sp))
            }

        case .SetFormFromModel:
            .selection = capture.selection
            foreachSelected!{BaseForm}(capture, .selection)
            {
                if not .acceptsType(Swag.kindOf(itf))
                {
                    continue
                }

                let mdlType         = .mdlType orelse #typeof(FormShape)
                let storage         = Memory.new(mdlType)
                let view            = unwrap Swag.makeInterface(storage, mdlType, IForm)
                let save: *BaseForm = view
                itf.copy(save, form)
                .oldForm.add(save)
            }

        case .AlignLeft, .AlignCenter, .AlignRight, .AlignTop, .AlignMiddle, .AlignBottom:
            let horz = .kind == .AlignLeft or .kind == .AlignCenter or .kind == .AlignRight
            .selection = capture.selection
            .minP      = Swag.S32.Max
            .maxP      = Swag.S32.Min
            .oldS32.reserve(.selection.count)
            foreachSelected!{BaseForm}(capture, .selection)
            {
                let r = itf.boundRect()

                var pos, size: s32
                if horz
                {
                    pos  = cast(s32, r.x)
                    size = cast(s32, r.width)
                }
                else
                {
                    pos  = cast(s32, r.y)
                    size = cast(s32, r.height)
                }

                .oldS32.add(pos)
                .minP = Math.min(.minP, pos)
                .maxP = Math.max(.maxP, pos + size)
            }

        case .OffsetSelection:
            .selection = capture.selection

        case .SetTypedValue:
            .selection = capture.selection
            foreachSelected!{BaseForm}(capture, .selection)
            {
                if not .acceptsType(Swag.kindOf(itf))
                {
                    continue
                }

                var val: u32
                Reflection.readFieldValue(ref val, .valRef, form)
                .oldU32.add(val)
            }

        case .SetTimeSpan:
            .selection = capture.selection
            foreachSelected!{BaseForm}(capture, .selection)
            {
                .oldSpans.add(form.timeStart)
                .oldSpans.add(form.timeEnd)
            }

        case .SetTrim:
            .oldTrimIn  = capture.timeline.inPoint
            .oldTrimOut = capture.timeline.outPoint

        case .ResetRotation:
            .selection = capture.selection
            foreachSelected!{BaseForm}(capture, .selection)
            {
                if not itf.canRotate()
                {
                    continue
                }

                .oldU32.add(cast #bit (u32, form.rotate))
            }

        case .MoveToFront, .MoveToBack, .MoveBackward, .MoveForward:
            .selection = capture.selection
            .oldForms  = capture.forms
            .selection.sort()

        case .DeleteSelection:
            .selection = capture.selection
            .oldForms  = capture.forms

        case .CreateForm, .MoveBaseForm, .MoveCapture, .MovePoint:
            break
        }
    }

    // Applies the command to its capture; redo runs it again.
    mtd doIt()
    {
        mtd removeSelection()
        {
            let capture = unwrap .capture
            .toFreeForms.clear()
            .selection.sort()
            var offset = 0_u64
            for s in .selection
            {
                let f = capture.forms[s - offset]
                offset += 1
                capture.forms.removeOrdered(f)
                .toFreeForms.add(f)
            }

            capture.selection.clear()
            capture.selectionHasChanged()
        }

        // Move one form to another z-order slot, keeping the selection in sync.
        // Shared by the four MoveToFront/MoveToBack/MoveForward/MoveBackward cases.
        mtd reorderForm(srcIdx, dstIdx: u64)
        {
            if srcIdx == dstIdx
            {
                return
            }

            let capture = unwrap .capture
            let form    = capture.forms[srcIdx]
            capture.forms.removeAtOrdered(srcIdx)
            capture.forms.insertAt(dstIdx, form)
            capture.selection.remove(srcIdx)
            capture.selection.add(dstIdx)
        }

        let capture = unwrap .capture

        switch #complete .kind
        {
        case .RestoreOrg:
            with capture
            {
                me.toFreeForms = .forms
                .backImg       = .backImgOriginal
                .width         = .widthOrg
                .height        = .heightOrg
                .backgroundChanged()
                .backImagePos.clear()
                capture.selection.clear()
                .forms.clear()
                .selectionHasChanged()
            }

        case .Flatten:
            with capture
            {
                // On redo, undo has cleared capture.selection, so bake from the command's
                // OWN saved selection (the same set removeSelection deletes). Restoring it
                // here keeps toImage(onlySel) and removeSelection consistent on every replay.
                capture.selection = me.selection
                .backImg   = .toImage(onlySel: true)
                .backgroundChanged()
                .backImagePos.clear()
            }

            .removeSelection()

        case .FlattenAll:
            with capture
            {
                .backImg       = .toImage()
                me.toFreeForms = .forms
                .backgroundChanged()
                .backImagePos.clear()
                capture.selection.clear()
                .forms.clear()
                .selectionHasChanged()
            }

        case .SetImage:
            capture.backImg      = .newImg
            capture.backImagePos = .newImagePos
            capture.backgroundChanged()

        case .SetImageInside:
            foreachSelected!{FormImage}(capture, .selection)
            {
                if form.kind != .Image
                {
                    continue
                }

                form.image = .newImg
                form.dirty = true
            }

        case .Group:
            foreachSelected!{BaseForm}(capture, .selection)
            {
                form.groups.insertAt(0, .groupId)
            }

            capture.selectionHasChanged()

        case .Ungroup:
            foreachSelected!{BaseForm}(capture, .selection)
            {
                if not form.groups.isEmpty()
                {
                    form.groups.removeAtOrdered(0)
                }
            }

            capture.selectionHasChanged()

        case .SetText:
            foreachSelected!{BaseForm}(capture, .selection)
            {
                let t = formEditableText(itf)
                if not t
                {
                    continue
                }

                deref t = .text
                formEditableTextDirty(itf)
            }

        case .SetFont:
            foreachSelected!{BaseForm}(capture, .selection)
            {
                let np = formFontNamePtr(itf)
                let sp = formFontStylePtr(itf)
                if not np
                {
                    continue
                }

                deref np        = .text
                deref unwrap sp = .fontStyle
                formFontDirty(itf)
            }

        case .SetFontStyle:
            foreachSelected!{BaseForm}(capture, .selection)
            {
                let sp = formFontStylePtr(itf)
                if not sp
                {
                    continue
                }

                deref sp = .fontStyle
                formFontDirty(itf)
            }

        case .SetFormFromModel:
            foreachSelected!{BaseForm}(capture, .selection)
            {
                if not .acceptsType(Swag.kindOf(itf))
                {
                    continue
                }

                Swag.assert(.mdlValue != null)
                if form.subKind != .mdlValue.subKind
                {
                    continue
                }

                itf.copy(form, .mdlValue)
            }

        case .SetTypedValue:
            foreachSelected!{BaseForm}(capture, .selection)
            {
                if not .acceptsType(Swag.kindOf(itf))
                {
                    continue
                }

                Reflection.writeFieldValue(form, .valRef, ref .valU32)
            }

            capture.updateModelFromSelection()

        case .SetTimeSpan:
            foreachSelected!{BaseForm}(capture, .selection)
            {
                let duration = capture.timeline.duration
                if duration == 0
                {
                    continue
                }

                if .spanClear
                {
                    form.timeStart, form.timeEnd = 0
                }
                else if .spanStart
                {
                    let finish = form.timeEnd != 0 ? Math.min(form.timeEnd, duration) : duration
                    form.timeStart = Math.min(.spanTime, finish - 1)
                    if form.timeEnd >= duration
                    {
                        form.timeEnd = 0
                    }
                }
                else
                {
                    let start  = Math.min(form.timeStart, duration - 1)
                    let finish = Math.max(.spanTime, start + 1)
                    form.timeStart = start
                    form.timeEnd   = finish >= duration ? 0 : finish
                }
            }

        case .SetTrim:
            capture.timeline.inPoint  = .trimIn
            capture.timeline.outPoint = .trimOut

        case .ResetRotation:
            foreachSelected!{BaseForm}(capture, .selection)
            {
                if not itf.canRotate()
                {
                    continue
                }

                form.rotate = 0
            }

            capture.updateModelFromSelection()

        case .AlignLeft, .AlignRight, .AlignCenter, .AlignTop, .AlignBottom, .AlignMiddle:
            foreachSelected!{BaseForm}(capture, .selection)
            {
                let r = itf.boundRect()

                var delta: s32
                switch .kind
                {
                case .AlignLeft, .AlignTop: delta = .minP
                case .AlignRight:  delta = .maxP - cast(s32, r.width)
                case .AlignBottom: delta = .maxP - cast(s32, r.height)
                case .AlignCenter: delta = (.maxP + .minP) / 2 - (cast(s32, r.width) / 2)
                default: delta = (.maxP + .minP) / 2 - (cast(s32, r.height) / 2)
                }

                if .kind == .AlignLeft or .kind == .AlignRight or .kind == .AlignCenter
                {
                    itf.moveBaseForm(delta - cast(s32, r.x), 0, 0, 0)
                }
                else
                {
                    itf.moveBaseForm(0, delta - cast(s32, r.y), 0, 0)
                }
            }

        case .MovePoint:
            .baseForm!.movePoint(.pointIdx, .newPosX, .newPosY)

        case .MoveBaseForm:
            .baseForm!.moveBaseForm(.newPosX, .newPosY, .newSizeX, .newSizeY)

        case .MoveCapture:

            // No size clamp here. An undo command must replay exactly, and `undoIt`
            // subtracts the very same delta, so a bound applied on one side only would
            // make undo return a different capture than the one it started from.
            // `Capture.MaxSize` in particular is an input bound of the resize and expand
            // dialogs: a full-screen grab across two 2560-wide monitors legitimately
            // exceeds it, and trimming then undoing must not truncate it. The size the
            // deltas can reach is bounded where they are authored — the resize gizmo and
            // those dialogs.
            with capture
            {
                .backImagePos.x += me.newPosX
                .backImagePos.y += me.newPosY
                .width          += me.newSizeX
                .height         += me.newSizeY
                for f in .forms
                {
                    f.moveForm(me.newPosX, me.newPosY)
                }
            }

        case .OffsetSelection:
            foreachSelected!{BaseForm}(capture, .selection)
            {
                itf.moveForm(.newPosX, .newPosY)
            }

        case .MoveToFront:
            capture.hotForm = Swag.U64.Max
            var dstIdx = capture.forms.count - 1
            for i in .selection.count.reversed()
            {
                .reorderForm(.selection[i], dstIdx)
                dstIdx -= 1
            }

        case .MoveToBack:
            capture.hotForm = Swag.U64.Max
            var dstIdx = 0_u64
            for i in .selection.count
            {
                .reorderForm(.selection[i], dstIdx)
                dstIdx += 1
            }

        case .MoveForward:
            capture.hotForm = Swag.U64.Max
            for i in .selection.count.reversed()
            {
                let srcIdx = .selection[i]
                if srcIdx != capture.forms.count - 1
                {
                    .reorderForm(srcIdx, srcIdx + 1)
                }
            }

        case .MoveBackward:
            capture.hotForm = Swag.U64.Max
            for i in .selection.count
            {
                let srcIdx = .selection[i]
                if srcIdx != 0
                {
                    .reorderForm(srcIdx, srcIdx - 1)
                }
            }

        case .DeleteSelection:
            .removeSelection()

        case .CreateForm:
            .toFreeForms.clear()
            for f in .oldForms
            {
                capture.forms.add(f)
            }
        }

        .invalidateFormCaches()
        capture.hasChanged()
    }

    // Puts back what `doIt` changed.
    mtd undoIt()
    {
        let capture = unwrap .capture

        switch #complete .kind
        {
        case .RestoreOrg:
            with capture
            {
                me.toFreeForms.clear()
                .width        = me.oldS32[0]
                .height       = me.oldS32[1]
                .backImg      = me.oldImg
                .forms        = me.oldForms
                .backImagePos = me.oldImagePos
                .backgroundChanged()
                capture.selection.clear()
                .selectionHasChanged()
            }

        case .Flatten, .FlattenAll:
            with capture
            {
                me.toFreeForms.clear()
                .backImg      = me.oldImg
                .backImagePos = me.oldImagePos
                .forms        = me.oldForms
                .backgroundChanged()
                capture.selection.clear()
                .selectionHasChanged()
            }

        case .SetImage:
            capture.backImg      = .oldImg
            capture.backImagePos = .oldImagePos
            capture.backgroundChanged()

        case .SetImageInside:
            foreachSelected!{FormImage}(capture, .selection)
            {
                if form.kind != .Image
                {
                    continue
                }

                form.image = .oldImage[idx]
                form.dirty = true
            }

        case .Group:
            foreachSelected!{BaseForm}(capture, .selection)
            {
                if not form.groups.isEmpty() and form.groups[0] == .groupId
                {
                    form.groups.removeAtOrdered(0)
                }
            }

            capture.selectionHasChanged()

        case .Ungroup:
            foreachSelected!{BaseForm}(capture, .selection)
            {
                if .oldGroups[idx] != 0
                {
                    form.groups.insertAt(0, .oldGroups[idx])
                }
            }

            capture.selectionHasChanged()

        case .SetText:
            foreachSelected!{BaseForm}(capture, .selection)
            {
                let t = formEditableText(itf)
                if not t
                {
                    continue
                }

                deref t = .oldText[idx]
                formEditableTextDirty(itf)
            }

        case .SetFont:
            foreachSelected!{BaseForm}(capture, .selection)
            {
                let np = formFontNamePtr(itf)
                let sp = formFontStylePtr(itf)
                if not np
                {
                    continue
                }

                deref np        = .oldText[idx]
                deref unwrap sp = enumFromStoredValue!{FontFamilyStyle}(cast(u64, .oldU32[idx]))
                formFontDirty(itf)
            }

        case .SetFontStyle:
            foreachSelected!{BaseForm}(capture, .selection)
            {
                let sp = formFontStylePtr(itf)
                if not sp
                {
                    continue
                }

                deref sp = enumFromStoredValue!{FontFamilyStyle}(cast(u64, .oldU32[idx]))
                formFontDirty(itf)
            }

        case .SetFormFromModel:
            foreachSelected!{BaseForm}(capture, .selection)
            {
                if not .acceptsType(Swag.kindOf(itf))
                {
                    continue
                }

                if form.subKind == .mdlValue!.subKind
                {
                    itf.copy(form, .oldForm[idx])
                }
            }

        case .SetTypedValue:
            foreachSelected!{BaseForm}(capture, .selection)
            {
                if not .acceptsType(Swag.kindOf(itf))
                {
                    continue
                }

                var val = .oldU32[idx]
                Reflection.writeFieldValue(form, .valRef, ref val)
            }

            capture.updateModelFromSelection()

        case .SetTimeSpan:
            foreachSelected!{BaseForm}(capture, .selection)
            {
                form.timeStart = .oldSpans[idx * 2]
                form.timeEnd   = .oldSpans[idx * 2 + 1]
            }

        case .SetTrim:
            capture.timeline.inPoint  = .oldTrimIn
            capture.timeline.outPoint = .oldTrimOut

        case .ResetRotation:
            foreachSelected!{BaseForm}(capture, .selection)
            {
                if not itf.canRotate()
                {
                    continue
                }

                form.rotate = cast #bit (f32, .oldU32[idx])
            }

            capture.updateModelFromSelection()

        case .AlignLeft, .AlignRight, .AlignCenter, .AlignTop, .AlignBottom, .AlignMiddle:

            // Restore through moveBaseForm: writing BaseForm.x/y directly would be a
            // no-op for the point-based forms (line, polygon, draw) whose geometry
            // lives in their points.
            let horz = .kind == .AlignLeft or .kind == .AlignRight or .kind == .AlignCenter
            foreachSelected!{BaseForm}(capture, .selection)
            {
                let r = itf.boundRect()
                if horz
                {
                    itf.moveBaseForm(.oldS32[idx] - cast(s32, r.x), 0, 0, 0)
                }
                else
                {
                    itf.moveBaseForm(0, .oldS32[idx] - cast(s32, r.y), 0, 0)
                }
            }

        case .MovePoint:
            .baseForm!.movePoint(.pointIdx, -.newPosX, -.newPosY)

        case .MoveBaseForm:
            .baseForm!.moveBaseForm(-.newPosX, -.newPosY, -.newSizeX, -.newSizeY)

        case .MoveCapture:
            with capture
            {
                .backImagePos.x -= me.newPosX
                .backImagePos.y -= me.newPosY
                .width          -= me.newSizeX
                .height         -= me.newSizeY
                for f in .forms
                {
                    f.moveForm(-me.newPosX, -me.newPosY)
                }
            }

        case .OffsetSelection:
            foreachSelected!{BaseForm}(capture, .selection)
            {
                itf.moveForm(-.newPosX, -.newPosY)
            }

        case .MoveToFront, .MoveToBack, .MoveForward, .MoveBackward, .DeleteSelection:
            .toFreeForms.clear()
            capture.selection = .selection
            capture.forms     = .oldForms
            capture.selectionHasChanged()

        case .CreateForm:
            .toFreeForms = .oldForms
            for _ in .oldForms
            {
                capture.selection.remove(capture.forms.count - 1)
                capture.forms.removeBack()
            }

            capture.selectionHasChanged()
        }

        .invalidateFormCaches()
        capture.hasChanged()
    }
}
