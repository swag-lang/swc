// Use --dark for Encre or --light for Papier to inspect the property editor.
using Core, Gui, Pixel
using Properties

const W                = 1360
const H                = 900
const RootMargin       = 24.0
const PageTop          = 88.0
const PageBottomMargin = 40.0
const SplitGap         = 24.0
const InspectorWidth   = 560.0
const ThemeButtonWidth = 152.0
const HeaderGap        = 18.0
const NumCards         = 3

// ---------------------------------------------------------------------------
// Data. A single struct edited several instances at a time (multi-selection),
// organised with nested category subgroups and the Heading / Gap / HelpBox
// decorators — all declared right in the struct.
// ---------------------------------------------------------------------------

enum CardShape
{
    Card
    Banner
    Pill
}

enum ShadowKind
{
    None
    Soft
    Hard
}

#[Swag.EnumFlags]
enum CardBadge
{
    #[Description("Draw a small accent dot in the corner.")]
    Accent

    #[Description("Draw an outline ring around the card.")]
    Ring

    #[Description("Draw a small state tag in the upper right.")]
    Tag
}

// A tiny value type given a bespoke editor through the registry (see RatingEditor).
#[Swag.Using(Gui.Properties)]
struct Rating
{
    value: s32 = 3
}

#[Swag.Using(Gui.Properties)]
struct SceneCard
{
    #[Name("Label"), Description("Caption drawn on the card.")]
    label: String

    // Transform group, with a nested "Advanced" subgroup ("Transform/Advanced").
    #[Category("Transform"), Description("Offset from the slot center.")]
    offset: Math.Point = {0, 0}

    #[SliderMinMax(0.5, 1.8), Description("Uniform scale factor.")]
    scale: f32 = 1.0

    #[Category("Transform/Advanced"), SliderMinMax(0.2, 1.0), Description("Overall opacity.")]
    opacity: f32 = 1.0

    // Style group: opens with a HelpBox note, then later a Gap + Heading "Shadow" sub-divider.
    #[Category("Style"), HelpBox("These settings control how the card is drawn."), Description("Overall shape."), RecalcLayout]
    shape: CardShape = CardShape.Card

    #[Properties.Opaque, Description("Fill color. The editor uses the ColorPicker popup.")]
    fill: Color = Argb.CornflowerBlue

    #[SliderMinMax(0, 42), Description("Corner radius (card & banner shapes).")]
    radius: f32 = 16

    #[SliderMinMax(0, 1), Description("0 = glossy highlight, 1 = fully matte.")]
    roughness: f32 = 0.4

    #[Gap(14), Heading("Shadow"), Description("Cast a drop shadow under the card."), RecalcLayout]
    castShadow: bool = true

    #[Description("Shadow softness. Disabled when the shadow is off.")]
    shadowKind: ShadowKind = ShadowKind.Soft

    // A second nested subgroup: "Style/Advanced".
    #[Category("Style/Advanced"), Description("Optional badges drawn on the card.")]
    badges: CardBadge = CardBadge.Accent | CardBadge.Tag

    #[Name("Rating"), Description("Custom editor registered for the Rating type (click a pip).")]
    quality: Rating = {4}
}

impl IPropertyNotify for SceneCard
{
    // Conditional enable: radius is meaningless for a pill, shadow softness only when shadows are on.
    mtd impl isItemEnabled(_: *Properties, item: *PropertiesItem)->bool
    {
        switch item.typeValue.name
        {
        case #nameof(SceneCard.radius):     return .shape != CardShape.Pill
        case #nameof(SceneCard.shadowKind): return .castShadow
        }

        return true
    }

    // Per-field validation, surfaced by the grid as an accent bar + tooltip.
    mtd impl validateItem(_: *Properties, item: *PropertiesItem)->PropValidationResult
    {
        switch item.typeValue.name
        {
        case #nameof(SceneCard.label):
            if .label.isEmpty()
            {
                return {.Error, "A label is required."}
            }

        case #nameof(SceneCard.scale):
            if .scale >= 1.6
            {
                return {.Warning, "Large cards may overflow their slot."}
            }
        }

        return {}
    }
}

