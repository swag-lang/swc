#global public

using Core.Math

// Identifies a persistent rendering view owned by a [[Prism.Renderer]].
#[Swag.Opaque]
struct RenderViewHandle
{
    slot:       u32
    generation: u64
}

impl RenderViewHandle
{
    // Reports whether this handle names a slot. The renderer checks whether its generation is live.
    mtd const isValid()->bool => .slot != 0
}

// Renders one camera into a caller-owned target in [[Prism.Renderer.renderViews]].
//
// Reuse the handle for the same camera across frames to preserve its temporal history. The
// target size defines the viewport and the camera's aspect ratio. A sampled target can be
// composed on screen, read by another view or bound with [[Prism.CommandList.setTexture]].
struct RenderView
{
    public
    {
        view:       RenderViewHandle                   // Persistent history created by the renderer.
        camera:     OrbitCamera                        // Camera for this draw.
        target:     TargetHandle                       // Destination on the renderer's device.
        settings:   RenderSettings                     // Rendering settings for this draw.
        background: Vector4                            // Display color under uncovered pixels.
        overlays:   [..] const IRenderOverlay = []     // Overlays borrowed for this draw.
        textures:   [..] const ViewTexture    = []     // Sampled targets bound to raster materials in this draw.
    }
}

// Binds the display color of a sampled target to a scene material for one raster view.
//
// The target uses the renderer's display encoding in an `Rgba8` attachment. Prism decodes its
// sRGB color when shading. The material keeps its texture coordinates, transform and color
// factor. For a screen that emits light, use the emissive slot and a nonzero emissive factor.
struct ViewTexture
{
    public
    {
        material: u32     // Index in the uploaded scene's materials.
        slot:     TextureSlot = .BaseColor     // The base color or emissive slot.
        target:   TargetHandle     // Sampled target on the renderer's device.
    }
}

// Places a sampled view output in one region of a display target.
struct ViewComposition
{
    public
    {
        source: TargetHandle     // The sampled view output.
        region: PassRegion       // Destination rectangle in pixels, from the top left. Both dimensions are positive.
    }
}
