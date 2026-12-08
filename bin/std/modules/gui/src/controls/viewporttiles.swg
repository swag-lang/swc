#global internal

using Core, Pixel

// Evaluate every edge from the same origin. A tile's right edge and its neighbour's
// left edge must snap to the same device pixel even when the viewport is scrolled.
func viewportTileDestination(painter: *const Painter, bounds: Math.Rectangle, origin, density: Math.Point)->Math.Rectangle
{
    let left   = painter.snapToDeviceX(origin.x + bounds.x / density.x)
    let top    = painter.snapToDeviceY(origin.y + bounds.y / density.y)
    let right  = painter.snapToDeviceX(origin.x + bounds.right() / density.x)
    let bottom = painter.snapToDeviceY(origin.y + bounds.bottom() / density.y)
    return {left, top, right - left, bottom - top}
}
