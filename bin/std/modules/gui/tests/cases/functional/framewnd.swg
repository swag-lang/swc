#global private

using Swag, Core, Pixel

// Returns the middle of the rows, or of the columns, that `line` crosses in another color than the
// ground around the frame.
func inkCenter(image: *const Image, line: s32, vertical: bool)->f32
{
    let ground = image.pixelColor(0, 0)
    let count  = cast(s32, vertical ? image.height : image.width)
    var first  = count
    var last   = -1
    for at in count
    {
        if image.pixelColor(vertical ? line : at, vertical ? at : line) != ground
        {
            first = Math.min(first, at)
            last  = at
        }
    }

    Swag.require(last >= first, "the anchor must protrude from its edge")
    return cast(f32, first + last + 1) * 0.5
}

// A callout anchor is centered on its position along each of the four edges.
#test
{
    var host: Testing.HeadlessHost
    host.setup(200, 200)
    defer host.shutdown()

    let frame = Wnd.create!{FrameWnd}(ref host.root, null, {40, 40, 120, 120})
    frame.setFrameForm(.Square)
    frame.setFrameFlags(add: .Borders)
    frame.invalidatePadding = -20
    frame.anchorPosition    = 60

    // A line two units outside the edge crosses the anchor alone.
    let edges = [FrameWndAnchor.Left, .Right, .Top, .Bottom]
    for edge in edges
    {
        frame.anchor = edge
        frame.invalidate()
        let image = host.renderSettled()
        let line  = edge == .Left or edge == .Top ? 37_s32 : 162
        let ink   = inkCenter(ref image, line, vertical: edge == .Left or edge == .Right)
        Swag.require(Math.abs(ink - 100) <= 1, Format.toString("the anchor of edge % stands at %", edge, ink).toString())
    }
}
