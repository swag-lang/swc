// Use --dark for Encre or --light for Papier. F1 and F2 change pages.
using Core, Gui, Pixel

const W                 = 1080
const H                 = 750
const MaxPages          = 4
const TestFramesPerPage = 35
const RootMargin        = 24.0
const PageTop           = 92.0
const PageBottomMargin  = 48.0
const ThemeButtonWidth  = 152.0
const HeaderGap         = 18.0

struct PageLayout
{
    full:   Math.Rectangle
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

func createPane(parent: *Wnd, title, text: string)->*FrameWnd
{
    let frame = Wnd.create!{FrameWnd}(parent, {})
    frame.setFrameForm(.Round)
    frame.setFrameFlags(.None, .Borders)

    let view = frame.createView!{Wnd}()
    discard createText(view, title, {12, 8, 220, 22})
    discard createHelpText(view, text, {12, 34, 220, 120})
    return frame
}

func refreshLayoutTree(wnd: *Wnd)
{
    wnd.sendResizeEvent()
    wnd.applyLayout()
    for child in wnd.children
    {
        refreshLayoutTree(child)
    }

    wnd.invalidate()
}

func createChip(parent: *Wnd, text: string, icon: ThemeIcons = .Options)->*PushButton
{
    let btn = PushButton.create(parent, text, {0, 0, 118, 32})
    btn.setForm(.Flat)
    btn.setIcon(app.theme.icon(icon, 16))
    return btn
}

func getPageLayout(parent: *Wnd)->PageLayout
{
    let rect    = parent.clientRect()
    let gap     = 20.0
    let bottomH = Math.max(236.0, rect.height * 0.40)
    let topH    = Math.max(rect.height - bottomH - gap, 260.0)
    let halfW   = (rect.width - gap) * 0.5

    var result: #returntype
    result.full   = Math.Rectangle{0, 0, rect.width, rect.height}
    result.left   = Math.Rectangle{0, 0, halfW, topH}
    result.right  = Math.Rectangle{halfW + gap, 0, rect.width - halfW - gap, topH}
    result.bottom = Math.Rectangle{0, topH + gap, rect.width, rect.height - topH - gap}
    return result
}

func pageTitle(page: s32)->string
{
    switch page
    {
    case 0: return "Nested splitters"
    case 1: return "Stack layouts"
    case 2: return "Grid and wrap"
    case 3: return "Docking constraints"
    }

    unreachable
}

func pageSubtitle(page: s32)->string
{
    switch page
    {
    case 0: return "Resizable panes with nested horizontal and vertical splitters, minimum sizes and preserved side panels."
    case 1: return "Top, left, fitted and centered stacks arranging ordinary controls inside pane-sized regions."
    case 2: return "A spanning grid paired with a wrapping tile strip to show fixed cells and adaptive rows."
    case 3: return "Docking, margins, min/max sizes and anchors sharing the same parent rectangle."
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
    let btn = unwrap g_ThemeButton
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

func clearPage()
{
    let pageView0 = unwrap g_PageView
    for child in pageView0.children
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
    case 0:  createSplitterPage(unwrap g_PageView)
    case 1:  createStackPage(unwrap g_PageView)
    case 2:  createGridWrapPage(unwrap g_PageView)
    case 3:  createConstraintsPage(unwrap g_PageView)
    default: unreachable
    }

    refreshLayoutTree(unwrap g_PageView)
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
    let pageHeight   = Math.max(rect.height - PageTop - PageBottomMargin, 360.0)
    let footerY      = PageTop + pageHeight + 8.0
    let titleWidth   = Math.max(contentWidth - ThemeButtonWidth - HeaderGap, 1.0)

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
        return true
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
        return true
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
    title.setTextAlignment(.Left, .Center)
    title.style.setFont(view.theme().createDefaultFont(28), .Regular)

    let subTitle = Label.create(view, "", {}, null, .WordWrap | .SecondaryText)
    g_SubTitle = subTitle
    subTitle.setTextAlignment(.Left, .Top)

    let themeButton = PushButton.create(view, "", {})
    g_ThemeButton = themeButton
    themeButton.setForm(.Flat)
    themeButton.setIcon(app.theme.icon(.Picker, 18))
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
                SurfaceFlags.Border |
                SurfaceFlags.Resizable
    let surface = try app.createSurface(120, 90, W, H, flags)
    surface.minSize = {900, 720}
    g_Surface       = surface
    surface.setTitle("GUI7 layout showcase")
    surface.setIcon(app.theme.icon(.Sort, 18))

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
