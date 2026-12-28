using Core, Gui, Pixel

// A preset is a small picture of the shape it draws, in its own colours, painted by the painter
// of the canvas. Its IconButton supplies the same chosen ground and ring as the tool dock.
//
// Five presets and the chip after them fill the width of the inspector: the cell the charter
// states, 38 by 31.
const QuickCellWidth  = 38.0     // Width of the cell of a preset.
const QuickCellHeight = 31.0     // Height of the cell of a preset.
const QuickCellCorner = 6.0      // Corner of the cell.
const QuickRingGap    = 1.5      // Air between a preset cell and the keyboard focus ring.
const QuickRingWidth  = 1.5      // Weight of the keyboard focus ring.
const QuickCellMargin = 5.0      // Least air between a sample and the edge of its cell.

// A chip holds its cell and the room for the button's selection or keyboard focus ring.
const QuickChipInset  = QuickRingGap + QuickRingWidth
const QuickChipWidth  = QuickCellWidth + 2 * QuickChipInset
const QuickChipHeight = QuickCellHeight + 2 * QuickChipInset

// The size the sample of a preset is painted at, as a frame its shape is laid out in, before the
// room its stroke and its ends take is kept around it.
const QuickSampleWidth        = 24.0
const QuickSampleHeight       = 15.0
const QuickStrokeZoom         = 0.28_f32     // The scale a line or an arrow is painted at in its cell.
const QuickTextHeight         = 17.0_f32     // The size the "A" of a text is painted at in its cell.
const QuickMaskWidth          = 21.0         // Width of the pattern of a mask preset.
const QuickMaskHeight         = 14.0         // Height of the pattern of a mask preset.
const QuickDarkHighlightAlpha = 50_u8        // Minimum preview opacity for translucent marks on Encre.
const QuickPopoverPad         = 12.0         // Air inside the popover holding every preset of a tool.
const QuickPopoverColumns     = 5            // Presets in a row of that popover.
const QuickVisibleRows        = 2            // Rows of presets the inspector shows before its popover.

// The glyph of the chip that keeps the selected shape as a new preset.
const AddGlyphSize = 14.0

// The preset forms one tool offers in the quick-style bar, and the name the reader gave each.
struct QuickStyle
{
    forms: Array!{IForm}
    names: Array!{String}     // Name of each preset, by index; empty for a preset not named yet.
    uses:  Array!{u32}        // How many times each preset was applied, by index; the row is ordered by it.
}

impl QuickStyle
{
    mtd opDrop()
    {
        .clear()
    }

    func isKnownForm(itf: IForm)->bool
    {
        let type = Swag.kindOf(itf)
        return type == FormArrow or
               type == FormDraw or
               type == FormImage or
               type == FormLine or
               type == FormPolygon or
               type == FormShape or
               type == FormStep or
               type == FormText or
               type == FormCallout
    }

    func deleteOne(itf: IForm)
        where ends itf
    {
        Memory.delete(itf.buffer, Swag.kindOf(itf))
    }

    mtd sanitize()
    {
        var idx = 0_u64
        while idx < .forms.count
        {
            if isKnownForm(.forms[idx])
            {
                idx += 1
                continue
            }

            // Stale serialized interface values can point to an unresolved type.
            .forms.removeAtOrdered(idx)
            if idx < .names.count
            {
                .names.removeAtOrdered(idx)
            }
        }

        .names.resize(.forms.count)
        .uses.resize(.forms.count)
    }

    // Adopts a freshly built form as the last preset of the set.
    mtd add(form: IForm)
    {
        form.setup(null)
        .forms.add(form)
        .names.resize(.forms.count)
        .uses.resize(.forms.count)
    }

    // Removes the preset `itf`, keeping the order of the others.
    mtd remove(itf: IForm)
        where ends .names
        where ends itf
    {
        let index = .indexOf(itf)
        if index >= .forms.count
        {
            return
        }

        .forms.removeAtOrdered(index)
        if index < .names.count
        {
            .names.removeAtOrdered(index)
        }

        if index < .uses.count
        {
            .uses.removeAtOrdered(index)
        }

        deleteOne(itf)
    }

    mtd clear()
        where ends .names
    {
        for i in .forms
        {
            deleteOne(i)
        }

        .forms.clear()
        .names.clear()
        .uses.clear()
    }

    // Returns the index of the preset `itf`, or the count of presets when it is not one of them.
    mtd indexOf(itf: IForm)->u64
    {
        for f, i in .forms where f.buffer == itf.buffer
        {
            return i
        }

        return .forms.count
    }

    // Returns the name the reader gave preset `index`, or the mask's useful kind; unnamed presets
    // have no generated rank because their pictures already distinguish them.
    mtd nameOf(index: u64)->String
    {
        if index < .names.count and not .names[index].isEmpty()
        {
            return .names[index]
        }

        if index < .forms.count
        {
            // A mask says what it does, which is the best name it has until it is given one.
            let kind = quickStyleTip(.forms[index])
            if kind.count
            {
                return kind
            }
        }

        return ""
    }

    // Names preset `index`.
    mtd setName(index: u64, name: string)
        where ends .names
    {
        .names.resize(.forms.count)
        if index < .names.count
        {
            .names[index] = name
        }
    }

    // Counts one more use of preset `index`, and moves it before the presets used less, so the
    // row shows the ones used most. Returns where the preset now stands.
    mtd countUse(index: u64)->u64
    {
        if index >= .forms.count
        {
            return index
        }

        .names.resize(.forms.count)
        .uses.resize(.forms.count)
        .uses[index] += 1

        var at = index
        while at > 0 and .uses[at - 1] < .uses[at]
        {
            .swap(at - 1, at)
            at -= 1
        }

        return at
    }

    // Swaps presets `a` and `b`, with their names and their uses.
    mtd swap(a, b: u64)
    {
        let form = .forms[a]
        .forms[a] = .forms[b]
        .forms[b] = form
        let name: String = .names[a]
        .names[a] = .names[b]
        .names[b] = name
        let use = .uses[a]
        .uses[a] = .uses[b]
        .uses[b] = use
    }
}

// The popover holding every preset of a tool, which the keys go through: the arrows choose a
// cell, Enter applies it, Escape closes the popover.
struct PresetPopover
{
    using wnd:  Wnd
    late quick: *QuickWnd
    chosen:     u64     // The cell the keys stand on.
    columns:    u64     // Number of cells in each visible row.
}

impl IWnd for PresetPopover
{
    mtd impl onKeyEvent(evt: *KeyEvent)
    {
        evt.accepted = false
        if evt.kind != .Pressed
        {
            return
        }

        let count = .children.count
        let cols  = .columns
        switch evt.key
        {
        case .Left:
            if .chosen > 0
            {
                .choose(.chosen - 1)
            }

        case .Right:
            if .chosen + 1 < count
            {
                .choose(.chosen + 1)
            }

        case .Up:
            if .chosen >= cols
            {
                .choose(.chosen - cols)
            }

        case .Down:
            if .chosen + cols < count
            {
                .choose(.chosen + cols)
            }

        case .Return, .Space:
            .press()

        case .Escape:
            let quick = .quick
            let more  = quick.moreButton
            if more
            {
                more.hidePopup()
                quick.layout.setFocus()
                for cell, i in quick.rowCells() where cell == more
                {
                    quick.chooseRowCell(i)
                }
            }

        default:
            return
        }

        evt.accepted = true
    }
}

impl PresetPopover
{
    // Moves the keys to cell `index`, which is ringed.
    mtd choose(index: u64)
    {
        if index >= .children.count
        {
            return
        }

        .chosen = index
        for c, i in .children
        {
            let cell = assume cast(*QuickButton, c)
            cell.keyChosen = i == index
            cell.invalidate()
        }
    }

    // Applies the preset the keys stand on, or keeps the current style as a new one.
    mtd press()
    {
        if .chosen >= .children.count
        {
            return
        }

        let cell  = assume cast(*QuickButton, .children[.chosen])
        let quick = .quick
        if cell.isModel
        {
            quick.sendCommandEvent(ActionQuickStyle.Keep)
        }
        else if not cell.isTransient
        {
            quick.sendPresetCommand(ActionQuickStyle.Apply, unwrap cell.formItf, fromPopover: true)
        }
    }
}

// One cell of the quick-style bar, painting the preset form it applies.
struct QuickButton
{
    using iconBtn: IconButton
    formItf:       maybe IForm
    late quickWnd: *QuickWnd