// ---------------------------------------------------------------------------
// State
// ---------------------------------------------------------------------------

var app:           Application
var g_Surface:     maybe *Surface
var g_View:        maybe *Wnd
var g_Title:       maybe *Label
var g_SubTitle:    maybe *Label
var g_ThemeButton: maybe *PushButton
var g_PageView:    maybe *Wnd
var g_Footer:      maybe *Label
var g_DarkTheme:   bool
var g_StatusText:  String

var g_Cards:       [NumCards] SceneCard
var g_CardCount:   s32 = 2
var g_DisplayMode: PropertiesKind = .Grid
var g_Filter:      String

var g_ObjHost:      maybe *Wnd
var g_PropCtrl:     maybe *PropertiesCtrl
var g_Props:        maybe *Properties
var g_Preview:      maybe *Wnd
var g_DisplayCombo: maybe *ComboBox
var g_CountCombo:   maybe *ComboBox

var g_TestFrame: s32
var g_TestStep:  s32

// ---------------------------------------------------------------------------
// Small helpers
// ---------------------------------------------------------------------------

func setLabelTextStyle(label: *Label, horizontal = StringHorzAlignment.Left, vertical = StringVertAlignment.Center)
{
    label.setTextAlignment(horizontal, vertical)
}

func createText(parent: *Wnd, text: string, rect: Math.Rectangle, flags = LabelFlags.None)->*Label
{
    let label = Label.create(parent, text, rect, null, flags)
    setLabelTextStyle(label, .Left, .Center)
    return label
}

func createPanel(parent: *Wnd, title, subtitle: string, rect: Math.Rectangle)->*FrameWnd
{
    let frame = Wnd.create!{FrameWnd}(parent, rect)
    frame.setFrameForm(.Round)
    frame.setFrameFlags(.Borders)

    let view = frame.createView!{Wnd}()
    discard createText(view, title, Math.Rectangle{16, 10, rect.width - 32, 24})
    let help = createText(view, subtitle, Math.Rectangle{16, 36, rect.width - 32, 42}, .WordWrap | .SecondaryText)
    help.setTextVerticalAlignment(.Top)
    return frame
}

func updateThemeButton()
{
    let btn = g_ThemeButton
    if not btn
    {
        return
    }

    btn.name = g_DarkTheme ? "Switch to Papier" : "Switch to Encre"
    btn.invalidate()
}

func applyTheme()
{
    if g_DarkTheme
    {
        app.theme.colors.setDark()
    }
    else
    {
        app.theme.colors.setLight()
    }

    updateThemeButton()
    app.notifyThemeChanged()
}

func toggleTheme(_: *Button)
{
    g_DarkTheme = not g_DarkTheme
    applyTheme()
}

func initCard(c: *SceneCard,
              label: string,
              argb: u32,
              shape: CardShape,
              scale,
              radius,
              roughness,
              opacity: f32,
              shadow: bool,
              shadowKind: ShadowKind,
              badges: CardBadge)
{
    c.label      = label
    c.fill       = Color.fromArgb(argb)
    c.shape      = shape
    c.scale      = scale
    c.radius     = radius
    c.roughness  = roughness
    c.opacity    = opacity
    c.castShadow = shadow
    c.shadowKind = shadowKind
    c.badges     = badges
}

func initDemoData()
{
    // Deliberately different values so a multi-selection shows shared fields and "mixed" fields.
    initCard(ref g_Cards[0],
             label: "Alpha",
             argb: 0xFF6495ED,
             shape: .Card,
             scale: 1.0,
             radius: 16,
             roughness: 0.30,
             opacity: 1.00,
             shadow: true,
             shadowKind: .Soft,
             badges: CardBadge.Accent | CardBadge.Tag)
    initCard(ref g_Cards[1],
             label: "Beta",
             argb: 0xFFE2725B,
             shape: .Banner,
             scale: 1.3,
             radius: 10,
             roughness: 0.60,
             opacity: 0.85,
             shadow: false,
             shadowKind: .None,
             badges: CardBadge.Ring)
    initCard(ref g_Cards[2],
             label: "Gamma",
             argb: 0xFF66BB6A,
             shape: .Pill,
             scale: 0.9,
             radius: 24,
             roughness: 0.15,
             opacity: 1.00,
             shadow: true,
             shadowKind: .Hard,
             badges: CardBadge.Accent)

    g_StatusText = "Pick a display mode, edit 1-3 cards at once; a field that differs shows as mixed."
}

