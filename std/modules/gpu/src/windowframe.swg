#global #[Swag.StrictSafety]
#global public

// The color attachment of one acquired window image. A zero texture means no image is ready.
//
// The view is borrowed until the output presents or cancels the frame. Use a texture pass with
// the returned format and dimensions. Do not retain, sample, transfer, or destroy the view.
struct WindowFrame
{
    public
    {
        color:         TextureView
        width, height: u32
        format:        TextureFormat
    }
}