    // The chip beside an unsaved current style, which keeps it as a new preset.
    isModel: bool

    // The chip opening every preset of the tool, when the row cannot hold them all.
    isMore: bool

    // A cell of that popover: choosing it closes the popover and brings the preset into the row.
    inPopover: bool

    // Whether the keys stand on this cell of the popover.
    keyChosen: bool

    // The live tool or selection style, shown ahead of saved presets when it is new.
    isTransient: bool
}

// The disposable copy of a preset a cell paints. Painting a sample normalizes its geometry,
// text and points, so it never works on the style itself.
struct QuickStylePaintForm
{
    itf:   maybe IForm
    zoom:  f32  = 1        // The zoom the copy is painted at: a stroke is laid out larger and painted smaller.
    quick: bool = true     // Whether the copy is painted with the sizes the quick mode normalizes.
}

impl QuickStylePaintForm
{
    // Creates the copy of `srcItf` a cell of [[QuickCellWidth]] by [[QuickCellHeight]] paints,
    // laid out in the middle of the cell: a box, a stroke rising across, "A", a bubble with its
    // tail, a numbered disc, the pattern of a mask.
    func create(srcItf: IForm)->QuickStylePaintForm
    {
        let paintBase = MainWnd.newFormFromForm(srcItf)
        let paintItf  = assume cast(IForm, paintBase)

        var cxt: FormPaintContext
        cxt.z         = 1
        cxt.quickMode = true

        // A sample stands on the cell: a drop shadow would read as a glow around it.
        paintItf.paintShadow = false

        var w = QuickSampleWidth
        var h = QuickSampleHeight
        switch paintItf
        {
        case FormStep:  w, h = 14
        case FormImage: w, h = 19
        case FormText:  w, h = QuickCellHeight - 2 * QuickCellMargin
        }

        // A stroke keeps the weight and the ends the canvas gives it, which a cell this small
        // cannot hold: it is laid out larger, then painted at a small scale, like the canvas
        // zoomed out.
        var result: QuickStylePaintForm
        result.itf  = paintItf
        result.zoom = paintItf is FormLine or paintItf is FormArrow or paintItf is FormDraw ? QuickStrokeZoom : 1_f32

        // Words are drawn at their own size and outline, brought down to the cell, and a
        // highlighter at its own transparency; a callout at the small size its sample sets.
        if paintItf is FormText as text
        {
            result.zoom  = QuickTextHeight / Math.max(text.fontSize * Math.map(text.scale, 0, 100, 1_f32, 2_f32), 1)
            result.quick = false
        }

        if paintItf is FormCallout or paintItf.subKind == .Highlight
        {
            result.quick = false
        }

        let m = sampleInset(paintItf, cxt) * result.zoom
        w = Math.min(w, QuickCellWidth - 2 * (QuickCellMargin + m))
        h = Math.min(h, QuickCellHeight - 2 * (QuickCellMargin + m))
        let rect = Math.Rectangle{Math.round((QuickCellWidth - w) * 0.5), Math.round((QuickCellHeight - h) * 0.5), w, h}

        switch paintItf
        {
        case FormPolygon as poly:

            // A regular pentagon, point up.
            poly.points.clear()
            for i in 5
            {
                let a = Math.ConstF32.TwoPi * cast(f32, i) / 5 - Math.ConstF32.Pi * 0.5
                poly.points.add({24 + 24 * Math.cos(a), 26 + 24 * Math.sin(a)})
            }

        case FormDraw as draw:

            // One straight stroke rising across the cell.
            draw.points.clear()
            draw.points.add({0, 36})
            draw.points.add({48, 12})

        case FormText as txt:
            txt.text      = "A"
            txt.alignHorz = .Center
            txt.alignVert = .Center
            txt.rotate    = 0

        case FormStep as step:
            step.index = 1
        }

        if paintItf is FormText
        {
            // The letter takes the width of the cell so its alignment is stable across fonts.
            let k = 1 / result.zoom
            paintItf.setBaseForm(cast(s32, QuickCellMargin * k),
                                 cast(s32, rect.y * k),
                                 cast(s32, (QuickCellWidth - 2 * QuickCellMargin) * k),
                                 cast(s32, rect.height * k))
        }
        else if paintItf is FormDraw
        {
            // A free stroke keeps its own path, laid out larger and painted smaller.
            let k = 1 / result.zoom
            paintItf.setBaseForm(cast(s32, rect.x * k),
                                 cast(s32, rect.y * k),
                                 cast(s32, rect.width * k),
                                 cast(s32, rect.height * k))
        }
        else if result.zoom != 1
        {
            // A stroke rises from the foot of the frame on the left to its top on the right.
            let k = 1 / result.zoom
            paintItf.setBaseForm(cast(s32, rect.x * k),
                                 cast(s32, rect.bottom() * k),
                                 cast(s32, rect.width * k),
                                 cast(s32, -rect.height * k))
        }
        else
        {
            paintItf.setBaseForm(cast(s32, rect.x), cast(s32, rect.y), cast(s32, rect.width), cast(s32, rect.height))
        }

        // The tail of a callout lives in canvas space and is never carried by a style: the sample
        // is a short, empty body with its tail hanging below on the left.
        if paintItf is FormCallout as cl
        {
            cl.editingText = true
            cl.roundSize   = Math.min(cl.roundSize, 4)
            cl.borderSize  = Math.min(cl.borderSize, 1)
            cl.x           = cast(s32, Math.round((QuickCellWidth - 28) * 0.5))
            cl.y           = cast(s32, Math.round((QuickCellHeight - 19) * 0.5))
            cl.w           = 28
            cl.h           = 15
            cl.tailX       = cl.x + 6
            cl.tailY       = cl.y + cl.h + 4
        }

        return result
    }

    // Frees the copy. A second call does nothing.
    mtd release()
        where ends .itf
    {
        if .itf
        {
            Memory.delete(.itf.buffer, Swag.kindOf(.itf))
        }

        .itf = null
    }

    // Returns the room a sample needs between its own geometry and the edge of its cell.
    //
    // Everything a form paints outside its rectangle lives in there: half a stroke for a box, and
    // the line ends for a line or an arrow, which are as wide as the stroke times their scale and
    // stand across the diagonal the sample runs along. Answered too small, an arrow head is cut
    // flat by the cell and the preset reads as broken rather than as pointed.
    func sampleInset(itf: IForm, cxt: FormPaintContext)->f32
    {
        // An arrow is a line carrying its own defaults, so both answer through the line.
        if itf is FormLine as line
        {
            // The line ends are shaped from the stroke and the contour is pushed out around the
            // result, so the contour adds its own width once instead of widening the stroke the
            // ends are measured against.
            let sizes = line.paintSizes(cxt)
            let beg   = Painter.capStyleExtent(line.beginCap, sizes.stroke, sizes.begScale)
            let end   = Painter.capStyleExtent(line.endCap, sizes.stroke, sizes.endScale)

            // The sample runs corner to corner, so both axes of an end land on both axes of the
            // cell at the cosine of that diagonal: what stands across the line and what reaches
            // past its point add up there, and an end reserving only the larger of the two would
            // lose its far corner to the edge of the cell.
            let room = Math.max(beg.w + beg.l, end.w + end.l) + line.paintOutlineSize(cxt)
            return room * Math.ConstF32.OneBySqrt2
        }

        var inset = BaseForm.adaptSize(itf.borderSize / 2, MinBorderSize, MaxBorderSize, cxt)
        if itf is FormDraw as draw
        {
            inset += draw.paintOutlineSize(cxt)
        }

        return inset
    }
}

// Returns the name of what a preset cell shows, for its tooltip.
//
// A processed image form is the one family whose samples say what they do rather than how
// they look, so the word is worth having. It belongs on the tooltip and not inside the cell:
// printed there, it would overflow the cell on both axes and cross the sample it names.
func quickStyleTip(itf: IForm)->string
{
    let image = catch cast(maybe *FormImage, itf) orelse null
    if not image
    {
        return ""
    }

    return quickStyleKindName(image.kind)
}

// Returns the name of the kind of an image form: a picture, or the effect it has on what it covers.
func quickStyleKindName(kind: FormImageKind)->string
{
    switch #complete kind
    {
    case .Image:    return appStrings().prop_KindImage
    case .Blur:     return appStrings().prop_KindBlur
    case .Pixelate: return appStrings().prop_KindPixelate
    case .Zoom:     return appStrings().prop_KindZoom
    case .Capture:  return appStrings().prop_KindCapture
    }
}