// ---------------------------------------------------------------------------
// The single inspector page: one property control (multi-selection) + preview
// ---------------------------------------------------------------------------

func displayModeIndex(kind: PropertiesKind)->u32
{
    switch kind
    {
    case .Grid:      return 0
    case .Condensed: return 1
    case .List:      return 2
    case .Panel:     return 3
    }
}

func displayModeFromIndex(idx: u32)->PropertiesKind
{
    switch idx
    {
    case 0: return .Grid
    case 1: return .Condensed
    case 2: return .List
    case 3: return .Panel
    }

    return .Grid
}

// (Re)create the property control bound to the first g_CardCount cards, in the current display mode.
// Changing the mode or the count rebinds the instance set, so we recreate the widget (like the old
// multi-selection page did on a count change).
func rebuildInspector()
{
    let objHost = g_ObjHost
    if not objHost
    {
        return
    }

    g_PropCtrl?.destroy()

    let ctrl  = PropertiesCtrl.create(objHost, kind: g_DisplayMode, flags: .SearchBar)
    let props = ctrl.properties
    g_PropCtrl     = ctrl
    g_Props        = props
    ctrl.dockStyle = .Center
    props.setEditorWidth(320)
    if props.isGridLike()
    {
        props.setNameColumnWidth(190)
    }

    var bases: Array!{*u8}
    for i in g_CardCount
    {
        bases.add(cast(*u8, ref g_Cards[i]))
    }

    props.addStructMulti(SceneCard,
                         bases.toSlice(),
                         Format.toString("Editing % card%", g_CardCount, g_CardCount > 1 ? "s" : ""))

    if not g_Filter.isEmpty()
    {
        ctrl.search.setText(g_Filter.toString())
    }

    ctrl.search.sigTextChanged += func(fil)
    {
        g_Filter = fil.text()
    }

    props.sigValueChanged += func(_, item)
    {
        updateStatus(item)
        g_Preview?.invalidate()
    }

    objHost.applyLayout()
}

func setDisplayMode(kind: PropertiesKind)
{
    if g_DisplayMode == kind
    {
        return
    }

    g_DisplayMode = kind
    rebuildInspector()
}

func setCardCount(count: s32)
{
    if g_CardCount == count
    {
        return
    }

    g_CardCount = count
    rebuildInspector()
    g_Preview?.invalidate()
}

func createInspectorPage(parent: *Wnd)
{
    // Left column: a control row (display mode + edited count), then the property controller.
    let objHost = Wnd.create!{Wnd}(parent, {0, 0, InspectorWidth, 10})
    g_ObjHost         = objHost
    objHost.dockStyle = .Left
    objHost.margin.z  = SplitGap

    let controls = Wnd.create!{Wnd}(objHost, {0, 0, 0, 44})
    controls.dockStyle = .Top
    controls.margin.w  = 8

    discard createText(controls, "Display:", {0, 0, 60, 44})
    with g_DisplayCombo = ComboBox.create(controls, {62, 8, 170, 28})
    {
        .addItem("Normal")
        .addItem("Condensed")
        .addItem("List")
        .addItem("Panel")
        .setSelectedIndex(displayModeIndex(g_DisplayMode))
        .sigChanged += func(_, idx) { setDisplayMode(displayModeFromIndex(idx)); }
    }

    discard createText(controls, "Edit:", {252, 0, 40, 44})
    with g_CountCombo = ComboBox.create(controls, {294, 8, 150, 28})
    {
        .addItem("1 card")
        .addItem("2 cards")
        .addItem("3 cards")
        .setSelectedIndex(cast(u32, (g_CardCount - 1)))
        .sigChanged += func(_, idx) { setCardCount(cast(s32, idx) + 1); }
    }

    rebuildInspector()

    let frame = createPanel(parent,
                            "Live preview",
                            "Each card is one edited instance; the highlighted ones are bound to the grid, so editing a field writes them all.",
                            {})
    frame.dockStyle = .Center
    let preview = frame.view
    g_Preview = preview
    preview.hookOnEvent = ref onPreviewEvent
}

