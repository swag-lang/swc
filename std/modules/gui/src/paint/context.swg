#global #[Swag.StrictSafety]
using Core, Pixel

// Supplies the painter, renderer, and inherited disabled state for one paint event.
public struct PaintContext
{
    public
    {
        #[Swag.View]
        painter:    *Painter      // Painter receiving draw commands.
        renderer:   IRenderer     // Renderer that will execute the commands.
        isDisabled: bool          // Whether an ancestor disables the painted window.
    }
}
