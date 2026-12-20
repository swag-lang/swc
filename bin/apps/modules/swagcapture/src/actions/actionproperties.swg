using Core, Gui, Pixel

// Changes the properties presented by the inspector and the selection bar.
struct ActionProperties {}

impl ActionProperties
{
    const CommandPrefix = "capture.properties."

    const Color         = "capture.properties.color"
    const Choice        = "capture.properties.choice"
    const ImageKind     = "capture.properties.imageKind"
    const StepNumber    = "capture.properties.stepNumber"
    const TextAlignment = "capture.properties.textAlignment"

    const Ids = [Color, Choice, ImageKind, StepNumber, TextAlignment]
}

private struct ColorOptions { slot: ColorSlot; argb: u32; undoGroup: u64 }
private struct ChoiceOptions { row: ChoiceRow; value: u32 }
private struct ImageKindOptions { kind: FormImageKind }
private struct StepNumberOptions { number: u32 }
private struct TextAlignmentOptions { align: FormTextAlign; vertical: bool }

func sendColorCommand(main: *MainWnd, slot: ColorSlot, color: Color, undoGroup: u64)
{
    let role  = Format.toString("--slot=%", Reflection.enumName(ColorSlot, ref slot, fullyQualified: false))
    let argb  = Format.toString("--argb=%", cast(u32, color.argb))
    let group = Format.toString("--undo-group=%", undoGroup)
    main.sendCommandEvent(ActionProperties.Color, [role.toString(), argb.toString(), group.toString()])
}

func sendStyleChoice(main: *MainWnd, row: ChoiceRow, value: u32)
{
    let name   = Format.toString("--row=%", Reflection.enumName(ChoiceRow, ref row, fullyQualified: false))
    let option = Format.toString("--value=%", value)
    main.sendCommandEvent(ActionProperties.Choice, [name.toString(), option.toString()])
}

private func canSetColor(prop: *PropWnd, slot: ColorSlot)->bool
{
    let form           = prop.getSelectedBaseForm()
    let formType       = prop.getSelectedFormType()
    let pixelSelection = form.subKind == .PixSel
    let stroke         = formType == FormLine or formType == FormArrow or formType == FormDraw
    let highlight      = form.subKind == .Highlight
    switch #complete slot
    {
    case .Border:
        return not pixelSelection and (not highlight or stroke)

    case .StrokeOutline:
        return stroke and not pixelSelection and not highlight

    case .CalloutText:
        return formType == FormCallout

    case .Fill:
        if not pixelSelection and formType == FormImage
        {
            return (assume cast(*FormImage, form)).kind == .Image
        }

        return pixelSelection or not stroke
    }
}

private func canSetChoice(prop: *PropWnd, row: ChoiceRow)->bool
{
    let formType = prop.getSelectedFormType()
    switch #complete row
    {
    case .ShapeKind:         return formType == FormShape
    case .StepKind:          return formType == FormStep
    case .Dash:              return prop.allSelectedDash()
    case .StartCap, .EndCap: return formType == FormLine or formType == FormArrow
    }
}

impl IActionUI for ActionProperties
{
    acceptOwnCmdIds()

    mtd impl update(cxt: ActionContext, evt: *CommandStateEvent)->bool
    {
        let main  = mainWndOf(cxt)
        let texts = appStrings()
        evt.hidden        = main.libraryMode or main.inPlaceEdit or main.propWnd == null
        evt.updatedFields |= .Name | .Icon | .Hidden | .Disabled
        if not evt.hidden
        {
            let formType = main.propWnd.getSelectedFormType()
            switch cxt.id
            {
            case .Choice:
                evt.hidden = not canSetChoice(main.propWnd, .ShapeKind) and
                             not canSetChoice(main.propWnd, .StepKind) and
                             not canSetChoice(main.propWnd, .Dash) and
                             not canSetChoice(main.propWnd, .StartCap)

            case .ImageKind:
                evt.hidden = formType != FormImage

            case .StepNumber:
                evt.hidden = formType != FormStep

            case .TextAlignment:
                evt.hidden = not main.selectedTextStyle().found
            }
        }

        evt.argumentRequired = true
        switch cxt.id
        {
        case .Color:
            evt.name         = texts.act_SetColor
            evt.argumentHelp = "Use --slot (Border, StrokeOutline, Fill or CalloutText) and --argb (a 32-bit ARGB color)."

        case .Choice:
            evt.name         = texts.act_SetStyleChoice
            evt.argumentHelp = "Use --row (ShapeKind, StepKind, Dash, StartCap or EndCap) and --value (the zero-based style value)."

        case .ImageKind:
            evt.name         = texts.act_SetImageKind
            evt.argumentHelp = "Use --kind (Image, Blur, Pixelate, Zoom or Capture)."

        case .StepNumber:
            evt.name         = texts.act_SetStepNumber
            evt.argumentHelp = "Use --number from 1 to 999."

        case .TextAlignment:
            evt.name         = texts.act_SetTextAlignment
            evt.argumentHelp = "Use --align (LeftTop, Center or RightBottom). Use --vertical for vertical alignment."
        }

        evt.icon     = main.theme().icon(.Edit)
        evt.disabled = evt.hidden
        return true
    }

    mtd impl execute(cxt: ActionContext)->bool
    {
        let main = mainWndOf(cxt)
        if main.libraryMode or main.inPlaceEdit or main.propWnd == null
        {
            return true
        }

        let prop = main.propWnd
        switch cxt.id
        {
        case .Color:
            var options: ColorOptions
            let parsed = catch CommandLine.parse(ref options, cxt.arguments) { return true; }
            if parsed.isSet(ref options.slot) and
               parsed.isSet(ref options.argb) and
               canSetColor(prop, options.slot)
            {
                prop.setSlotColor(options.slot, Pixel.Color.fromArgb(options.argb), true, options.undoGroup)
                if main.miniBar != null
                {
                    main.miniBar.invalidate()
                }
            }

        case .Choice:
            var options: ChoiceOptions
            let parsed = catch CommandLine.parse(ref options, cxt.arguments) { return true; }
            if parsed.isSet(ref options.row) and
               parsed.isSet(ref options.value) and
               canSetChoice(prop, options.row)
            {
                for index in PropWnd.choiceCount(options.row) where PropWnd.choiceValue(options.row, index) == options.value
                {
                    prop.applyChoice(options.row, options.value)
                    break
                }
            }

        case .ImageKind:
            var options: ImageKindOptions
            let parsed = catch CommandLine.parse(ref options, cxt.arguments) { return true; }
            if let image = prop.getSelectedForm!{FormImage}() where parsed.isSet(ref options.kind) and image.subKind == .None
            {
                prop.pushTypedValue(cast(u32, options.kind), FormImage, #nameof(FormImage.kind), true)
            }

        case .StepNumber:
            var options: StepNumberOptions
            discard catch CommandLine.parse(ref options, cxt.arguments) { return true; }
            if options.number >= 1 and options.number <= 999 and prop.getSelectedFormType() == FormStep
            {
                prop.pushTypedValue(options.number, FormStep, #nameof(FormStep.index), true)
            }

        case .TextAlignment:
            var options: TextAlignmentOptions
            let parsed = catch CommandLine.parse(ref options, cxt.arguments) { return true; }
            let style  = main.selectedTextStyle()
            if parsed.isSet(ref options.align) and style.found
            {
                let field = options.vertical ? #nameof(FormText.alignVert) : #nameof(FormText.alignHorz)
                prop.pushTypedValue(cast(u32, options.align), style.type, field, true)
            }
        }

        return true
    }
}
