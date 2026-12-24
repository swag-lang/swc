#global if #os == Swag.TargetOs.Windows
#global private

using Core, Win32, Win32.Gdi32

func mousePosition(x, y: s32)->LPARAM
{
    return cast(LPARAM, Math.make32(cast #bit (u16, cast(s16, y)), cast #bit (u16, cast(s16, x))))
}

// Moves the pointer to a client position of the captured window. The desktop also reports the real
// pointer whenever a strip passes below it, so the real one has to be at the simulated place.
func dragTo(window: HWND, x, y: s32)
{
    var place: POINT = {x, y}
    Swag.require(ClientToScreen(window, ref place))
    SetCursorPos(place.x, place.y)
    discard SendMessageW(window, WM_MOUSEMOVE, MK_LBUTTON, mousePosition(x, y))
}

// Drags until the outline ends at `right`. A frame can still deliver the previous place of the
// pointer after the new one, and the next move corrects it.
func settleDrag(app: *Application, surface: *Surface, x, y, right: s32)
{
    Threading.waitUntil("the outline to follow the pointer", func|app, surface, x, y, right|()->bool
    {
        dragTo(surface.win32Handle(), x, y)
        app.runFrame()
        var outline: RECT
        let trailingEdge = surface.borderResize.strips[3]
        Swag.require(IsWindowVisible(trailingEdge) and GetWindowRect(trailingEdge, ref outline))
        return outline.right == right
    })
}

func requireOutlineColor(surface: *Surface, x, y: s32)
{
    let accent = surface.wnd.themeColors().signature
    Threading.waitUntil("the desktop to show the outline in the accent color", func|accent, x, y|()->bool
    {
        discard DwmFlush()
        let dc           = GetDC(null)
        let previewColor = GetPixel(dc, x, y)
        discard ReleaseDC(null, dc)
        return previewColor == RGB(accent.r, accent.g, accent.b)
    })
}

// The native size, render context and view stay unchanged until the captured drag ends.
#[Swag.TestTag("integration.host.windows")]
#test
{
    var app: Application
    let surface = expect app.createSurface(140, 140, 400, 280, .StandardWindow | .NoShadow)
    app.setAppearance(.Dark)
    surface.show()
    app.runFrame()
    let window = surface.win32Handle()

    var pointer: POINT
    Swag.require(GetCursorPos(ref pointer))
    defer SetCursorPos(pointer.x, pointer.y)
    var initial: RECT
    Swag.require(GetWindowRect(window, ref initial))
    let width  = initial.right - initial.left
    let height = initial.bottom - initial.top
    let press  = mousePosition(initial.right - 2, initial.bottom - 2)
    let corner = SendMessageW(window, WM_NCHITTEST, 0, press)
    Swag.require(corner == 17, "expected the bottom-right resize handle")

    discard SendMessageW(window, WM_NCLBUTTONDOWN, cast(WPARAM, corner), press)
    Swag.require(surface.isSizing and GetCapture() == window)
    for advance in [25, 50, 75]
    {
        settleDrag(ref app, surface, width - 2 + advance, height + 27, initial.right + advance)
        var current: RECT
        Swag.require(GetWindowRect(window, ref current))
        Swag.require(current.right == initial.right and current.bottom == initial.bottom)
        Swag.require(surface.rc.width == width and surface.rc.height == height)
    }

    requireOutlineColor(surface, initial.right + 74, initial.top + height / 2)
    let darkAccent = surface.wnd.themeColors().signature
    app.setAppearance(.Light)
    settleDrag(ref app, surface, width - 2 + 75, height + 27, initial.right + 75)
    Swag.require(surface.wnd.themeColors().signature != darkAccent)
    Swag.require(surface.isSizing and surface.rc.width == width and surface.rc.height == height)
    requireOutlineColor(surface, initial.right + 74, initial.top + height / 2)

    discard SendMessageW(window, WM_LBUTTONUP, 0, mousePosition(width - 2 + 75, height + 27))
    Swag.require(not surface.isSizing and GetCapture() != window)
    Swag.require(surface.rc.width == width + 75 and surface.rc.height == height + 29)
    Swag.require(not surface.borderResize.strips[3])

    let secondPress = mousePosition(initial.right + 73, initial.bottom + 27)
    discard SendMessageW(window, WM_NCLBUTTONDOWN, cast(WPARAM, corner), secondPress)
    Swag.require(surface.isSizing)
    dragTo(window, width + 150, height + 100)
    discard SendMessageW(window, WM_CANCELMODE, 0, 0)
    Swag.require(not surface.isSizing and not surface.borderResize.strips[3])
    Swag.require(surface.rc.width == width + 75 and surface.rc.height == height + 29)

    discard SendMessageW(window, WM_NCLBUTTONDOWN, cast(WPARAM, corner), secondPress)
    dragTo(window, width + 150, height + 100)
    expect PostMessageW(window, WM_KEYDOWN, VK_ESCAPE, 0)
    app.runFrame()
    Swag.require(not surface.isSizing and GetCapture() != window)
    Swag.require(surface.rc.width == width + 75 and surface.rc.height == height + 29)
}
