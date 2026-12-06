// Use --dark for Encre or --light for Papier. F1 and F2 change pages.
using Core, Gui, Pixel

const W                    = 1140
const H                    = 860
const MaxPages             = 5
const TestFramesPerPage    = 35
const RootMargin           = 24.0
const PageTop              = 92.0
const PageBottomMargin     = 48.0
const PanelGap             = 24.0
const TopPanelHeight       = 436.0
const MinBottomPanelHeight = 218.0
const ThemeButtonWidth     = 152.0
const HeaderGap            = 18.0

struct PagePanelLayout
{
    left:   Math.Rectangle
    right:  Math.Rectangle
    bottom: Math.Rectangle
}

var app:           Application
var g_Surface:     maybe *Surface
var g_View:        maybe *Wnd
var g_Title:       maybe *Label
var g_SubTitle:    maybe *Label
var g_ThemeButton: maybe *PushButton
var g_PageView:    maybe *Wnd
var g_Footer:      maybe *Label
var g_PageNav:     maybe *StackLayoutCtrl
var g_Page:        s32
var g_TestFrame:   s32
var g_DarkTheme:   bool
var g_Color:       Color = Argb.CornflowerBlue

func createText(parent: *Wnd, text: string, rect: Math.Rectangle, flags = LabelFlags.None)->*Label
{
    let label = Label.create(parent, text, rect, null, flags)
    label.setTextAlignment(.Left, .Center)
    return label
}

func createHelpText(parent: *Wnd, text: string, rect: Math.Rectangle)->*Label
{
    let label = createText(parent, text, rect, .WordWrap | .SecondaryText)
    label.setTextVerticalAlignment(.Top)
    return label
}

func createPanel(parent: *Wnd, title, subtitle: string, rect: Math.Rectangle)->*Wnd
{
    let frame = Wnd.create!{FrameWnd}(parent, rect)
    frame.setFrameForm(.Round)
    frame.setFrameFlags(.Borders)

    let view = frame.createView!{Wnd}()
    discard createText(view, title, Math.Rectangle{16, 10, rect.width - 32, 24})
    discard createHelpText(view, subtitle, Math.Rectangle{16, 36, rect.width - 32, 44})
    return view
}

func createCaption(parent: *Wnd, text: string, x, y, width: f32)
{
    let label = createText(parent, text, Math.Rectangle{x, y, width, 22})
    label.updateFlags(.SecondaryText)
}

func getPagePanelLayout(parent: *Wnd)->PagePanelLayout
{
    let rect         = parent.clientRect()
    let width        = Math.max(rect.width, 1.0)
    let height       = Math.max(rect.height, TopPanelHeight + PanelGap + MinBottomPanelHeight)
    let halfWidth    = (width - PanelGap) * 0.5
    let topHeight    = TopPanelHeight
    let bottomY      = topHeight + PanelGap
    let bottomHeight = Math.max(MinBottomPanelHeight, height - bottomY)

    var result: #returntype
    result.left   = Math.Rectangle{0, 0, halfWidth, topHeight}
    result.right  = Math.Rectangle{halfWidth + PanelGap, 0, width - halfWidth - PanelGap, topHeight}
    result.bottom = Math.Rectangle{0, bottomY, width, bottomHeight}
    return result
}

func pageTitle(page: s32)->string
{
    switch page
    {
    case 0: return "Composite"
    case 1: return "HSL modes"
    case 2: return "RGB modes"
    case 3: return "Palettes"
    case 4: return "Preview"
    }

    unreachable
}

func pageSubtitle(page: s32)->string
{
    switch page
    {
    case 0: return "ColorPickerCtrl variants, with and without alpha, plus shared quick palettes and a live preview."
    case 1: return "Low-level ColorPicker HSL planes and hue, saturation, lightness and alpha bars."
    case 2: return "RGB channel planes and red, green, blue sliders in horizontal and vertical forms."
    case 3: return "PalettePicker ramps for hue families, luminance, saturation, alpha and named color sets."
    case 4: return "Derived colors, contrast decisions, alpha compositing and selected-color rendering."
    }

    unreachable
}

