#global #[Swag.StrictSafety]
#global private

using Core, Gui, Viewers

private func nodeAt(nodes: [..] const Accessibility.Node, id: Accessibility.NodeId)->maybe *const Accessibility.Node
{
    for ref node in nodes where node.id == id
    {
        return node
    }

    return null
}

#test
{
    let path = Testing.tempFilePath("scope-accessible-byte-grid-", ".bin")
    defer discard catch File.delete(path)
    var bytes: [4099] u8
    bytes[37] = 'A'_u8
    bytes[38] = 'B'_u8
    discard expect File.writeAllBytes(path, bytes)

    var host: Testing.HeadlessHost
    host.setup(920, 580)
    defer host.shutdown()
    let grid = Hex.GridView.create(ref host.root)
    var document: Hex.Document
    Swag.require(document.open(path) and document.ensure(0, document.fileSize))
    grid.exchangeDocument(ref document)
    grid.setBytesPerRow(16, false)
    host.pump()

    Swag.require(Accessibility.source(ref host.root) == null)
    let source = unwrap Accessibility.source(grid)
    const Grid = Accessibility.NodeId{.Grid, 0}
    const A    = Accessibility.NodeId{.Cell, 37}
    const B    = Accessibility.NodeId{.Cell, 38}
    Swag.require(source.perform(A, .Focus))
    var nodes = source.snapshot()
    Swag.require(nodes.front().id == Grid and nodes.front().name == Hex.texts().ui_Name)
    Swag.require(not nodes.front().actions.has(.Copy))
    let focused = unwrap nodeAt(nodes.toSlice(), A)
    Swag.require(focused.value == "41 (A)" and focused.state.has(.Focused) and not focused.bounds.isEmpty())
    Swag.require(focused.parent == Accessibility.NodeId{.Row, 32})

    host.keyPress(.Right, .Shift)
    nodes = source.snapshot()
    Swag.require((unwrap nodeAt(nodes.toSlice(), A)).state.has(.Selected))
    Swag.require((unwrap nodeAt(nodes.toSlice(), B)).state.has(.Focused | .Selected))
    Swag.require(nodes.front().actions.has(.Copy) and source.perform(Grid, .Copy))
    Swag.require(Clipboard.getString() == "41 42")

    grid.setTopRow(20)
    nodes = source.snapshot()
    let hidden = unwrap nodeAt(nodes.toSlice(), B)
    Swag.require(hidden.state.has(.Focused | .Offscreen) and hidden.bounds.isEmpty())
    Swag.require(not nodeAt(nodes.toSlice(), A))

    grid.setBytesPerRow(24, false)
    nodes = source.snapshot()
    let reflow = unwrap nodeAt(nodes.toSlice(), B)
    Swag.require(reflow.state.has(.Focused | .Selected) and not reflow.bounds.isEmpty())
    Swag.require(reflow.parent == Accessibility.NodeId{.Row, 24})
    Swag.require(not source.perform({.Cell, bytes.count}, .Focus))
    Swag.require(source.perform(A, .ExtendSelection) and grid.selectionLength() == 1)
}

#test
{
    var host: Testing.HeadlessHost
    host.setup(640, 380)
    defer host.shutdown()
    let grid   = Hex.GridView.create(ref host.root)
    let source = unwrap Accessibility.source(grid)
    let nodes  = source.snapshot()
    Swag.require(nodes.count == 1 and nodes.front().value == Hex.texts().ui_Empty)
    Swag.require(not source.perform(nodes.front().id, .Copy))
    grid.hide()
    Swag.require(Accessibility.source(grid) == null and not source.perform(nodes.front().id, .Focus))
}
