using Core

// Single source of truth mapping a form type to its edit mode and to the tool
// contexts it can serve as a model for. Every mode<->type<->model lookup below
// derives from this table; MainWnd.mdlByType is built in the same order.
struct FormDesc
{
    type:         typeinfo
    mode:         EditMode
    canHighlight: bool
    canPixSel:    bool
}

const FormRegistry: [?] FormDesc = [
    FormDesc{FormShape, EditMode.Shape, true, true},
    FormDesc{FormArrow, EditMode.Arrow, false, false},
    FormDesc{FormLine, EditMode.Line, true, false},
    FormDesc{FormPolygon, EditMode.Polygon, true, true},
    FormDesc{FormText, EditMode.Text, false, false},
    FormDesc{FormDraw, EditMode.Draw, true, true},
    FormDesc{FormStep, EditMode.Step, false, false},
    FormDesc{FormImage, EditMode.Image, false, false},
    FormDesc{FormCallout, EditMode.Callout, false, false}]

func formDescIndex(type: typeinfo)->u64
{
    for i in FormRegistry.count
    {
        if FormRegistry[i].type == type
        {
            return i
        }
    }

    unreachable
}

func formDescIndexOfMode(mode: EditMode)->u64
{
    for i in FormRegistry.count
    {
        if FormRegistry[i].mode == mode
        {
            return i
        }
    }

    unreachable
}

impl MainWnd
{
    mtd updateModelValues(f: IForm)
        where .mdlFormStep keeps f
    {
        switch f
        {
        case FormStep as b:
            .mdlFormStep    = deref b
            .mdlFormStep.ws = b.w
            .mdlFormStep.hs = b.h
        }
    }

    // The model of a given form type: an interface over the corresponding
    // `mdlFormX` field, registered lazily so any way of constructing a MainWnd
    // (including the test fixtures) gets a valid mapping
    mtd modelFor(type: typeinfo)->IForm
    {
        if .mdlByType.isEmpty()
        {
            // FormRegistry order
            .mdlByType.add(.mdlFormShape)
            .mdlByType.add(.mdlFormArrow)
            .mdlByType.add(.mdlFormLine)
            .mdlByType.add(.mdlFormPolygon)
            .mdlByType.add(.mdlFormText)
            .mdlByType.add(.mdlFormDraw)
            .mdlByType.add(.mdlFormStep)
            .mdlByType.add(.mdlFormImage)
            .mdlByType.add(.mdlFormCallout)
        }

        return .mdlByType[formDescIndex(type)]
    }

    // Copy the full form into its model field: the model is the style+content
    // template used to create the next form of that type
    mtd copyFormToModel(f: IForm)
    {
        switch #complete f
        {
        case FormShape as b:
            .mdlFormShape = deref b

        case FormImage as b:
            .mdlFormImage = deref b

        case FormStep as b:
            .mdlFormStep    = deref b
            .mdlFormStep.ws = b.w
            .mdlFormStep.hs = b.h

        case FormArrow as b:
            .mdlFormArrow = deref b

        case FormLine as b:
            .mdlFormLine = deref b

        case FormPolygon as b:
            .mdlFormPolygon = deref b

        case FormText as b:
            .mdlFormText = deref b

            // The model is the style the next text form starts from, not the geometry of this
            // one: the glyph outlines belong to the text they were built for, and the next form
            // builds its own. Kept, they make selecting a text form copy every contour of it.
            .mdlFormText.paths.clear()
            .mdlFormText.borderPaths.clear()
            .mdlFormText.ringPaths.clear()
            .mdlFormText.isDirty = true

        case FormDraw as b:
            .mdlFormDraw = deref b

        case FormCallout as b:
            .mdlFormCallout = deref b
        }
    }

    // Makes `f` the model of the tool that draws its kind of form, and of the favorites.
    mtd updateModel(f: IForm)
    {
        let form: *BaseForm = f

        if form.subKind == .Highlight
        {
            .mdlHighlight = f
        }
        else if form.subKind == .PixSel
        {
            .mdlPixSel = f
        }

        .copyFormToModel(f)

        let desc = FormRegistry[formDescIndex(Swag.kindOf(f))]
        let mdl  = .modelFor(Swag.kindOf(f))
        .mdlFavorite = mdl
        if desc.canHighlight
        {
            .mdlHighlight = mdl
        }

        if desc.canPixSel
        {
            .mdlPixSel = mdl
        }
    }

    // Switches to the tool that draws forms like `f`.
    mtd updateEditMode(f: IForm)
    {
        if .editMode == .Favorites
        {
            .mdlFavorite = .modelFor(Swag.kindOf(f))
            return
        }

        let form: *BaseForm = f
        if form.subKind == .Highlight
        {
            .editMode = .Highlight
            return
        }
        else if form.subKind == .PixSel
        {
            .editMode = .PixSel
            return
        }

        .editMode = formToEditMode(f)
    }

    func formToEditMode(f: IForm)->EditMode => FormRegistry[formDescIndex(Swag.kindOf(f))].mode

    // Returns the tool that draws `f`: the highlighter and the pixel selection draw forms of other
    // kinds, which their sub-kind tells apart.
    func formToolMode(f: IForm)->EditMode
    {
        let form: *BaseForm = f
        switch form.subKind
        {
        case .Highlight: return .Highlight
        case .PixSel:    return .PixSel
        case .None:      return formToEditMode(f)
        }
    }

    mtd editModeToModel(mode: EditMode)->IForm
    {
        switch mode
        {
        case .Favorites, .Selection: return .mdlFavorite
        case .Highlight: return .mdlHighlight
        case .PixSel:    return .mdlPixSel
        default:         return .modelFor(FormRegistry[formDescIndexOfMode(mode)].type)
        }
    }

    // Creates a form of the kind `mode` draws, styled as its model. `clear` drops the content the
    // model holds, such as its text, and keeps only its style.
    mtd newFormFromModel(mode: EditMode, clear = false)->IForm
    {
        // Clone the model of the given mode, whatever its concrete type
        let mdlItf         = .editModeToModel(mode)
        let mdlType        = Swag.kindOf(mdlItf)
        let storage        = Memory.new(mdlType)
        let result         = unwrap Swag.makeInterface(storage, mdlType, IForm)
        let mdl: *BaseForm = result
        mdlItf.copy(mdl, mdlItf)

        // A new form starts without the model content, just its style
        if clear
        {
            switch mdl
            {
            case FormImage as image:     image.image.release()
            case FormPolygon as polygon: polygon.points.clear()
            case FormDraw as draw:       draw.points.clear()
            case FormCallout as callout: callout.text.clear()
            }
        }

        return result
    }

    func newFormFromForm(it: IForm)->*BaseForm
    {
        let type    = Swag.kindOf(it)
        let storage = Memory.new(type)
        let view    = unwrap Swag.makeInterface(storage, type, IForm)
        let mdlValue: *BaseForm = view
        it.copy(mdlValue, it)
        return mdlValue
    }
}