// ---------------------------------------------------------------------------
// Preview: the NumCards cards drawn in vertical slots, the first g_CardCount selected.
// ---------------------------------------------------------------------------

func cardRadius(card: *SceneCard, h: f32)->f32
{
    switch card.shape
    {
    case .Card:   return card.radius
    case .Banner: return Math.min(card.radius, 12)
    case .Pill:   return h * 0.5
    }
}

func drawCard(painter: *Painter, slot: Math.Rectangle, card: *SceneCard, selected: bool)
{
    painter.setParams(.Antialiased)

    let a    = cast(u8, (Math.clamp(card.opacity, 0.0, 1.0) * 255))
    let w    = Math.min(320.0 * card.scale, slot.width - 40)
    let h    = Math.min(120.0 * card.scale, slot.height - 22)
    let cx   = slot.horzCenter() + cast(f32, card.offset.x)
    let cy   = slot.vertCenter() + cast(f32, card.offset.y)
    let body = Math.Rectangle{cx - w * 0.5, cy - h * 0.5, w, h}
    let rad  = cardRadius(card, h)

    if card.castShadow and card.shadowKind != .None
    {
        let off = card.shadowKind == .Soft ? 14.0_f32 : 7.0_f32
        let sa  = card.shadowKind == .Soft ? 45.0_f32 : 90.0_f32
        let sh  = Math.Rectangle{body.x + off, body.y + off, body.width, body.height}
        painter.fillRoundRect(sh, rad, rad, Color.fromArgb(cast(u8, (sa * card.opacity)), Argb.Black))
    }

    painter.fillRoundRect(body, rad, rad, card.fill.withAlpha(a))

    // Gloss on the upper half: stronger as roughness drops.
    let gloss = Math.clamp(1.0 - card.roughness, 0.0, 1.0)
    if gloss > 0.02
    {
        var hi = body
        hi.height *= 0.5
        painter.fillRoundRect(hi, rad, rad, Color.fromArgb(cast(u8, (gloss * 90 * card.opacity)), Argb.White))
    }

    if card.badges & CardBadge.Ring
    {
        painter.drawRoundRect(body, rad, rad, Color.lerpRgb(card.fill, Argb.White, 0.5).withAlpha(a), 2.0)
    }

    if card.badges & CardBadge.Accent
    {
        painter.fillCircle(body.x + 20, body.y + 20, 6, Color.fromArgb(Argb.Orange).withAlpha(a))
    }

    if card.badges & CardBadge.Tag
    {
        let tag = Math.Rectangle{body.right() - 62, body.y + 14, 48, 22}
        painter.fillRoundRect(tag, 11, 11, Color.fromArgb(cast(u8, (200.0 * card.opacity)), Argb.Black))
    }

    if selected
    {
        let sel = Math.Rectangle{slot.x + 6, slot.y + 4, slot.width - 12, slot.height - 8}
        painter.drawRoundRect(sel, 12, 12, g_View!.themeColors().arc, 2.0)
    }

    let font = g_View!.theme().createDefaultFont(15, .Bold)
    let tcol = Color.lerpRgb(card.fill, Argb.Black, 0.72).withAlpha(a)
    painter.drawStringCenter(body.horzCenter(), body.vertCenter(), card.label.toString(), font, tcol)
}

func onPreviewEvent(view: *Wnd, evt: IEvent)->bool
{
    switch evt
    {
    case PaintEvent as paintEvt:
        let painter = paintEvt.paintContext.painter
        let rect    = view.clientRect()
        painter.fillRect(rect, view.themeColors().view_Bk)

        const TopReserve = 72.0
        const Gap        = 16.0
        let avail = Math.max(rect.height - TopReserve - Gap, 1.0)
        let slotH = (avail - cast(f32, (NumCards - 1)) * Gap) / cast(f32, NumCards)
        var y     = rect.y + TopReserve
        for i in NumCards
        {
            let slot = Math.Rectangle{rect.x + Gap, y, rect.width - 2 * Gap, slotH}
            drawCard(painter, slot, ref g_Cards[i], cast(s32, i) < g_CardCount)
            y += slotH + Gap
        }
    }

    return false
}

