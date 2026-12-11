#global if #os == Swag.TargetOs.Windows
#global if #command == Swag.CompilerCommand.Test
#global private

using Core, Gui, Win32

const HTCAPTION = 2

#[Swag.TestTag("integration.application.journey")]
#test
{
    let state = Testing.tempFilePath("scope-grid-focus-", ".scc")
    defer catch File.delete(state)
    var app: Application
    let workspace = nativeWorkspace(ref app, state)
    let surface   = unwrap workspace.surface
    surface.show()
    defer surface.destroy()
    workspace.openScene([scopeTestFixturePath("cpp/sample.cpp"), scopeTestFixturePath("srt/sample.srt")], .SideBySide)
    waitForWorkspace(ref app, workspace)

    let frame   = surface.wnd
    let caption = frame.captionContentRect()
    let window  = surface.win32Handle()
    var captionPosition: LPARAM

    // Tabs and path controls can occupy the center of the caption.
    for column in 16
    {
        let x     = caption.x + (cast(f32, column) + 0.5) * caption.width / 16
        var point = frame.localToSurface(Math.Point{x, caption.vertCenter()})
        surface.surfaceToScreen(ref point)
        captionPosition = (cast(LPARAM, point.x) & 0xFFFF) | ((cast(LPARAM, point.y) & 0xFFFF) << 16)
        if SendMessageW(window, WM_NCHITTEST, 0, captionPosition) == HTCAPTION
        {
            break
        }
    }

    Swag.require(SendMessageW(window, WM_NCHITTEST, 0, captionPosition) == HTCAPTION)

    // Complete the press within the native modal move loop, without touching the desktop pointer.
    expect PostMessageW(window, WM_LBUTTONUP, 0, 0)
    discard SendMessageW(window, WM_NCLBUTTONDOWN, HTCAPTION, captionPosition)
    Swag.require(workspace.focusOnGrid and workspace.hasFocus())
    Swag.require(workspace.activeDocument().sendComputeCommandStateEvent(ViewerCommands.Close).disabled)
    workspace.selectView(0)
    Swag.require(not workspace.focusOnGrid and workspace.activeDocument().informationCaptionButton.isEnabled())
}
