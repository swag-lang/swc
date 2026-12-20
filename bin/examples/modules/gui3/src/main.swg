// Use --dark for Encre or --light for Papier. F1 and F2 change pages.
using Core, Gui, Pixel

const W                    = 1140
const H                    = 780
const MaxPages             = 4
const TestFramesPerPage    = 40
const RootMargin           = 24.0
const PageTop              = 96.0
const PageBottomMargin     = 48.0
const PanelGap             = 20.0
const TopPanelHeight       = 260.0
const MinBottomPanelHeight = 214.0
const ThemeButtonWidth     = 152.0
const HeaderGap            = 18.0

const SourcePageLexer     = #include("pages/lexer.swg")
const SourcePageStyles    = #include("pages/styles.swg")
const SourcePageModes     = #include("pages/modes.swg")
const SourcePageWorkspace = #include("pages/workspace.swg")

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
var g_LexerSwag:   RichEditLexerSwag

func createText(parent: *Wnd, text: string, rect: Math.Rectangle, flags = LabelFlags.None)->*Label
{
    let label = Label.create(parent, text, rect, null, flags)
    label.setTextAlignment(.Left, .Center)
    return label
}

func createHelpText(parent: *Wnd, text: string, rect: Math.Rectangle)->*Label
{
    let label = createText(parent, text, rect, .WordWrap)
    label.updateFlags(.SecondaryText)
    label.setTextVerticalAlignment(.Top)
    return label
}

func createCaption(parent: *Wnd, text: string, x, y, width: f32)
{
    let label = createText(parent, text, Math.Rectangle{x, y, width, 24})
    label.updateFlags(.SecondaryText)
}

func createPanel(parent: *Wnd, title, subtitle: string, rect: Math.Rectangle)->*Wnd
{
    let frame = Wnd.create!{FrameWnd}(parent, rect)
    frame.setFrameForm(.Round)
    frame.setFrameFlags(.Borders)

    let view = frame.createView!{Wnd}()
    discard createText(view, title, Math.Rectangle{16, 10, rect.width - 32, 24})
    discard createHelpText(view, subtitle, Math.Rectangle{16, 36, rect.width - 32, 42})
    return view
}

func getPagePanelLayout(parent: *Wnd)->PagePanelLayout
{
    let rect         = parent.clientRect()
    let width        = Math.max(rect.width, 1.0)
    let height       = Math.max(rect.height, TopPanelHeight + PanelGap + MinBottomPanelHeight)
    let halfWidth    = (width - PanelGap) * 0.5
    let topHeight    = Math.min(TopPanelHeight, Math.max(250.0, (height - PanelGap) * 0.5))
    let bottomY      = topHeight + PanelGap
    let bottomHeight = Math.max(MinBottomPanelHeight, height - bottomY)

    var result: #returntype
    result.left   = Math.Rectangle{0, 0, halfWidth, topHeight}
    result.right  = Math.Rectangle{halfWidth + PanelGap, 0, width - halfWidth - PanelGap, topHeight}
    result.bottom = Math.Rectangle{0, bottomY, width, bottomHeight}
    return result
}

func getFullPageRect(parent: *Wnd)->Math.Rectangle
{
    let rect = parent.clientRect()
    return Math.Rectangle{0, 0, Math.max(rect.width, 1.0), Math.max(rect.height, 1.0)}
}

func pageTitle(page: s32)->string
{
    switch page
    {
    case 0: return "Lexer"
    case 1: return "Styles"
    case 2: return "Modes"
    case 3: return "Workspace"
    }

    unreachable
}

func pageSubtitle(page: s32)->string
{
    switch page
    {
    case 0: return "Swag highlighting, margins, wrapping and visible blanks in large editors."
    case 1: return "Manual rich spans, inline emphasis and log-like styling without leaving the control."
    case 2: return "RichEditCtrl versus Edit form, read-only states and mixed flag combinations."
    case 3: return "A richer composition inspired by the wnd sample: split panes, notes and code side by side."
    }

    unreachable
}

func updateHeader()
{
    let title    = unwrap g_Title
    let subTitle = unwrap g_SubTitle
    let footer   = unwrap g_Footer
    title.setText(pageTitle(g_Page))
    subTitle.setText(pageSubtitle(g_Page))
    footer.setText(Format.toString("Page % of %", g_Page + 1, MaxPages))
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

func createDemoEditor(parent: *Wnd, rect: Math.Rectangle, flags: RichEditFlags, form = RichEditForm.RichEditCtrl)->*RichEditCtrl
{
    let ed = RichEditCtrl.create(parent, rect)
    ed.setFrameForm(.Round)
    ed.setFrameFlags(.FocusBorder)
    ed.setForm(form)
    ed.setFlags(flags)
    return ed
}

func createCodeEditor(parent: *Wnd,
                      rect: Math.Rectangle,
                      text: string,
                      flags = RichEditFlags.ShowFocusSel | .CurLineBorder | .TabToSpaces)->*RichEditCtrl
{
    let ed = createDemoEditor(parent, rect, flags)
    ed.setLexer(g_LexerSwag)
    ed.marginLeft  = 18
    ed.marginRight = 24
    ed.setText(text)
    return ed
}

func createDocumentEditor(parent: *Wnd,
                          rect: Math.Rectangle,
                          text: string,
                          flags = RichEditFlags.ShowFocusSel | .WordWrap,
                          form = RichEditForm.Edit)->*RichEditCtrl
{
    let ed = createDemoEditor(parent, rect, flags, form)
    ed.marginLeft  = 18
    ed.marginRight = 18
    ed.lineSpacing = 1
    ed.setText(text)
    return ed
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
    case 0:  createLexerPage(unwrap g_PageView)
    case 1:  createStylesPage(unwrap g_PageView)
    case 2:  createModesPage(unwrap g_PageView)
    case 3:  createWorkspacePage(unwrap g_PageView)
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

    let title       = unwrap g_Title
    let themeButton = unwrap g_ThemeButton
    let subTitle    = unwrap g_SubTitle
    let footer      = unwrap g_Footer
    title.setPosition(Math.Rectangle{RootMargin, 18, titleWidth, 34})
    themeButton.setPosition(Math.Rectangle{RootMargin + titleWidth + HeaderGap, 18, ThemeButtonWidth, 34})
    subTitle.setPosition(Math.Rectangle{RootMargin + 2, 56, contentWidth - 4, 42})
    pageView.setPosition(Math.Rectangle{RootMargin, PageTop, contentWidth, pageHeight})
    footer.setPosition(Math.Rectangle{RootMargin, footerY, contentWidth - PageNavWidth - 12, 32})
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

    let view     = unwrap g_View
    let pageView = unwrap g_PageView

    let focus = view.focusedWindow()
    if not focus or focus == g_View
    {
        return true
    }

    return not pageView.isAncestorOf(focus)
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
    let surface = try app.createSurface(100, 100, W, H, flags)
    g_Surface = surface
    surface.setTitle("GUI3 rich edit showcase")
    surface.setIcon(app.theme.icon(ThemeIcons.Edit, 18))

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