// The quick-style bar: the presets of every tool, showing those of the current one.
struct QuickWnd
{
    using scrollWnd: ScrollWnd

    late layout: *Wnd
    late main:   *MainWnd

    qsArrow:     QuickStyle
    qsShape:     QuickStyle
    qsImage:     QuickStyle
    qsStep:      QuickStyle
    qsLine:      QuickStyle
    qsPolygon:   QuickStyle
    qsText:      QuickStyle
    qsFavorites: QuickStyle
    qsDraw:      QuickStyle
    qsHighlight: QuickStyle
    qsPixSel:    QuickStyle
    qsCallout:   QuickStyle

    currentStyle: maybe *QuickStyle
    moreButton:   maybe *QuickButton     // The chip opening every preset, in the row of the tool.
    allPresets:   maybe *Wnd             // The cells of every preset, while the popover "•••" opens is up.
    keyCell:      u64                    // The chip of the row the keys stand on, among those shown; past the end while the row does not hold the keyboard.
}

impl IWnd for QuickWnd
{
    // The chips share the width the strip is given.
    mtd impl onResizeEvent(evt: *ResizeEvent)
    {
        .scrollWnd.IWnd.onResizeEvent(evt)
        .fitChips()
    }

    mtd impl onMouseEvent(evt: *MouseEvent)
    {
        if evt.kind == .Pressed and evt.button == .Right
        {
            .btnPopup(null, evt.surfacePos)
            evt.accepted = true
            return
        }

        .scrollWnd.IWnd.onMouseEvent(evt)
    }

    // A preset cell names what it shows on its tooltip, and that word is written once, when the
    // cell is built. A language switch has to write it again, which the rebuild does.
    mtd impl onNotifyEvent(evt: *NotifyEvent)
    {
        if evt.kind == .LanguageChanged
        {
            .updateQuickStyles(forceRebuild: true)
        }
    }

    mtd impl onSerializeStateEvent(evt: *SerializeStateEvent)
    {
        catch
        {
            with evt.serializer
            {
                try .serialize("QuickWnd.qsArrow", ref me.qsArrow)
                try .serialize("QuickWnd.qsShape", ref me.qsShape)
                try .serialize("QuickWnd.qsImage", ref me.qsImage)
                try .serialize("QuickWnd.qsStep", ref me.qsStep)
                try .serialize("QuickWnd.qsLine", ref me.qsLine)
                try .serialize("QuickWnd.qsPolygon", ref me.qsPolygon)
                try .serialize("QuickWnd.qsText", ref me.qsText)
                try .serialize("QuickWnd.qsFavorites", ref me.qsFavorites)
                try .serialize("QuickWnd.qsDraw", ref me.qsDraw)
                try .serialize("QuickWnd.qsHighlight", ref me.qsHighlight)
                try .serialize("QuickWnd.qsPixSel", ref me.qsPixSel)
                try .serialize("QuickWnd.qsCallout", ref me.qsCallout)
            }
        }
    }
}

impl QuickWnd
{
    // Drops the unknown entries of every quick style set, refills the empty ones with their
    // defaults, and makes the first entry of each set the model of its tool.
    // Populates the preset collections and tool models before the editor syncs its controls.
    mtd initializeDefaults()
    {
        for mode in EditMode
        {
            let style = .styleOf(mode)
            if not style
            {
                continue
            }

            style.sanitize()
            if style.forms.isEmpty()
            {
                .addShippedPresets(mode)
            }
        }

        // The row of presets and the properties of the inspector are written from the models:
        // the models take their first entries before either is written again.
        .main.updateModel(.qsArrow.forms[0])
        .main.updateModel(.qsLine.forms[0])
        .main.updateModel(.qsShape.forms[0])
        .main.updateModel(.qsImage.forms[0])
        .main.updateModel(.qsStep.forms[0])
        .main.updateModel(.qsPolygon.forms[0])
        .main.updateModel(.qsText.forms[0])
        .main.updateModel(.qsDraw.forms[0])
        .main.updateModel(.qsCallout.forms[0])
    }

    mtd setDefault()
    {
        .initializeDefaults()
        .updateQuickStyles(forceRebuild: true)
        .main.updateState()
    }

    // Shows the quick-style commands for the preset under the pointer.
    mtd btnPopup(btn: maybe *Button, pos: Math.Point)
    {
        let canAdd = .canAddCurrentStyle()
        var preset = Swag.U64.Max
        if btn and .currentStyle
        {
            let cell = assume cast(*QuickButton, btn)
            preset = .currentStyle.indexOf(unwrap cell.formItf)
        }

        let hasPreset = .currentStyle and preset < .currentStyle.forms.count
        with let menu = MenuCtrl.createPopup(me, owner: me)
        {
            if canAdd
            {
                .addItem(ActionQuickStyle.Keep)
                .addSeparator()
            }

            let rename  = .addItem(appStrings().ui_RenameQuickStyle, ActionQuickStyle.Rename, icon: .theme().icon(.Edit), disabled: not hasPreset)
            let replace = .addItem(appStrings().ui_ReplaceQuickStyle, ActionQuickStyle.Replace, icon: .theme().icon(.Update), disabled: not hasPreset)
            let remove  = .addItem(appStrings().ui_RemoveQuickStyle, ActionQuickStyle.Remove, icon: .theme().icon(.Remove), disabled: not hasPreset)
            remove.critical = true
            if hasPreset
            {
                let option = Format.toString("preset: %", preset + 1)
                rename.setArguments([option.toString()])
                replace.setArguments([option.toString()])
                remove.setArguments([option.toString()])
            }

            .addSeparator()
            .addItem(ActionQuickStyle.Reset)
            .onPrepareItem = func(menuCtrl, item)
            {
                if item.id == ActionQuickStyle.Rename or
                   item.id == ActionQuickStyle.Replace or
                   item.id == ActionQuickStyle.Remove
                {
                    item.disabled = menuCtrl.userData == null
                }
            }

            .userData = hasPreset ? btn : null
        }

        discard menu.doModal(pos, autoDestroy: true)
    }

    mtd sendPresetCommand(id: WndId, form: IForm, fromPopover = false)
    {
        if let style = .currentStyle
        {
            let index = style.indexOf(form)
            if index < style.forms.count
            {
                .sendCommand!{QuickStyleCommandOptions}(id, {preset: index + 1, fromPopover: fromPopover})
            }
        }
    }

    mtd editPreset(id: WndId, options: QuickStyleCommandOptions)
    {
        let style = .currentStyle
        if not style or not options.preset or options.preset > style.forms.count
        {
            return
        }

        let index  = options.preset - 1
        let preset = style.forms[index]
        switch id
        {
        case ActionQuickStyle.Apply:
            .applyPreset(preset, fromPopover: options.fromPopover)
            return

        case ActionQuickStyle.Remove:
            style.remove(preset)

        case ActionQuickStyle.Rename:
            if not options.name.isEmpty()
            {
                style.setName(index, options.name)
            }
            else
            {
                let name = style.nameOf(index)
                var dlgOptions: EditDlgOptions
                dlgOptions.title   = appStrings().dlg_TitleRenameQuickStyle
                dlgOptions.message = appStrings().ui_QuickStyleName
                dlgOptions.text    = name
                let dialog = EditDlg.createSingleLine(unwrap .surface, dlgOptions)
                if dialog.doModal() != Dialog.BtnOk
                {
                    return
                }

                style.setName(index, dialog.text())
            }

        case ActionQuickStyle.Replace:

            // The preset keeps its name and takes the style of the tool or selection.
            let model = .main.newFormFromModel(.presetMode().mode)
            QuickStyle.deleteOne(preset)
            model.setup(null)
            style.forms[index] = model
        }

        .updateQuickStyles(forceRebuild: true)
    }