func colorSummary()->String
{
    let hsl = g_Color.toHsl()
    return Format.toString("#%{X08}  A:% R:% G:% B:%  H:% S:% L:%",
                           g_Color.argb,
                           g_Color.a,
                           g_Color.r,
                           g_Color.g,
                           g_Color.b,
                           cast(s32, (hsl.h * 360)),
                           cast(s32, (hsl.s * 100)),
                           cast(s32, (hsl.l * 100)))
}

func updateHeader()
{
    let title    = unwrap g_Title
    let subTitle = unwrap g_SubTitle
    let footer   = unwrap g_Footer
    title.setText(pageTitle(g_Page))
    subTitle.setText(pageSubtitle(g_Page))
    footer.setText(Format.toString("Page % of % · Selected %", g_Page + 1, MaxPages, colorSummary()))
}

func updateThemeButton()
{
    let btn = g_ThemeButton
    if not btn
    {
        return
    }

    if g_DarkTheme
    {
        btn.name = "Switch to Papier"
    }
    else
    {
        btn.name = "Switch to Encre"
    }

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

func setSelectedColor(color: Color, _: string)
{
    g_Color = color
    updateHeader()
    g_PageView?.invalidate()
    app.invalidate()
}

func selectPaletteColor(palette: *PalettePicker, source: string, keepAlpha = true)
{
    var color = palette.selectedColor
    if keepAlpha and color.a and g_Color.a
    {
        color.a = g_Color.a
    }

    setSelectedColor(color, source)
}

func makePickerPalette()->Array!{Color}
{
    var pal: #returntype
    pal.add(Argb.CornflowerBlue)
    pal.add(Argb.DeepSkyBlue)
    pal.add(Argb.MediumSeaGreen)
    pal.add(Argb.Goldenrod)
    pal.add(Argb.Tomato)
    pal.add(Argb.Crimson)
    pal.add(Argb.MediumPurple)
    pal.add(Argb.DarkSlateGray)
    pal.add(Color.fromArgb(128_u8, Argb.DeepSkyBlue))
    return pal
}

func addPaletteColors(picker: *PalettePicker, colors: Array!{Color})
{
    for color in colors
    {
        picker.addColor(color)
    }
}

func createQuickPalette(parent: *Wnd, rect: Math.Rectangle, title: string, keepAlpha = true)->*PalettePicker
{
    createCaption(parent, title, rect.x, rect.y - 28, rect.width)
    let picker = PalettePicker.create(parent, rect)
    picker.setItemMetrics(30, 6)
    addPaletteColors(picker, makePickerPalette())
    picker.sigSelectionChanged += func|title, keepAlpha|(palette) { selectPaletteColor(palette, title, keepAlpha) }
    return picker
}

func createModePicker(parent: *Wnd, title: string, rect: Math.Rectangle, mode: ColorPickerMode)->*ColorPicker
{
    // Narrow pickers (vertical bars) still need a readable caption width.
    createCaption(parent, title, rect.x, rect.y - 28, Math.max(rect.width, 64.0))
    let picker = ColorPicker.create(parent, rect)
    picker.setMode(mode)
    picker.setColor(g_Color)
    picker.sigColorChanged += func(picker) { setSelectedColor(picker.color(), "ColorPicker") }
    return picker
}

func createPaletteRamp(parent: *Wnd, title: string, rect: Math.Rectangle, mode: s32, base: Color, keepAlpha = true)->*PalettePicker
{
    createCaption(parent, title, rect.x, rect.y - 28, rect.width)
    let picker = PalettePicker.create(parent, rect)
    picker.setItemMetrics(29, 5)

    switch mode
    {
    case 0:
        picker.addHueRamp(10, 0.86, 0.52)
        picker.addHueRamp(10, 0.54, 0.36)

    case 1:
        picker.addLightnessRamp(12, base)
        picker.addColor(Argb.Black)
        picker.addColor(Argb.White)

    case 2:
        picker.addSaturationRamp(12, base)
        picker.addColor(base.complementary())
        picker.addColor(base.adjustSaturation(-0.70))

    case 3:
        picker.addColor(base.withAlpha(20_u8))
        picker.addColor(base.withAlpha(48_u8))
        picker.addColor(base.withAlpha(84_u8))
        picker.addColor(base.withAlpha(128_u8))
        picker.addColor(base.withAlpha(180_u8))
        picker.addColor(base.withAlpha(230_u8))
        picker.addColor(base.withAlpha(255_u8))
    }

    picker.sigSelectionChanged += func|title, keepAlpha|(palette) { selectPaletteColor(palette, title, keepAlpha) }

    return picker
}

func drawWrappedText(painter: *Painter, rect: Math.Rectangle, text: string, font: *Font, color: Color, maxLines = 1_u32)
{
    var richText: RichString = text
    var format:   RichStringFormat
    format.flags        = .WordWrap | .Clip
    format.font.regular = font
    format.palette[0]   = color
    format.maxLines     = maxLines
    painter.drawRichString(rect, ref richText, format)
}

func drawSwatch(painter: *Painter, rect: Math.Rectangle, label: string, color: Color, font: *Font, colors: *ThemeColors)
{
    if color.a != 255
    {
        painter.fillRoundRect(rect, 10, 10, Brush.createHatch(.CheckBoardLarge, colors.colorPicker_BackAlpha))
    }

    painter.fillRoundRect(rect, 10, 10, color)
    painter.drawRoundRect(rect, 10, 10, Color.fromArgb(84_u8, Argb.Black), 1)
    painter.drawString(rect.x, rect.bottom() + 8, label, font, colors.label_TextLight)
}

func drawLiveCard(painter: *Painter, rect: Math.Rectangle, colors: *ThemeColors)
{
    let view      = unwrap g_View
    let titleFont = view.theme().createDefaultFont(24, .Bold)
    let bodyFont  = view.theme().createDefaultFont(14)
    let textColor = g_Color.contrasting()
    let accent    = g_Color.complementary()

    painter.fillRoundRect(rect, 22, 22, Brush.createHatch(.CheckBoardLarge, colors.colorPicker_BackAlpha))
    painter.fillRoundRect(rect, 22, 22, g_Color)
    painter.drawRoundRect(rect, 22, 22, Color.fromArgb(96_u8, Argb.Black), 2)

    let tag = Math.Rectangle{rect.x + 24, rect.y + 24, 118, 32}
    painter.fillRoundRect(tag, 16, 16, accent.withAlpha(220_u8))
    painter.drawStringCenter(tag.horzCenter(), tag.vertCenter(), "accent", bodyFont, accent.contrasting())

    painter.drawString(rect.x + 24, rect.y + 82, "Live swatch", titleFont, textColor)
    drawWrappedText(painter,
                    Math.Rectangle{rect.x + 24, rect.y + 118, rect.width - 48, 48},
                    "Every picker and palette page feeds this shared selected color.",
                    bodyFont,
                    textColor.withAlpha(220_u8),
                    2)

    let lineY = rect.bottom() - 48
    painter.drawLine(rect.x + 24, lineY, rect.right() - 24, lineY, textColor.withAlpha(90_u8), 1)
    painter.drawString(rect.x + 24, lineY + 14, Format.toString("#%{X08}", g_Color.argb), bodyFont, textColor.withAlpha(225_u8))
}

// Lay labelled swatches in a single horizontal row that fits `rect`. Used by the
// short, wide bottom panels where a tall card would overlap or clip.
func drawColorRow(painter: *Painter, rect: Math.Rectangle, font: *Font, colors: *ThemeColors, names: Array!{string}, cols: Array!{Color})
{
    let n   = Math.max(cast(f32, cols.count), 1.0)
    let pad = 16.0
    let sw  = Math.max((rect.width - pad * (n + 1)) / n, 40.0)
    let sh  = Math.max(rect.height - 34, 24.0)
    for c, i in cols
    {
        let x = rect.x + pad + cast(f32, i) * (sw + pad)
        drawSwatch(painter, Math.Rectangle{x, rect.y + 6, sw, sh}, names[i], c, font, colors)
    }
}

func onLivePreviewEvent(view: *Wnd, evt: IEvent)->bool
{
    switch evt
    {
    case PaintEvent as paintEvt:
        let painter = paintEvt.paintContext.painter
        let rect    = view.clientRect()
        let colors  = view.themeColors()
        let font    = view.theme().createDefaultFont(14)

        painter.fillRect(rect, colors.view_Bk)

        // Tall panel: full live card plus a derived-swatch row. Short/wide panel:
        // a single fitted swatch row (the card needs room it does not have here).
        if rect.height >= 300
        {
            let card = Math.Rectangle{24, 24, Math.max(rect.width - 48, 1.0), Math.max(rect.height - 116, 120.0)}
            drawLiveCard(painter, card, colors)

            let y     = card.bottom() + 28
            let width = Math.max((rect.width - 96) / 4, 70.0)
            drawSwatch(painter,
                       Math.Rectangle{24, y, width, 40},
                       "lighter",
                       Color.lighter(g_Color, 0.34),
                       font,
                       colors)
            drawSwatch(painter,
                       Math.Rectangle{24 + width + 16, y, width, 40},
                       "darker",
                       Color.darker(g_Color, 0.34),
                       font,
                       colors)
            drawSwatch(painter,
                       Math.Rectangle{24 + (width + 16) * 2, y, width, 40},
                       "complement",
                       g_Color.complementary(),
                       font,
                       colors)
            drawSwatch(painter,
                       Math.Rectangle{24 + (width + 16) * 3, y, width, 40},
                       "muted",
                       g_Color.adjustSaturation(-0.55),
                       font,
                       colors)
        }
        else
        {
            var names: Array!{string}
            var cols:  Array!{Color}
            names.add("selected")
            cols.add(g_Color)
            names.add("lighter")
            cols.add(Color.lighter(g_Color, 0.34))
            names.add("darker")
            cols.add(Color.darker(g_Color, 0.34))
            names.add("complement")
            cols.add(g_Color.complementary())
            names.add("muted")
            cols.add(g_Color.adjustSaturation(-0.55))
            drawColorRow(painter, rect, font, colors, names, cols)
        }
    }

    return false
}

func onDerivedPreviewEvent(view: *Wnd, evt: IEvent)->bool
{
    switch evt
    {
    case PaintEvent as paintEvt:
        let painter = paintEvt.paintContext.painter
        let rect    = view.clientRect()
        let colors  = view.themeColors()
        let font    = view.theme().createDefaultFont(14)

        painter.fillRect(rect, colors.view_Bk)

        var names: Array!{string}
        var cols:  Array!{Color}
        names.add("selected")
        cols.add(g_Color)
        names.add("analog -30")
        cols.add(g_Color.rotateHue(-30))
        names.add("analog +30")
        cols.add(g_Color.rotateHue(30))
        names.add("triad +120")
        cols.add(g_Color.rotateHue(120))
        names.add("triad -120")
        cols.add(g_Color.rotateHue(-120))
        names.add("gray")
        cols.add(g_Color.grayscale())

        // Two rows of three when there is height for it, otherwise a single fitted
        // row so the bottom row is never clipped.
        if rect.height >= 220
        {
            let pad   = 16.0
            let cellW = Math.max((rect.width - pad * 4) / 3, 88.0)
            let cellH = Math.max((rect.height - pad * 3 - 48) / 2, 50.0)
            for c, i in cols
            {
                let col = cast(f32, (i % 3))
                let row = cast(f32, (i / 3))
                let x   = rect.x + pad + col * (cellW + pad)
                let y   = rect.y + pad + row * (cellH + 24 + pad)
                drawSwatch(painter, Math.Rectangle{x, y, cellW, cellH}, names[i], c, font, colors)
            }
        }
        else
        {
            drawColorRow(painter, rect, font, colors, names, cols)
        }
    }

    return false
}

func onContrastPreviewEvent(view: *Wnd, evt: IEvent)->bool
{
    switch evt
    {
    case PaintEvent as paintEvt:
        let painter   = paintEvt.paintContext.painter
        let rect      = view.clientRect()
        let colors    = view.themeColors()
        let font      = view.theme().createDefaultFont(14)
        let titleFont = view.theme().createDefaultFont(18, .Bold)

        painter.fillRect(rect, colors.view_Bk)

        let left = Math.Rectangle{
            24,
            28,
            Math.max((rect.width - 72) * 0.5, 120.0),
            Math.max(rect.height - 56, 80.0)}
        let right = Math.Rectangle{left.right() + 24, 28, left.width, left.height}
        let text  = g_Color.contrasting()

        // Fit the body text to whatever height the card actually has.
        let bodyTop = 50.0
        let lines   = cast(u32, Math.max((left.height - bodyTop) / 18.0, 1.0))

        painter.fillRoundRect(left, 18, 18, g_Color)
        painter.drawRoundRect(left, 18, 18, Color.fromArgb(80_u8, Argb.Black), 1)
        painter.drawString(left.x + 24, left.y + 20, "Contrast pick", titleFont, text)
        drawWrappedText(painter,
                        Math.Rectangle{left.x + 24, left.y + bodyTop, left.width - 48, left.height - bodyTop - 12},
                        "Foreground uses Color.contrasting() on the selected color.",
                        font,
                        text.withAlpha(220_u8),
                        lines)

        painter.fillRoundRect(right, 18, 18, Brush.createHatch(.CheckBoardLarge, colors.colorPicker_BackAlpha))
        painter.fillRoundRect(right, 18, 18, g_Color.withAlpha(145_u8))
        painter.drawRoundRect(right, 18, 18, Color.fromArgb(80_u8, Argb.Black), 1)
        painter.drawString(right.x + 24, right.y + 20, "Alpha sample", titleFont, text)
        drawWrappedText(painter,
                        Math.Rectangle{right.x + 24, right.y + bodyTop, right.width - 48, right.height - bodyTop - 12},
                        "The checkerboard makes semi-transparent selections visible.",
                        font,
                        text.withAlpha(220_u8),
                        lines)
    }

    return false
}

func createPreview(parent: *Wnd, rect: Math.Rectangle, hook: func(view: *Wnd, evt: IEvent)->bool)->*Wnd
{
    let view = Wnd.create!{Wnd}(parent, rect)
    view.hookOnEvent = hook
    return view
}

func clearPage()
{
    let pageView = unwrap g_PageView
    for child in pageView.children
    {
        child.destroy()
    }
}

func buildPage()
{
    clearPage()
    updateHeader()

    switch g_Page
    {
    case 0:  createCompositePage(unwrap g_PageView)
    case 1:  createHslModesPage(unwrap g_PageView)
    case 2:  createRgbModesPage(unwrap g_PageView)
    case 3:  createPalettesPage(unwrap g_PageView)
    case 4:  createPreviewPage(unwrap g_PageView)
    default: unreachable
    }

    g_PageView!.invalidate()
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
    let pageHeight   = Math.max(rect.height - PageTop - PageBottomMargin,
                                TopPanelHeight + PanelGap + MinBottomPanelHeight)
    let footerY    = PageTop + pageHeight + 8.0
    let titleWidth = Math.max(contentWidth - ThemeButtonWidth - HeaderGap, 1.0)

    let title2      = unwrap g_Title
    let themeButton = unwrap g_ThemeButton
    let subTitle2   = unwrap g_SubTitle
    let footer2     = unwrap g_Footer
    title2.setPosition(Math.Rectangle{RootMargin, 18, titleWidth, 34})
    themeButton.setPosition(Math.Rectangle{RootMargin + titleWidth + HeaderGap, 18, ThemeButtonWidth, 34})
    subTitle2.setPosition(Math.Rectangle{RootMargin + 2, 56, contentWidth - 4, 42})
    pageView.setPosition(Math.Rectangle{RootMargin, PageTop, contentWidth, pageHeight})
    footer2.setPosition(Math.Rectangle{RootMargin, footerY, contentWidth - PageNavWidth - 12, 32})
    g_PageNav!.setPosition(Math.Rectangle{RootMargin + contentWidth - PageNavWidth, footerY, PageNavWidth, 32})
}

func onRootEvent(_: *Wnd, evt: IEvent)->bool
{
    if evt is CommandEvent as command
    {
        if command.id == "next-page"
        {
            nextPage()
        }
        else if command.id == "previous-page"
        {
            previousPage()
        }
        else
        {
            return false
        }

        command.accepted = true
        return true
    }
    else if evt is ResizeEvent
    {
        layoutRootView()
        buildPage()
    }
    else if evt is DestroyEvent
    {
        app.sigFrame.disable()
        g_Surface     = null
        g_View        = null
        g_Title       = null
        g_SubTitle    = null
        g_ThemeButton = null
        g_PageView    = null
        g_Footer      = null
        g_PageNav     = null
    }

    return false
}

func nextPage()
{
    g_Page = (g_Page + 1) % MaxPages
    buildPage()
}

func previousPage()
{
    g_Page -= 1
    if g_Page < 0
    {
        g_Page = MaxPages - 1
    }

    buildPage()
}

func updateTestMode()
{
    if not Env.isSmokeRun() or not g_Surface
    {
        return
    }

    g_TestFrame += 1
    if g_TestFrame < TestFramesPerPage
    {
        return
    }

    g_TestFrame = 0
    if g_Page + 1 >= MaxPages
    {
        Env.exit(0)
    }

    nextPage()
}

func canUsePageArrows()->bool
{
    if not g_View or not g_PageView
    {
        return false
    }

    let view2     = unwrap g_View
    let pageView2 = unwrap g_PageView

    let focus = view2.focusedWindow()
    if not focus or focus == g_View
    {
        return true
    }

    return not pageView2.isAncestorOf(focus)
}

func onFrame(app: *Application)
{
    if not g_Surface or not g_View or not g_PageView
    {
        return
    }

    if app.keyboard.isKeyJustPressed(.F1)
    {
        nextPage()
    }

    updateTestMode()
}

func createRootView()
{
    let view = g_Surface!.view()
    g_View = view
    view.backgroundStyle = .View

    let title = Label.create(view, "", {})
    g_Title = title
    title.setTextAlignment(.Left, .Center)
    title.style.setFont(view.theme().createDefaultFont(28), .Regular)

    let subTitle = Label.create(view, "", {}, null, .WordWrap | .SecondaryText)
    g_SubTitle = subTitle
    subTitle.setTextAlignment(.Left, .Top)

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
    footer.setTextAlignment(.Left, .Center)
    footer.updateFlags(.SecondaryText | .Ellipsis)

    g_PageNav = createPageNavigation(view,
                                     func(_) { previousPage() },
                                     func(_) { nextPage() })

    view.registerKeyShortcut(.None, .F1, "next-page")
    view.registerKeyShortcut(.None, .F2, "previous-page")
    layoutRootView()
    view.hookOnEvent = ref onRootEvent
}

#main
{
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
    let surface = try app.createSurface(100, 50, W, H, flags)
    g_Surface = surface
    surface.setTitle("GUI5 color widgets")
    surface.setIcon(app.theme.icon(ThemeIcons.Picker, 18))

    createRootView()
    buildPage()

    app.sigFrame += ref onFrame
    if Env.isSmokeRun()
    {
        app.maxRunFrame = cast(u32, MaxPages) * cast(u32, TestFramesPerPage) + 10
    }

    applyTheme()
    surface.show()
    app.run()
}
