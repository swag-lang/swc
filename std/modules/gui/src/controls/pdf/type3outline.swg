#global #[Swag.StrictSafety]
#global internal
#global namespace Pdf

using Core, Pixel

private struct OutlineGeometry
{
    path:   LinePathList
    bounds: Math.Rectangle
}

// Owns immutable glyph geometry shared by the reader and placed path items.
struct Type3Outline
{
    private geometry: Shared!{OutlineGeometry}
}

impl Type3Outline
{
    func create(path: #move LinePathList)->Type3Outline
    {
        let bounds = path.controlBounds()
        return {Shared!{OutlineGeometry}.create({#move path, bounds})}
    }

    mtd const path()->maybe *const LinePathList
    {
        let geometry = .geometry.get()
        return geometry ? ref geometry.path : null
    }

    mtd const controlBounds()->Math.Rectangle
    {
        let geometry = .geometry.get()
        return geometry ? geometry.bounds : {}
    }
}