    mtd describePresetCommands(results: *Lens.Results)
        where ends results.sections
    {
        let style = .currentStyle
        if not style or .main.libraryMode or not .main.getCapture() or style.forms.isEmpty()
        {
            return
        }

        var section: maybe *Lens.Section
        for index in style.forms.count
        {
            let presetName = style.nameOf(index)
            let option     = Format.toString("preset: %", index + 1)
            for id in ActionQuickStyle.PresetIds
            {
                let state = .main.sendComputeCommandStateEvent(id)
                let title = presetName.isEmpty() ? Format.toString("% · %", state.name, index + 1) : Format.toString("% · %", state.name, presetName)
                var match = Lens.match(results.folded, title)
                if not match.matched
                {
                    continue
                }

                if not section
                {
                    section = results.addSection(appStrings().lens_Tools)
                }

                with let entry = section.addEntry(title, #move match)
                {
                    .id       = id
                    .glyph    = state.icon
                    .disabled = state.disabled
                    .critical = id == ActionQuickStyle.Remove
                    .arguments.add(option)
                }
            }
        }
    }

    // Builds the quick style strip: one row of preset chips, scrolling sideways when they outnumber
    // the width of the column, and the chip that keeps the current style as a preset.
    func create(parent: *Wnd, main: *MainWnd)->*QuickWnd
        where result from nothing
        where ends parent.children
    {
        let metrics    = parent.themeMetrics()
        with let quick = Wnd.create!{QuickWnd}(parent, {0, 0, 0, QuickChipHeight + metrics.inspector_RowGap})
        {
            .backgroundStyle = .Transparent
            .updateFlags(.TransparentBars)

            // The presets stand in the column of the inspector, which keeps the margins, in rows
            // of chips; the strip keeps only the air between itself and the rows under it.
            .layout = Wnd.create!{Wnd}(quick, null, {0, 0, 0, QuickChipHeight})
            .layout.backgroundStyle = .Transparent
            .setView(quick.layout)

            // The row is one stop of Tab, and the keys go along it from there.
            .layout.focusPolicy = .Tab
            .layout.hookOnEvent = func|quick|(_, evt)->bool => quick.onRowEvent(evt)
            .keyCell = Swag.U64.Max

            .main = main
            .registerAction!{ActionQuickStyle}()
        }

        return quick
    }

    // Fills the arrow quick styles with the shipped set.
    mtd defaultQuickStyleArrow()
    {
        mtd add(startSize, borderSize, endSize: f32, color: Color, startCap = LineCapStyle.ArrowAnchor, dash = DashStyle.None)
        {
            with let form = Memory.new!{FormArrow}()
            {
                .startSize  = startSize
                .borderSize = borderSize
                .endSize    = endSize
                .dashStyle  = dash
                if startSize != 0
                {
                    .beginCap = startCap
                }

                if endSize != 0
                {
                    .endCap = .ArrowAnchor
                }

                .borderColor = color
            }

            .qsArrow.add(form)
        }

        const BorderSize = 10.0
        const ArrowSize  = 5.0

        // Colour by colour, each with its three kinds of ends, so the visible cells offer different
        // arrows before they offer the same arrow in another colour.
        for color in [ColorRed, ColorBlue, ColorGreen, ColorYellow]
        {
            .add(0, BorderSize, ArrowSize, color)
            .add(ArrowSize, BorderSize, ArrowSize, color)
            .add(ArrowSize * 0.5, BorderSize, ArrowSize, color, .RoundAnchor, .Dot)
        }
    }

    // Fills the line quick styles with the shipped set.
    mtd defaultQuickStyleLine()
    {
        mtd add(borderSize: f32, color: Color)
        {
            with let form = Memory.new!{FormLine}()
            {
                .borderSize  = borderSize
                .borderColor = color
            }

            .qsLine.add(form)
        }

        const BorderSize = 10.0

        .add(BorderSize, ColorRed)
        .add(BorderSize, ColorGreen)
        .add(BorderSize, ColorBlue)
        .add(BorderSize, ColorYellow)
        .add(BorderSize, Argb.White)
        .add(BorderSize, Argb.Gray)
        .add(BorderSize, Argb.Black)
    }

    // Fills the shape quick styles with the shipped set.
    mtd defaultQuickStyleShape()
    {
        mtd add(borderSize: f32, kind: FormShapeKind, color: Color, backColor: Color, dash = DashStyle.None)
        {
            with let form = Memory.new!{FormShape}()
            {
                .borderSize  = borderSize
                .borderColor = color
                .backColor   = backColor
                .kind        = kind
                .dashStyle   = dash
            }

            .qsShape.add(form)
        }

        const BorderSize = 10.0

        // The visible cells show different shapes until use reorders them: the outlines of the
        // three kinds, a dashed one and a filled badge in red, then the same set in the other
        // inks, so no cell reads as its neighbour again in another colour.
        .add(BorderSize, .RoundRectangle, ColorRed, Argb.Zero)
        .add(BorderSize, .Ellipse, ColorRed, Argb.Zero)
        .add(BorderSize, .Rectangle, ColorRed, Argb.Zero)
        .add(BorderSize * 0.5, .RoundRectangle, ColorRed, Argb.Zero, .Dash)
        .add(BorderSize * 0.5, .RoundRectangle, Argb.White, ColorRed)

        for color in [ColorBlue, ColorGreen, ColorYellow]
        {
            .add(BorderSize, .RoundRectangle, color, Argb.Zero)
            .add(BorderSize, .Ellipse, color, Argb.Zero)
        }

        .add(BorderSize, .Rectangle, ColorBlue, Argb.Zero)

        .add(BorderSize, .Rectangle, Argb.White, Argb.Zero)
        .add(BorderSize, .Rectangle, Argb.Black, Argb.Zero)

        .add(0, .Rectangle, Argb.Zero, Argb.White)
        .add(0, .Rectangle, Argb.Zero, Argb.Black)
    }

    // Fills the image quick styles with the shipped set.
    mtd defaultQuickStyleImage()
    {
        mtd add(borderSize: f32, kind: FormImageKind, color: Color)
        {
            with let form = Memory.new!{FormImage}()
            {
                .borderSize  = borderSize
                .borderColor = color
                .backColor   = Argb.Gray
                .kind        = kind
                if borderSize == 0
                {
                    .paintShadow = false
                }
            }

            .qsImage.add(form)
        }

        .add(2, .Image, Argb.White)
        .add(2, .Zoom, Argb.White)
        .add(0, .Blur, Argb.Zero)
        .add(0, .Pixelate, Argb.Zero)
        .add(0, .Capture, Argb.Zero)
    }

    // Fills the step marker quick styles with the shipped set.
    mtd defaultQuickStyleStep()
    {
        mtd add(kind: FormShapeKind, color: Color, backColor: Color)
        {
            with let form = Memory.new!{FormStep}()
            {
                .borderColor = color
                .backColor   = backColor
                .kind        = kind
            }

            .qsStep.add(form)
        }

        // Each colour as a disc, then as a tile, so the row offers both forms from the start.
        for color in [ColorRed, ColorBlue, ColorGreen, ColorYellow]
        {
            .add(.Ellipse, Argb.White, color)
            .add(.RoundRectangle, Argb.White, color)
        }
    }

    // Fills the polygon quick styles with the shipped set, straight and curved.
    mtd defaultQuickStylePolygon()
    {
        mtd add(borderSize: f32, color: Color, bezier = false)
        {
            with let form = Memory.new!{FormPolygon}()
            {
                .borderSize  = borderSize
                .borderColor = color
                .backColor   = 0
                .bezier      = bezier
            }

            .qsPolygon.add(form)
        }

        const BorderSize = 5.0

        // Each colour straight, then curved.
        for color in [ColorRed, ColorBlue, ColorGreen, ColorYellow]
        {
            .add(BorderSize, color)
            .add(BorderSize, color, true)
        }

        .add(BorderSize, Argb.White)
        .add(BorderSize, Argb.Black)
    }

    // Fills the callout quick styles with the shipped set.
    mtd defaultQuickStyleCallout()
    {
        mtd add(bdColor, bkColor, txColor: Color)
        {
            with let form = Memory.new!{FormCallout}()
            {
                .borderSize  = 4
                .borderColor = bdColor
                .backColor   = bkColor
                .textColor   = txColor
                .roundSize   = 16
                .fontSize    = 40
                .text        = "A"
            }

            .qsCallout.add(form)
        }

        .add(Argb.White, ColorRed, Argb.White)
        .add(Argb.White, ColorGreen, Argb.White)
        .add(Argb.White, ColorBlue, Argb.White)
        .add(Argb.White, ColorYellow, Argb.Black)
        .add(Argb.White, Argb.Black, Argb.White)
        .add(Argb.Black, Argb.White, Argb.Black)
    }

    // One row of distinct text inks; size remains a property of the text and can be saved as a
    // personal preset instead of repeating nearly identical letters at three hidden sizes.
    mtd defaultQuickStyleText()
    {
        mtd add(borderSize, fontSize: f32, bdColor, bkColor: Color)
        {
            with let form = Memory.new!{FormText}()
            {
                .borderSize  = borderSize
                .borderColor = bdColor
                .backColor   = bkColor
                .fontSize    = fontSize
                .text        = "A"
            }

            .qsText.add(form)
        }

        .add(4, 48, Argb.White, ColorRed)
        .add(4, 48, Argb.White, ColorGreen)
        .add(4, 48, Argb.White, ColorBlue)
        .add(4, 48, Argb.Black, ColorYellow)

        .add(4, 48, Argb.Zero, Argb.White)
        .add(4, 48, Argb.Zero, Argb.Black)
    }

    // Fills the freehand drawing quick styles with the shipped set.
    mtd defaultQuickStyleDraw()
    {
        mtd add(borderSize: f32, color: Color)
        {
            with let form = Memory.new!{FormDraw}()
            {
                .borderSize  = borderSize
                .borderColor = color
            }

            .qsDraw.add(form)
        }

        const BorderSize = 10.0

        .add(BorderSize, ColorRed)
        .add(BorderSize, ColorGreen)
        .add(BorderSize, ColorBlue)
        .add(BorderSize, ColorYellow)

        .add(BorderSize, Argb.White)
        .add(BorderSize, Argb.Gray)
        .add(BorderSize, Argb.Black)
    }

    // Fills the highlighter quick styles with the shipped set: strokes, rectangles, ellipses, and
    // polygons, all translucent.
    mtd defaultQuickStyleHighlight()
    {
        mtd addDraw(borderSize: f32, color: Color)
        {
            with let form = Memory.new!{FormDraw}()
            {
                .borderSize  = borderSize
                .borderColor = color
                .alpha       = 30
                .subKind     = .Highlight
            }

            .qsHighlight.add(form)
        }

        mtd addShape(kind: FormShapeKind, backColor: Color)
        {
            with let form = Memory.new!{FormShape}()
            {
                .borderSize  = 0
                .borderColor = Argb.Zero
                .backColor   = backColor
                .alpha       = 30
                .kind        = kind
                .subKind     = .Highlight
            }

            .qsHighlight.add(form)
        }

        mtd addPoly(backColor: Color)
        {
            with let form = Memory.new!{FormPolygon}()
            {
                .borderSize  = 0
                .borderColor = Argb.Zero
                .backColor   = backColor
                .alpha       = 30
                .subKind     = .Highlight
            }

            .qsHighlight.add(form)
        }

        const BorderSize = 20.0

        .addShape(.Rectangle, ColorRed)
        .addShape(.Rectangle, ColorGreen)
        .addShape(.Rectangle, ColorBlue)
        .addShape(.Rectangle, ColorYellow)

        .addDraw(BorderSize, ColorRed)
        .addDraw(BorderSize, ColorGreen)
        .addDraw(BorderSize, ColorBlue)
        .addDraw(BorderSize, ColorYellow)

        .addPoly(ColorRed)
        .addPoly(ColorGreen)
        .addPoly(ColorBlue)
        .addPoly(ColorYellow)
    }

    // Fills the pixel selection quick styles with the shipped set.
    mtd defaultQuickStylePixSel()
    {
        mtd addDraw()
        {
            with let form = Memory.new!{FormDraw}()
            {
                .subKind     = .PixSel
                .paintShadow = false
            }

            .qsPixSel.add(form)
        }

        mtd addShape(kind: FormShapeKind)
        {
            with let form = Memory.new!{FormShape}()
            {
                .kind        = kind
                .subKind     = .PixSel
                .paintShadow = false
            }

            .qsPixSel.add(form)
        }

        mtd addPoly()
        {
            with let form = Memory.new!{FormPolygon}()
            {
                .subKind     = .PixSel
                .paintShadow = false
            }

            .qsPixSel.add(form)
        }

        with me
        {
            .addShape(.Rectangle)
            .addShape(.Ellipse)
            .addPoly()
            .addDraw()
        }
    }

    // Returns the tool whose presets the row shows: the kind of the selection, or the tool in
    // hand without one. `found` is false for a selection of several kinds.
    mtd presetMode()->struct {found: bool, mode: EditMode}
    {
        let capture = .main.getCapture()
        if capture and not capture.selection.isEmpty()
        {
            let first = MainWnd.formToolMode(capture.forms[capture.selection[0]])
            for i in capture.selection where MainWnd.formToolMode(capture.forms[i]) != first
            {
                return {false, first}
            }

            return {true, first}
        }

        if .main.editMode == .Selection
        {
            return {false, .Selection}
        }

        return {true, .main.editMode}
    }

    // Checks the quick style button that matches the model of the active tool.
    //
    // A property edit reaches the row only through here, and can make the model equal to a
    // preset or different from all of them: the chip of the unsaved style then comes or goes
    // with the rebuild, rather than standing checked beside the preset it now equals.
    mtd updateSelection()
    {
        if not .currentStyle
        {
            return
        }

        var showsCurrent = false
        for c in .layout.children where not c.isPendingDestroy and (assume cast(*QuickButton, c)).isTransient
        {
            showsCurrent = true
        }

        if showsCurrent != .canAddCurrentStyle()
        {
            .updateQuickStyles(forceRebuild: true)
            return
        }

        let mode  = .presetMode().mode
        let model = .main.editModeToModel(mode)
        let selectionMatches = .selectionMatches(model)

        // Each chip holds its preset: the row keeps the order it was built in while the uses of
        // the set reorder it underneath. A chip of a previous set may still be waiting for its
        // deferred destruction, and the save chip keeps the current style.
        for c in .layout.children where not c.isPendingDestroy
        {
            let button = assume cast(*QuickButton, c)
            if button.isModel or button.isMore or not button.formItf
            {
                continue
            }

            let it  = button.formItf
            let mdl = .main.modelFor(Swag.kindOf(it))
            button.setChecked(selectionMatches and mode == MainWnd.formToolMode(it) and it.isSame(mdl))
        }

        .invalidate()
    }

    // Puts back the shipped quick styles of the active tool, after the reader confirms it.
    mtd resetQuickStyles()
        where ends any QuickStyle.names
    {
        if not .currentStyle
        {
            return
        }

        if MessageDlg.confirm(unwrap .surface, appStrings().msg_ResetStyles) != MessageDlg.BtnYes
        {
            return
        }

        .currentStyle.clear()

        // The style set was recreated in place: the existing buttons hold pointers to
        // the freed forms, so a full rebuild is mandatory (see updateQuickStyles).
        .addShippedPresets(.main.editMode)
        .updateQuickStyles(forceRebuild: true)
    }

    // Fills the presets of the tool `mode` with the shipped set. Favorites and the selection
    // tool ship none.
    mtd addShippedPresets(mode: EditMode)
    {
        switch #complete mode
        {
        case .Arrow:     .defaultQuickStyleArrow()
        case .Shape:     .defaultQuickStyleShape()
        case .Image:     .defaultQuickStyleImage()
        case .Step:      .defaultQuickStyleStep()
        case .Line:      .defaultQuickStyleLine()
        case .Polygon:   .defaultQuickStylePolygon()
        case .Text:      .defaultQuickStyleText()
        case .Draw:      .defaultQuickStyleDraw()
        case .Highlight: .defaultQuickStyleHighlight()
        case .PixSel:    .defaultQuickStylePixSel()
        case .Callout:   .defaultQuickStyleCallout()
        case .Favorites: break
        case .Selection: break
        }
    }

    // The presets of the tool `mode`; the selection tool has none of its own.
    mtd styleOf(mode: EditMode)->maybe *QuickStyle
    {
        switch #complete mode
        {
        case .Arrow:     return ref .qsArrow
        case .Shape:     return ref .qsShape
        case .Image:     return ref .qsImage
        case .Step:      return ref .qsStep
        case .Line:      return ref .qsLine
        case .Polygon:   return ref .qsPolygon
        case .Text:      return ref .qsText
        case .Favorites: return ref .qsFavorites
        case .Draw:      return ref .qsDraw
        case .Highlight: return ref .qsHighlight
        case .PixSel:    return ref .qsPixSel
        case .Callout:   return ref .qsCallout
        case .Selection: return null
        }
    }

    // Reports whether the current style can be kept as a preset: this tool keeps styles of its
    // kind, the whole selection carries it, and no saved preset already carries the same
    // properties.
    mtd canAddCurrentStyle()->bool
    {
        let style = .currentStyle
        if not style
        {
            return false
        }

        let model = .main.editModeToModel(.presetMode().mode)
        if not .offersModel(model) or not .selectionMatches(model)
        {
            return false
        }

        for preset in style.forms where preset.isSame(cast(*BaseForm, model))
        {
            return false
        }

        return true
    }

    mtd selectionMatches(form: IForm)->bool
    {
        let capture = .main.getCapture()
        if not capture or capture.selection.isEmpty()
        {
            return true
        }

        for index in capture.selection where not capture.forms[index].isSame(cast(*BaseForm, form))
        {
            return false
        }

        return true
    }

    // Whether the trailing cell offers to keep the style of `model` as a preset: the highlighter
    // only keeps highlighter styles, and a pixel selection has no style worth keeping.
    mtd offersModel(model: *BaseForm)->bool
    {
        switch .main.editMode
        {
        case .Highlight: return model.subKind == .Highlight
        case .PixSel:    return false
        default:         return model.subKind != .Highlight and model.subKind != .PixSel
        }
    }

    // Returns the cell of a chip: the chip less the room of the ring.
    func presetCell(chip: *Wnd)->Math.Rectangle
    {
        var result = chip.clientRect()
        result.inflate(-QuickChipInset)
        return result
    }

    // Paints the sample inside the icon button's shared hover and selection treatment.
    func paintPreset(painter: *Painter, btnp: *QuickButton)
    {
        let colors = btnp.themeColors()
        let cell   = presetCell(btnp)

        painter.setParams(.Antialiased)

        // All saved styles share a ground. The selected preset alone receives a ring.
        let itf       = unwrap btnp.formItf
        let groundLum = luminance(colors.raised)
        let ground    = colors.raised
        painter.fillRoundRect(cell, QuickCellCorner, QuickCellCorner, ground)

        // A mask shows what it does to what it covers.
        if itf is FormImage as image where image.subKind == .None
        {
            paintMaskPattern(painter, cell, image.kind, colors)
            paintPresetKeyboardRing(painter, btnp, cell)
            return
        }

        // Each sample is painted at the zoom and with the sizes its copy chose for the cell.
        var paintForm = QuickStylePaintForm.create(itf)
        defer paintForm.release()
        let preview = unwrap paintForm.itf
        if preview.subKind == .Highlight and groundLum < 0.4
        {
            preview.alpha = Math.max(preview.alpha, QuickDarkHighlightAlpha)
        }

        if preview is FormText as words where words.borderColor == Argb.Zero and needsContrast(words.backColor, groundLum)
        {
            words.borderColor = colors.faintText
        }

        if preview is FormShape as shape where shape.borderColor == Argb.Zero and needsContrast(shape.backColor, groundLum)
        {
            shape.borderColor = colors.softText
            shape.borderSize  = 2
        }

        painter.pushClippingRect(cell)
        painter.pushTransform()
        painter.translateTransform(cell.x, cell.y)
        if preview.subKind == .None and
           (preview is FormShape or
            preview is FormLine or
            preview is FormArrow or
            preview is FormPolygon or
            preview is FormDraw) and
           needsContrast(preview.borderColor, groundLum)
        {
            let ink   = preview.borderColor
            let width = preview.borderSize
            preview.borderColor = colors.softText
            preview.borderSize  = width + 2
            painter.pushTransform()
            painter.translateTransform(QuickCellWidth * 0.5, QuickCellHeight * 0.5)
            painter.scaleTransform(1.14, 1.14)
            painter.translateTransform(-QuickCellWidth * 0.5, -QuickCellHeight * 0.5)
            Capture.paintForm(painter, {}, {0, 0, QuickCellWidth, QuickCellHeight}, preview, zoom: paintForm.zoom, quickMode: paintForm.quick)
            painter.popTransform()
            preview.borderColor = ink
            preview.borderSize  = width
        }

        Capture.paintForm(painter, {}, {0, 0, QuickCellWidth, QuickCellHeight}, preview, zoom: paintForm.zoom, quickMode: paintForm.quick)
        painter.popTransform()
        painter.popClippingRect()

        paintPresetKeyboardRing(painter, btnp, cell)
    }

    // The popover's keyboard choice uses the focus ink; checked state comes from IconButton.
    func paintPresetKeyboardRing(painter: *Painter, btnp: *QuickButton, cell: Math.Rectangle)
    {
        if not btnp.keyChosen
        {
            return
        }

        var ring = cell
        ring.inflate(QuickRingGap + QuickRingWidth * 0.5)
        let r = QuickCellCorner + QuickRingGap + QuickRingWidth * 0.5
        painter.drawRoundRect(ring, r, r, btnp.themeColors().focusRing, QuickRingWidth)
    }

    // Returns how light `color` reads, from 0 to 1.
    func luminance(color: Color)->f32 => (0.299 * cast(f32, color.r) + 0.587 * cast(f32, color.g) + 0.114 * cast(f32, color.b)) / 255

    // Whether a neutral ink disappears into the current preset ground.
    func needsContrast(ink: Color, groundLum: f32)->bool
    {
        if not ink.a
        {
            return false
        }

        let inkLum = luminance(ink)
        return groundLum < 0.4 and inkLum < 0.12 or groundLum > 0.6 and inkLum > 0.9
    }

    // Paints what a mask of `kind` does, in the middle of `cell`: the pixels of a pixelation,
    // the soft pixels of a blur, a solid picture, a magnifier, a captured window.
    func paintMaskPattern(painter: *Painter, cell: Math.Rectangle, kind: FormImageKind, colors: *ThemeColors)
        where ends painter
    {
        let frame = Math.Rectangle{Math.round(cell.horzCenter() - QuickMaskWidth * 0.5), Math.round(cell.vertCenter() - QuickMaskHeight * 0.5), QuickMaskWidth, QuickMaskHeight}
        let dark  = colors.softText
        let pale  = colors.faintText
        switch #complete kind
        {
        case .Pixelate:

            // Hard, separate blocks read as pixelation even at chip size.
            let side = QuickMaskHeight / 4
            let cols = cast(s32, QuickMaskWidth / side)
            for y in 4
            {
                for x in cols
                {
                    let color = (x + y) % 2 ? dark : pale
                    painter.fillRect(Math.Rectangle{frame.x + cast(f32, x) * side, frame.y + cast(f32, y) * side, side, side}, color)
                }
            }

        case .Blur:

            // A soft band, built from translucent strokes, has no hard pixel corners.
            let left  = frame.x + 2
            let right = frame.right() - 2
            let y     = frame.vertCenter()
            painter.drawLine(left, y, right, y, Pen.createSolid(dark.withAlpha(80), 10))
            painter.drawLine(left, y, right, y, Pen.createSolid(dark.withAlpha(120), 6))
            painter.drawLine(left, y, right, y, Pen.createSolid(dark.withAlpha(180), 2))

        case .Image:
            painter.fillRoundRect(frame, 2, 2, colors.text)

        case .Zoom:
            let r  = QuickMaskHeight * 0.36
            let cx = frame.horzCenter() - 2
            let cy = frame.vertCenter() - 2
            painter.drawCircle(cx, cy, r, dark, 1.8)
            painter.drawLine(cx + r * 0.72, cy + r * 0.72, cx + r * 1.5, cy + r * 1.5, dark, 2.2)

        case .Capture:
            painter.drawRoundRect(frame, 2, 2, dark, 1.5)
            painter.fillRect(Math.Rectangle{frame.x, frame.y, frame.width, 4}, dark)
        }
    }

    // Paints the save chip, a hairline cell and its "+", or the chip opening every preset and
    // its "•••".
    func paintAddPreset(painter: *Painter, btnp: *QuickButton, more = false)
        where ends painter
    {
        let colors  = btnp.themeColors()
        let metrics = btnp.themeMetrics()
        let cell    = presetCell(btnp)
        painter.setParams(.Antialiased)
        painter.drawRoundRect(cell, QuickCellCorner, QuickCellCorner, colors.line, metrics.separator_HairlineSize)
        paintPresetKeyboardRing(painter, btnp, cell)
        var icon = btnp.theme().icon(more ? ThemeIcons.More : ThemeIcons.Plus, AddGlyphSize)
        icon.paint(painter, Math.round(cell.horzCenter() - AddGlyphSize * 0.5), Math.round(cell.vertCenter() - AddGlyphSize * 0.5), colors.softText)
    }

    // Adds the cell of one preset to `parent`, the row when null; checking it applies the preset to
    // the tool and to the selection.
    #[Swag.Discardable]
    mtd addPresetButton(form: IForm, parent: maybe *Wnd = null, isTransient = false)->*QuickButton
        where me keeps parent
        where ends any Wnd.children
        where ends parent.children
    {
        with let button = Wnd.create!{QuickButton}(parent orelse me.layout, null, {0, 0, QuickChipWidth, QuickChipHeight})
        {
            .updateFlags(.Radio)
            .setForm(.RoundedRectangle)
            .backgroundStyle = .Transparent

            .setCheckIndicator(.Full)
            .formItf     = form
            .quickWnd    = me
            .isTransient = isTransient
            .focusPolicy = .Inner
            var name: String
            if me.currentStyle
            {
                name = me.currentStyle.nameOf(me.currentStyle.indexOf(form))
            }

            .toolTip = isTransient ? "" : (name.isEmpty() ? appStrings().tip_QuickStyleActions : Format.toString(appStrings().ui_QuickStyleTip, name))

            .iconPainter     = func(button, bc, _, _) { paintPreset(bc.painter, assume cast(*QuickButton, button)) }
            .sigRightPressed += func(button) { button.quickWnd.btnPopup(button.isTransient ? null : button, button.surfaceRect().center()) }
        }

        button.sigCheckedChanged += func(button)
        {
            if not button.isChecked
            {
                return
            }

            if button.isTransient
            {
                return
            }

            button.quickWnd.sendPresetCommand(ActionQuickStyle.Apply, unwrap button.formItf, fromPopover: button.inPopover)
        }

        return button
    }

    // Applies the preset `it` to the tool and to the selection, as one step of the history, and
    // counts the use: the presets used most lead the row.
    mtd applyPreset(it: IForm, fromPopover = false)
    {
        .main.updateModel(it)

        let capture = unwrap .main.getCapture()
        if not capture.selection.isEmpty()
        {
            with let undo = capture.newUndo(.SetFormFromModel)
            {
                .mdlType  = Swag.kindOf(it)
                .mdlValue = MainWnd.newFormFromForm(it)
            }

            capture.pushUndo(undo)
        }

        // The use is counted, but a row chosen from stays as it is: a preset that jumped to the
        // front under the pointer would leave another one where the next click lands. The row
        // takes the order of the uses when it is built again. A preset chosen from the popover
        // comes into the row at once.
        if .currentStyle
        {
            discard .currentStyle.countUse(.currentStyle.indexOf(it))
            if fromPopover
            {
                if .moreButton
                {
                    .moreButton.hidePopup()
                }

                .updateQuickStyles(forceRebuild: true)
            }
        }

        .updateSelection()
        .main.updateState()
    }

    // Adds the chip opening every preset of the tool in a popover, shown when the row cannot hold
    // them all.
    mtd addMoreButton()
    {
        with let btn = Wnd.create!{QuickButton}(me.layout, null, {0, 0, QuickChipWidth, QuickChipHeight})
        {
            .updateFlags(.Popup)
            .isMore   = true
            .quickWnd = me
            .toolTip  = appStrings().tip_AllQuickStyles
            .setForm(.RoundedRectangle)
            .setCheckIndicator(.Full)
            .setArrowPosition(.None)
            .backgroundStyle = .Transparent
            .focusPolicy     = .Inner
            .iconPainter     = func(button, bc, _, _) { paintAddPreset(bc.painter, assume cast(*QuickButton, button), more: true) }
        }

        btn.sigPopupRequested += func|quick = me|(button)
        {
            quick.openAllPresets(assume cast(*QuickButton, button))
        }

        // Down on the chip opens the popover, and the keys go on in it.
        btn.hookOnEvent = func|quick = me|(button, evt)->bool
        {
            if evt is KeyEvent as key where key.kind == .Pressed and key.key == .Down and quick.allPresets == null
            {
                quick.openAllPresets(assume cast(*QuickButton, button))
                key.accepted = true
                return true
            }

            return false
        }

        btn.sigPopupClosed += func|quick = me|(_)
        {
            quick.allPresets = null
        }

        .moreButton = btn
    }

    // Returns the chips the grid shows, from top to bottom and left to right.
    mtd rowCells()->Array!{*QuickButton}
    {
        var result: #returntype
        for c in .layout.children where not c.isPendingDestroy and c.isLocallyVisible()
        {
            result.add(assume cast(*QuickButton, c))
        }

        result.sort(func(a, b: *QuickButton)->s32
        {
            if a.position.y != b.position.y
            {
                return a.position.y < b.position.y ? -1 : 1
            }

            return a.position.x < b.position.x ? -1 : (a.position.x > b.position.x ? 1 : 0)
        })
        return result
    }

    // Moves the keys to chip `index` of the row, which is ringed; past the end, to none.
    mtd chooseRowCell(index: u64)
    {
        let cells = .rowCells()
        .keyCell = index < cells.count ? index : Swag.U64.Max
        for cell, i in cells
        {
            cell.keyChosen = i == .keyCell
            cell.invalidate()
        }
    }

    // Returns where the keys enter the row: the preset in force, or the first chip.
    mtd rowStart()->u64
    {
        for cell, i in .rowCells() where cell.isChecked
        {
            return i
        }

        return 0
    }

    // Answers the keys while the grid holds the keyboard. Arrows move among the chips; Enter
    // or Space applies the preset the keys stand on, opens the popover on "•••" and keeps the
    // current style on "+"; Down on "•••" opens the popover too.
    mtd onRowEvent(evt: IEvent)->bool
    {
        if evt is FocusEvent as focus
        {
            if focus.kind == .Gained
            {
                .chooseRowCell(.rowStart())
            }
            else if focus.kind == .Lost and .allPresets == null
            {
                .chooseRowCell(Swag.U64.Max)
            }

            return false
        }

        let key = catch cast(maybe *KeyEvent, evt) orelse null
        if not key or key.kind != .Pressed or not key.modifiers.equals(.None)
        {
            return false
        }

        let cells = .rowCells()
        if .keyCell >= cells.count
        {
            .keyCell = .rowStart()
        }

        if .keyCell >= cells.count
        {
            return false
        }

        let cell = cells[.keyCell]

        switch key.key
        {
        case .Left:
            if cell.position.x > 0
            {
                .chooseRowCell(.keyCell - 1)
            }

        case .Right:
            if .keyCell + 1 < cells.count and cells[.keyCell + 1].position.y == cell.position.y
            {
                .chooseRowCell(.keyCell + 1)
            }

        case .Up:
            let perRow = cast(u64, Math.max(1, cast(s32, Math.floor((.position.width + 0.5) / QuickChipWidth))))
            if .keyCell >= perRow
            {
                .chooseRowCell(.keyCell - perRow)
            }

        case .Down:
            let perRow = cast(u64, Math.max(1, cast(s32, Math.floor((.position.width + 0.5) / QuickChipWidth))))
            if .keyCell + perRow < cells.count
            {
                .chooseRowCell(.keyCell + perRow)
            }
            else if cell.isMore and .allPresets == null
            {
                .openAllPresets(cell)
            }

        case .Return, .Space:
            if cell.isMore
            {
                if .allPresets == null
                {
                    .openAllPresets(cell)
                }
            }
            else if cell.isModel
            {
                .sendCommandEvent(ActionQuickStyle.Keep)
            }
            else if cell.isTransient
            {
                // This cell represents the live properties; only its adjacent "+" persists them.
            }
            else
            {
                .sendPresetCommand(ActionQuickStyle.Apply, unwrap cell.formItf)
                .chooseRowCell(.rowStart())
            }

        default:
            return false
        }

        key.accepted = true
        return true
    }

    // Opens every preset of the tool in a popover under `button`, in rows as wide as the inspector
    // row; the preset in force is ringed there too.
    mtd openAllPresets(button: *QuickButton)
    {
        let style = .currentStyle
        if not style
        {
            return
        }

        let model       = .main.editModeToModel(.presetMode().mode)
        let showCurrent = .canAddCurrentStyle()
        let count       = style.forms.count + (showCurrent ? 2 : 0)

        // Use four columns when five would leave holes without saving a row.
        let wide       = cast(u64, QuickPopoverColumns)
        let narrow     = wide - 1
        let wideRows   = (count + wide - 1) / wide
        let narrowRows = (count + narrow - 1) / narrow
        let perRow     = narrowRows == wideRows ? narrow : wide
        let rows       = (count + perRow - 1) / perRow
        let width      = cast(f32, Math.min(count, perRow)) * QuickChipWidth + 2 * QuickPopoverPad
        let height     = cast(f32, rows) * QuickChipHeight + 2 * QuickPopoverPad
        let frame      = button.createAnchorPopup(width, height)
        with let body  = Wnd.create!{PresetPopover}(frame, null, {})
        {
            .dockStyle       = .Center
            .backgroundStyle = .Transparent
            .focusPolicy     = .Tab
            .wndFlags        |= .NoFocusRing
            .quick           = me
            .columns         = perRow
        }

        .allPresets = body

        let mode   = .presetMode().mode
        var offset = 0_u64
        if showCurrent
        {
            let current = .addPresetButton(model, body, isTransient: true)
            current.inPopover = true
            current.setPosition(Math.Rectangle{QuickPopoverPad, QuickPopoverPad, QuickChipWidth, QuickChipHeight})
            current.setChecked(true)
            offset = 1
        }

        for it, i in style.forms
        {
            let cell = .addPresetButton(it, body)
            cell.inPopover = true
            let item = i + offset
            cell.setPosition(Math.Rectangle{QuickPopoverPad + cast(f32, item % perRow) * QuickChipWidth, QuickPopoverPad + cast(f32, item / perRow) * QuickChipHeight, QuickChipWidth, QuickChipHeight})
            cell.setChecked(.selectionMatches(it) and
                            mode == MainWnd.formToolMode(it) and
                            it.isSame(.main.modelFor(Swag.kindOf(it))))
        }

        // "+" closes the popover too, keeping the current style as a new preset.
        if showCurrent
        {
            let i   = style.forms.count + offset
            let add = .addModelButton(model, body)
            add.inPopover = true
            add.setPosition(Math.Rectangle{QuickPopoverPad + cast(f32, i % perRow) * QuickChipWidth, QuickPopoverPad + cast(f32, i / perRow) * QuickChipHeight, QuickChipWidth, QuickChipHeight})
        }

        // The keys stand on the preset in force, or on the first one.
        var start = 0_u64
        for c, i in body.children
        {
            if (assume cast(*QuickButton, c)).isChecked
            {
                start = i
            }
        }

        body.choose(start)
        body.setFocus()
    }

    // Adds the chip keeping the current style of the tool as a new preset to `parent`, the row
    // when null.
    #[Swag.Discardable]
    mtd addModelButton(form: IForm, parent: maybe *Wnd = null)->*QuickButton
        where me keeps parent
        where ends any Wnd.children
        where ends parent.children
    {
        with let btn = Wnd.create!{QuickButton}(parent orelse me.layout, null, {0, 0, QuickChipWidth, QuickChipHeight})
        {
            .isModel = true
            .formItf = form
            .toolTip = appStrings().tip_AddQuickStyle
            .setForm(.RoundedRectangle)
            .setCheckIndicator(.Full)
            .backgroundStyle = .Transparent
            .focusPolicy     = .Inner
            .iconPainter     = func(button, bc, _, _) { paintAddPreset(bc.painter, assume cast(*QuickButton, button)) }
        }

        btn.sigPressed += func|quickWnd = me|(_) { quickWnd.sendCommandEvent(ActionQuickStyle.Keep) }
        return btn
    }

    // Keeps the current style of the tool, or of the selection, as a new preset.
    mtd addCurrentStyle()
    {
        let style = .currentStyle
        if not style
        {
            return
        }

        style.add(.main.newFormFromModel(.presetMode().mode))
        if .moreButton
        {
            .moreButton.hidePopup()
        }

        .updateQuickStyles(forceRebuild: true)
    }

    // Shows the quick styles of the active tool, rebuilding the buttons when the set changed or
    // `forceRebuild` asks for it.
    mtd updateQuickStyles(forceRebuild = false)
    {
        let presets   = .presetMode()
        let prevStyle = .currentStyle
        let style     = presets.found ? .styleOf(presets.mode) : null
        if not style
        {
            // A selection of several kinds has no preset in common: the row leaves.
            for c in .layout.children
            {
                c.destroy()
            }

            .currentStyle = null
            .moreButton   = null
            if .isVisible()
            {
                .hide()
                .parent?.applyLayout()
            }

            return
        }

        .currentStyle = style
        if not .isVisible()
        {
            .show()
            .parent?.applyLayout()
        }

        let formItf = .main.editModeToModel(presets.mode)

        // Light path: same style target and same button population. Destroying and
        // recreating every button is only needed when the style set itself changed;
        // check states and the model button repaint from live data.
        let showCurrent = .canAddCurrentStyle()
        let wantBtns    = style.forms.count + 1 + (showCurrent ? 2 : 0)
        var liveBtns    = 0_u64
        for c in .layout.children where not c.isPendingDestroy
        {
            liveBtns += 1
        }

        if not forceRebuild and style == prevStyle and liveBtns == wantBtns
        {
            .updateSelection()
            return
        }

        for c in .layout.children
        {
            c.destroy()
        }

        .moreButton = null
        if showCurrent
        {
            .addPresetButton(formItf, isTransient: true)
        }

        for it in style.forms
        {
            .addPresetButton(it)
        }

        .addMoreButton()
        if showCurrent
        {
            .addModelButton(formItf)
        }

        .updateSelection()
        .fitChips()
    }

    // Lays the chips in two rows across the width of the inspector column: the style in force
    // when no preset carries it, the presets the row holds, the most recently chosen first,
    // "•••" when some are left out, and "+" last.
    mtd fitChips()
    {
        if .layout == null
        {
            return
        }

        var presets:   Array!{*Wnd}
        var transient: maybe *Wnd
        var more:      maybe *Wnd
        var model:     maybe *Wnd
        for c in .layout.children where not c.isPendingDestroy
        {
            let button = assume cast(*QuickButton, c)
            if button.isMore
            {
                more = c
            }
            else if button.isModel
            {
                model = c
            }
            else if button.isTransient
            {
                transient = c
            }
            else
            {
                presets.add(c)
            }
        }

        // Keep the live style and its save action first; overflow only saved presets.
        let perRow = cast(u64, Math.max(1, cast(s32, Math.floor((.position.width + 0.5) / QuickChipWidth))))
        var fixed  = 0_u64
        if transient
        {
            fixed += 1
        }

        if model
        {
            fixed += 1
        }

        // A lone chip makes the second row look unfinished. Text also stays on one row: its
        // saved sizes and colours can share a glyph, so extra choices belong in the popover.
        // Keep fixed cells visible and put remaining saved styles behind "more".
        let total      = presets.count + fixed
        let sparseTail = total == perRow + 1 and perRow > fixed + 1
        let textRow    = .currentStyle == ref .qsText and perRow > fixed
        let capacity   = textRow or sparseTail ? perRow : perRow * QuickVisibleRows
        let all        = presets.count + fixed <= capacity
        let shown      = all ? presets.count : (capacity > fixed ? capacity - fixed - 1 : 0)

        var index = 0_u64
        if transient
        {
            transient.show(true)
            transient.setPosition(Math.Rectangle{cast(f32, index % perRow) * QuickChipWidth, cast(f32, index / perRow) * QuickChipHeight, QuickChipWidth, QuickChipHeight})
            index += 1
        }

        for c, i in presets
        {
            c.show(i < shown)
            if i < shown
            {
                c.setPosition(Math.Rectangle{cast(f32, index % perRow) * QuickChipWidth, cast(f32, index / perRow) * QuickChipHeight, QuickChipWidth, QuickChipHeight})
                index += 1
            }
        }

        if more
        {
            let showMore = not all and capacity > fixed
            more.show(showMore)
            if showMore
            {
                more.setPosition(Math.Rectangle{cast(f32, index % perRow) * QuickChipWidth, cast(f32, index / perRow) * QuickChipHeight, QuickChipWidth, QuickChipHeight})
                index += 1
            }
        }

        // "+" ends the row: it keeps the style in force, which stands first, as one more preset.
        if model
        {
            model.show(true)
            model.setPosition(Math.Rectangle{cast(f32, index % perRow) * QuickChipWidth, cast(f32, index / perRow) * QuickChipHeight, QuickChipWidth, QuickChipHeight})
            index += 1
        }

        let rows = Math.max(1, (index + perRow - 1) / perRow)
        .layout.setPosition(Math.Rectangle{0, 0, .position.width, cast(f32, rows) * QuickChipHeight})
        .setScrollSize(0, 0)
        let wanted = cast(f32, rows) * QuickChipHeight + .themeMetrics().inspector_RowGap
        if .position.height != wanted
        {
            .resize(.position.width, wanted)
            .parent?.applyLayout()
        }
    }
}
