using Core, Pixel

// Supplies the painter, renderer, and inherited disabled state for one paint event.
public struct PaintContext
{
    public
    {
        painter:    *Painter      // Painter receiving draw commands.
        renderer:   IDevice     // Renderer that will execute the commands.
        isDisabled: bool          // Whether an ancestor disables the painted window.
    }
}
