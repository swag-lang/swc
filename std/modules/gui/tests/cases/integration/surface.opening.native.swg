#global private

using Core, Pixel

// Opening a window paints it once. The desktop then exposes it, activates it and gives it the
// focus, and the view it replaced goes away: none of this changes its picture, which is only
// presented again. A window as large as the desktop makes the second pass visible.
#[Swag.TestTag("integration.desktop")]
#test
{
    var app: Application
    app.useOpenGl()
    app.setMotionPreference(.Reduced)
    let main = expect app.createSurface(40, 52, 260, 175, surfaceId: "opening-main")
    main.show()
    for 3
    {
        app.runFrame()
    }

    // A hidden window keeps its repaint for the moment it comes back.
    main.hide()
    let hiddenPaints = main.completePaints
    main.invalidate()
    app.runFrame()
    Swag.require(main.completePaints == hiddenPaints and main.isDirty)

    let overlay   = expect app.createSurface(20, 20, 400, 300, .ToolWindow | .NoShadow, surfaceId: "opening-overlay")
    let room      = overlay.size()
    with let view = Wnd.create!{Wnd}(overlay.wnd)
    {
        .focusPolicy = .Click
        .wndFlags    |= .NoFocusPaint
        .setPosition(0, 0, room.x, room.y)
    }

    overlay.setView(view)
    view.setFocus()
    overlay.show()
    Threading.waitUntil("the overlay to be activated, focused and presented", func|ref app, view, overlay|()->bool
    {
        app.runFrame()
        return view.hasFocus() and app.isActivated and not overlay.isDirty and not overlay.needsPresent
    })

    Swag.require(overlay.completePaints == 1 and not overlay.isDirty and not overlay.needsPresent)

    // Coming out from under another window presents the same picture.
    overlay.invalidatePresentation()
    app.runFrame()
    Swag.require(overlay.completePaints == 1 and not overlay.needsPresent)

    // A child that leaves after the opening still uncovers what stood under it.
    let child = Wnd.create!{Wnd}(view, {10, 10, 50, 50})
    app.runFrame()
    child.destroy()
    Swag.require(overlay.isDirty)
    app.runFrame()
    Swag.require(view.children.isEmpty() and not overlay.isDirty)

    // The main window does not paint while hidden, and yet OpenGL keeps a drawable for the
    // textures created once the overlay is gone.
    overlay.destroy()
    app.runFrame()
    var texture = app.renderer.addImage(Image.create(16, 16, .BGRA8))
    Swag.require(texture.isValid())
    app.renderer.removeTexture(ref texture)

    main.show()
    Threading.waitUntil("the window to paint what it kept while hidden", func|ref app, main, hiddenPaints|()->bool
    {
        app.runFrame()
        return main.completePaints > hiddenPaints and not main.isDirty
    })
}