// ---------------------------------------------------------------------------
// Custom editor for the Rating type (registered globally at #init).
// ---------------------------------------------------------------------------

const RatingMax     = 5
const RatingPipSize = 28_f32

struct RatingEditor {}

impl IPropertyEditor for RatingEditor
{
    mtd impl canEdit(type: maybe typeinfo)->bool => type == Rating

    mtd impl construct(list: *Properties, value: Swag.TypeValue, data: maybe [*] u8, parent: maybe *PropertiesItem)->*PropertiesItem
    {
        let item   = list.addItem(value, data, parent)
        let rating = cast(maybe *Rating, data)
        let prop   = list

        let height = Math.min(item.line.position.height, list.themeMetrics().editBox_Height)
        let line   = Wnd.create!{Wnd}(item.line, Math.Rectangle{0, 0, RatingMax * RatingPipSize, height})
        line.maxSize.x = RatingMax * RatingPipSize
        if list.isGridLike()
        {
            line.dockStyle = .CenterKeepSizeVert
        }
        else
        {
            line.anchorStyle = .Right
        }

        for i in RatingMax
        {
            let idx      = cast(s32, i)
            with let btn = IconButton.create(line, {}, Math.Rectangle{0, 0, RatingPipSize, item.line.position.height})
            {
                .dockStyle = .Left
                .updateFlags(.Flat)
                .sigPressed += func|prop, item, rating, idx|(_)
                {
                    let rat = unwrap rating
                    rat.value = rat.value == idx + 1 ? idx : idx + 1
                    prop.commitItemChange(item)
                }

                .iconPainter = func|rating, idx|(_, bc, pos, _)
                {
                    bc.painter.setParams(.Antialiased)
                    let on  = idx < rating!.value
                    let col = on ? Argb.Goldenrod : Color.fromArgb(70_u8, Argb.Gray)
                    let rad = Math.min(pos.width, pos.height) * 0.28
                    bc.painter.fillCircle(pos.horzCenter(), pos.vertCenter(), rad, col)
                }
            }
        }

        item.sigRefresh += func|line|(_)
        {
            for c in line.children
            {
                c.invalidate()
            }
        }

        return item
    }
}

#init
{
    Properties.registerEditor!{RatingEditor}()
}

// ---------------------------------------------------------------------------
// Root view / app
// ---------------------------------------------------------------------------

func updateStatus(item: maybe *PropertiesItem)
{
    if item == null
    {
        return
    }

    var name: String = item.typeValue.name
    if name == "" and (item.label != null)
    {
        name = item.label.text()
    }

    if name == ""
    {
        name = "section"
    }

    g_StatusText = Format.toString("Last change: %.", name)
    updateHeader()
}

func updateHeader()
{
    let title    = unwrap g_Title
    let subTitle = unwrap g_SubTitle
    let footer   = unwrap g_Footer
    title.setText("Property Inspector")
    subTitle.setText("One property control edits several cards at once (multi-selection). The card struct uses nested category subgroups plus Heading / Gap / HelpBox decorators; the combo switches the display mode.")
    footer.setText(Format.toString("Grouping, decorators, multi-selection and live preview in one grid. %", g_StatusText))
}

