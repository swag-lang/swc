#global if #os == Swag.TargetOs.Windows
#global private

using Core, Win32, Win32.Gdi32

func mousePosition(x, y: s32)->LPARAM
{
    return cast(LPARAM, Math.make32(cast #bit (u16, cast(s16, y)), cast #bit (u16, cast(s16, x))))
}

func requireOutlineColor(surface: *Surface, x, y: s32)
{
    discard DwmFlush()
    let accent       = surface.wnd.themeColors().signature
    let dc           = GetDC(null)
    let previewColor = GetPixel(dc, x, y)
    discard ReleaseDC(null, dc)
    Swag.require(previewColor == RGB(accent.r, accent.g, accent.b))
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
        discard SendMessageW(window, WM_MOUSEMOVE, MK_LBUTTON, mousePosition(width - 2 + advance, height + 27))
        app.runFrame()
        var current: RECT
        Swag.require(GetWindowRect(window, ref current))
        Swag.require(current.right == initial.right and current.bottom == initial.bottom)
        Swag.require(surface.rc.width == width and surface.rc.height == height)

        var outline: RECT
        let trailingEdge = surface.borderResize.strips[3]
        Swag.require(IsWindowVisible(trailingEdge) and GetWindowRect(trailingEdge, ref outline))
        Swag.require(outline.right == initial.right + advance)
    }

    requireOutlineColor(surface, initial.right + 74, initial.top + height / 2)
    let darkAccent = surface.wnd.themeColors().signature
    app.setAppearance(.Light)
    app.runFrame()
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
    discard SendMessageW(window, WM_MOUSEMOVE, MK_LBUTTON, mousePosition(width + 150, height + 100))
    discard SendMessageW(window, WM_CANCELMODE, 0, 0)
    Swag.require(not surface.isSizing and not surface.borderResize.strips[3])
    Swag.require(surface.rc.width == width + 75 and surface.rc.height == height + 29)

    discard SendMessageW(window, WM_NCLBUTTONDOWN, cast(WPARAM, corner), secondPress)
    discard SendMessageW(window, WM_MOUSEMOVE, MK_LBUTTON, mousePosition(width + 150, height + 100))
    expect PostMessageW(window, WM_KEYDOWN, VK_ESCAPE, 0)
    app.runFrame()
    Swag.require(not surface.isSizing and GetCapture() != window)
    Swag.require(surface.rc.width == width + 75 and surface.rc.height == height + 29)
}
