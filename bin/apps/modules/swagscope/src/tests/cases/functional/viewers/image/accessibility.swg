#global if #command == Swag.CompilerCommand.Test
#global private

using Core, Gui, Viewers

func imageAction(nodes: [..] const Accessibility.Node, name: string)->maybe *const Accessibility.Node
{
    for ref node in nodes where node.id.role == .Button and node.name == name
    {
        return node
    }

    return null
}

// Reading and operating on a still image uses the same picture geometry and actions as the Lens.
#test
{
    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, scopeTestFixturePath("png/sample.png"), false, 720, 520)
    defer host.shutdown()
    let view    = assume cast(*Picture.Panel, window.currentView)
    let source  = unwrap Accessibility.source(view)
    let initial = source.snapshot()
    Swag.require(initial.count > 1)
    let root = ref initial[0]
    Swag.require(root.id.role == .Graphic and root.parent == root.id and root.name == "png/sample.png")
    Swag.require(root.value == view.details and not root.bounds.isEmpty())
    Swag.require(source.perform(root.id, .Focus) and view.hasFocus())
    Swag.require(source.snapshot()[0].state.has(.Focused))

    let fit  = unwrap imageAction(initial.toSlice(), Picture.texts().ui_TipFit)
    let zoom = unwrap imageAction(initial.toSlice(), appStrings().cmd_ZoomIn)
    Swag.require(zoom.parent == root.id and zoom.actions.has(.Invoke))
    let before = view.zoomPercent()
    Swag.require(source.perform(zoom.id, .Invoke) and view.zoomPercent() > before)
    Swag.require(source.perform(fit.id, .Invoke) and view.imageView.isFitted)

    view.imageView.setZoom(4)
    view.imageView.setPanOffset({})
    let commands = source.snapshot()
    let pan      = unwrap imageAction(commands.toSlice(), Picture.texts().ui_PanRight)
    Swag.require(pan.actions.has(.Invoke) and source.perform(pan.id, .Invoke))
    let moved = view.imageView.panOffset.x
    Swag.require(moved > 0)
    host.keyPress(.Left, .Shift)
    Swag.require(view.imageView.panOffset.x < moved)

    let rotate = unwrap imageAction(commands.toSlice(), Picture.texts().ui_RotateClockwise)
    Swag.require(source.perform(rotate.id, .Invoke) and view.imageView.rotationQuarterTurns == 1)
    view.enable(false)
    Swag.require(not source.perform(rotate.id, .Invoke))
}

// An image set keeps the graphic key when a page changes and exposes unavailable endpoints.
#test
{
    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, scopeTestFixturePath("ico/imageset-icons.ico"), false)
    defer host.shutdown()
    let view   = assume cast(*Picture.Panel, window.currentView)
    let source = unwrap Accessibility.source(view)
    let total  = cast(u64, view.imageView.movie.frameCount)
    Swag.require(total > 1)
    view.imageView.setFrameIndex(0)
    view.refreshFrame()
    let start = source.snapshot()
    Swag.require(Utf8.contains(start[0].value.toString(), Viewer.pageText(0, total).toString()))
    let previous = unwrap imageAction(start.toSlice(), appStrings().ui_PreviousPage)
    let next     = unwrap imageAction(start.toSlice(), appStrings().ui_NextPage)
    Swag.require(previous.state.has(.Unavailable) and not source.perform(previous.id, .Invoke))
    Swag.require(source.perform(next.id, .Invoke))
    let advanced = source.snapshot()
    Swag.require(advanced[0].id == start[0].id and Utf8.contains(advanced[0].value.toString(), Viewer.pageText(1, total).toString()))
    Swag.require(source.perform(previous.id, .Invoke) and view.imageView.movie.frameIndex == 0)
}