func layoutRootView()
{
    if not g_View or not g_PageView
    {
        return
    }

    let view     = unwrap g_View
    let pageView = unwrap g_PageView

    let rect         = view.clientRect()
    let contentWidth = Math.max(rect.width - 2 * RootMargin, 1.0)
    let pageHeight   = Math.max(rect.height - PageTop - PageBottomMargin, 1.0)
    let footerY      = Math.max(rect.height - 42.0, PageTop + pageHeight + 6.0)
    let titleWidth   = Math.max(contentWidth - ThemeButtonWidth - HeaderGap, 1.0)

    let title       = unwrap g_Title
    let themeButton = unwrap g_ThemeButton
    let subTitle    = unwrap g_SubTitle
    let footer      = unwrap g_Footer
    title.setPosition(Math.Rectangle{RootMargin, 18, titleWidth, 34})
    themeButton.setPosition(Math.Rectangle{RootMargin + titleWidth + HeaderGap, 18, ThemeButtonWidth, 34})
    subTitle.setPosition(Math.Rectangle{RootMargin + 2, 56, contentWidth - 4, 42})
    pageView.setPosition(Math.Rectangle{RootMargin, PageTop, contentWidth, pageHeight})
    footer.setPosition(Math.Rectangle{RootMargin, footerY, contentWidth, 28})
}

func onRootEvent(_: *Wnd, evt: IEvent)->bool
{
    switch evt
    {
    case ResizeEvent:
        layoutRootView()

    case DestroyEvent:
        app.sigFrame.disable()
        g_Surface      = null
        g_View         = null
        g_Title        = null
        g_SubTitle     = null
        g_ThemeButton  = null
        g_PageView     = null
        g_Footer       = null
        g_ObjHost      = null
        g_PropCtrl     = null
        g_Props        = null
        g_Preview      = null
        g_DisplayCombo = null
        g_CountCombo   = null
    }

    return false
}

func createRootView()
{
    let view = g_Surface!.view()
    g_View = view
    view.backgroundStyle = .View

    let title = Label.create(view, "", {})
    g_Title = title
    setLabelTextStyle(title, .Left, .Center)
    title.style.setFont(view.theme().createDefaultFont(28), .Regular)

    let subTitle = Label.create(view, "", {}, null, .WordWrap | .SecondaryText)
    g_SubTitle = subTitle
    setLabelTextStyle(subTitle, .Left, .Top)

    let themeButton = PushButton.create(view, "", {})
    g_ThemeButton = themeButton
    themeButton.setForm(.Flat)
    themeButton.setIcon(app.theme.icon(ThemeIcons.Picker, 18))
    themeButton.sigPressed += ref toggleTheme

    let pageView = Wnd.create!{Wnd}(view, {})
    g_PageView = pageView
    pageView.backgroundStyle = .Transparent

    let footer = Label.create(view, "", {})
    g_Footer = footer
    setLabelTextStyle(footer, .Left, .Center)
    footer.updateFlags(.SecondaryText)

    layoutRootView()
    view.hookOnEvent = ref onRootEvent
}

// In test mode, cycle the display mode and the edited-card count through the combos (driving the
// real rebuild path), then quit after a fixed number of frames.
func updateTestMode()
{
    if not Env.isSmokeRun() or not g_Surface
    {
        return
    }

    g_TestFrame += 1
    let displayCombo = g_DisplayCombo
    let countCombo   = g_CountCombo
    if g_TestFrame % 24 == 0 and displayCombo and countCombo
    {
        g_TestStep += 1
        displayCombo.setSelectedIndex(cast(u32, (g_TestStep % 4)))
        countCombo.setSelectedIndex(cast(u32, ((g_TestStep / 4) % 3)))
    }

    if g_TestFrame >= 200
    {
        Env.exit(0)
    }
}

func onFrame(_: *Application)
{
    updateTestMode()
}

#main
{
    initDemoData()

    for arg in Env.arguments()
    {
        if arg == "--dark"
        {
            g_DarkTheme = true
        }
        else if arg == "--light"
        {
            g_DarkTheme = false
        }
    }

    let flags = SurfaceFlags.SmallCaption |
                SurfaceFlags.MinimizeButton |
                SurfaceFlags.CloseButton |
                SurfaceFlags.Border
    let surface = try app.createSurface(100, 100, W, H, flags)
    g_Surface = surface
    surface.setTitle("GUI4 property control inspector")
    surface.setIcon(app.theme.icon(ThemeIcons.Options, 18))

    createRootView()
    createInspectorPage(unwrap g_PageView)
    updateHeader()
    applyTheme()

    app.sigFrame += ref onFrame
    if Env.isSmokeRun()
    {
        app.maxRunFrame = 240
    }

    surface.show()
    app.run()
}
