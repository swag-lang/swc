#global #[Swag.StrictSafety]
#global public

using Core, Core.Math

// Reports a renderer resource that the graphics backend could not allocate or update.
struct RenderResourceError
{
    public using base: Swag.BaseError     // Message describing the refused resource operation.
}

// Describes one drawing context owned by an [[Pixel.IRenderer]].
//
// The renderer creates and invalidates this value. Callers may read the dimensions and preserve
// the opaque renderer state unchanged.
struct RenderContext
{
    public
    {
        data:   maybe *void     // Opaque renderer-owned state.
        width:  s32             // Drawable width, in pixels.
        height: s32             // Drawable height, in pixels.
    }
}

// Executes painter command streams and owns every resource created through it.
//
// `IRenderer` is a borrowed dynamic interface. [[Pixel.RenderGpu]],
// [[Pixel.RenderCpu]], and third-party backends implement the same contract, so
// code that records or submits painter work does not need a closed backend list.
// The concrete renderer must outlive the interface value, its painters, and all
// textures and render targets created through it.
interface IRenderer
{
    // Creates a drawing context of the requested size.
    //
    // `shared` is borrowed during the call and belongs to this same renderer.
    // The returned context remains owned by the caller until [[Pixel.IRenderer.deleteContext]].
    mtd createContext(width, height: s32, shared: maybe *RenderContext = null)->RenderContext fail
        where ends me

    // Releases renderer state held by `context` and invalidates the descriptor.
    mtd deleteContext(context: *RenderContext)
        where ends context.data
        where ends me

    // Returns the glyph cache owned by this renderer.
    //
    // The pointer remains valid until the concrete renderer is destroyed.
    mtd fontCache()->*FontCache

    // Initializes renderer-owned resources.
    //
    // Call this once before creating textures or submitting painter work.
    mtd init()

    // Selects the rendering context used by following operations.
    mtd setCurrentContext(rc: RenderContext)
        where me keeps rc

    // Starts a frame for `rc` and resets the renderer transform.
    mtd begin(rc: RenderContext)
        where me keeps rc

    // Finishes recording for the current frame and retires temporary drawing resources.
    mtd end()
        where ends me

    // Clears the active target to transparent black.
    mtd clear()

    // Returns the active target size in pixels.
    mtd targetSize()->struct { width, height: s32 }

    // Restricts following direct writes to a surface-space rectangle.
    mtd setScissorRect(rect: Math.Rectangle)

    // Disables the surface-space scissor rectangle.
    mtd resetScissorRect()

    // Executes a completed painter command stream synchronously.
    //
    // Reports backend errors through `fail`. A failed submission can have partially changed its
    // targets; do not present them. The backend restores the caller's target binding and releases
    // transient resources queued by the stream. Record a fresh, complete frame before retrying.
    mtd draw(painter: *Painter) fail
        where ends me

    // Binds an off-screen target for following direct operations.
    //
    // `vp` optionally limits the viewport. A backend may use the complete target
    // when it has no distinct viewport state.
    mtd bindRenderTarget(target: *RenderTarget, vp: maybe *Math.Rectangle = null)
        where me keeps target
        where ends me

    // Reads a rectangle of an off-screen target into a new image.
    //
    // Returns an invalid image if the backend cannot complete the transfer.
    mtd readRenderTarget(target: *const RenderTarget, x, y, width, height: s32)->Image

    // Reads the active target, then restores its parent target.
    //
    // Returns an invalid image if the backend cannot complete the transfer.
    mtd unbindRenderTargetToImage(x, y, width, height: s32)->Image

    // Restores the previous render target or the frame surface.
    mtd unbindRenderTarget()

    // Creates an off-screen target owned by this renderer.
    //
    // Returns a target with an invalid color buffer when the backend cannot allocate it.
    mtd createRenderTarget(width, height: s32)->RenderTarget
        where ends me

    // Releases an off-screen target and invalidates its descriptor.
    mtd deleteRenderTarget(target: *RenderTarget)
        where ends me

    // Copies an image into a texture owned by this renderer.
    //
    // Textures hold display values: [[Pixel.ColorEncoding.Linear]] light is clipped at one, encoded as
    // sRGB and stored in [[Pixel.PixelFormat.RGBA8]]. The other images keep their pixel format.
    // Returns an invalid texture if the source is invalid or the backend cannot upload it.
    mtd addImage(image: Image)->Texture
        where ends me

    // Copies a planar 4:2:0, 4:2:2, or 4:4:4 picture into a texture owned by this renderer.
    //
    // The result carries the view's planar format and draws like any other texture, through the
    // opacity of the view if it has one. A backend
    // with shaders keeps the planes and converts while it samples, which is why a decoder is
    // allowed to hand its picture over unconverted; one without converts here, once per upload.
    // Returns an invalid texture if the backend cannot allocate or upload every plane.
    mtd addImage(view: *const YuvPlanarView)->Texture
        where ends me

    // Converts a PQ or HLG picture into an sRGB texture owned by this renderer.
    //
    // The result is an ordinary texture, `RGBA8` for a view with an opacity and `RGB8` for an opaque one. A
    // backend with shaders converts on the graphics processor. One is [[Pixel.HdrDiffuseWhite]]: brighter
    // light and colors outside sRGB are clipped. Returns an invalid texture for an invalid view or when the
    // backend cannot allocate or upload every plane.
    mtd addImage(view: *const HdrPlanarView)->Texture
        where ends me

    // Replaces all tightly packed bytes of a texture owned by this renderer.
    //
    // Planar bytes are ordered as luma, chromaB, then chromaR, with top-down rows and no padding;
    // 4:2:0 chroma planes use rounded-up half dimensions. This overload keeps the texture's YUV
    // matrix and range and makes it opaque; use the planar view overload to replace those as well.
    // `pixels` holds at least all of these bytes; a shorter slice is refused and changes nothing.
    // Returns false when it is too short or the backend cannot complete the upload. After a
    // backend failure the caller must stop using the texture because its contents may have changed.
    mtd updateTexture(texture: Texture, pixels: [..] const u8)->bool

    // Replaces the planar picture held by a texture created from a view.
    //
    // The view must have the texture's dimensions and chroma subsampling: a texture's storage
    // geometry is fixed when it is created. Its opacity can come and go. Returns false when the view is incompatible or the
    // backend cannot complete every plane upload.
    mtd updateTexture(texture: Texture, view: *const YuvPlanarView)->bool

    // Replaces the picture of a texture created from a high dynamic range view.
    //
    // The view must have the dimensions and the chroma layout of the first one, and an opacity if that one
    // had one. Its depths and colors can change. Returns false when the view is incompatible or the backend
    // cannot complete the conversion.
    mtd updateTexture(texture: Texture, view: *const HdrPlanarView)->bool
        where ends me

    // Reads a texture into the requested tightly packed pixel format.
    //
    // Returns an empty byte array if the backend cannot complete the transfer.
    mtd readTexturePixels(texture: Texture, pixelFormat: PixelFormat)->Array!{u8}

    // Releases a texture and invalidates its descriptor.
    mtd removeTexture(texture: *Texture)
        where ends me

    // Translates following painter submissions in surface pixels.
    mtd translateTransform(x, y: f32)

    // Rotates following painter submissions around the surface origin.
    mtd rotateTransform(angle: Math.Angle)

    // Rotates following painter submissions around a surface-space center.
    mtd rotateTransform(angle: Math.Angle, centerX, centerY: f32)

    // Scales following painter submissions independently on both axes.
    mtd scaleTransform(x, y: f32)

    // Scales following painter submissions uniformly.
    mtd scaleTransform(scale: f32)

    // Restores the identity world transform.
    mtd resetTransform()

    // Acquires a pooled off-screen target at least as large as requested.
    //
    // Allocation failure returns an owned descriptor with an invalid color buffer, as with
    // [[Pixel.IRenderer.createRenderTarget]]. Release it normally. Submitting a painter that
    // uses such a target reports the failure through [[Pixel.IRenderer.draw]].
    mtd acquireRenderTarget(width, height: s32)->*RenderTarget
        where ends me

    // Returns a pooled target to this renderer; `null` is ignored.
    mtd releaseRenderTarget(target: maybe *RenderTarget)
        where me keeps target
        where ends me
        where ends target
}

// Loads pixels from an image file and uploads them to a texture owned by `renderer`.
//
// File access and decoding errors use `fail`. A backend that cannot upload the decoded
// pixels returns an invalid texture, as with [[Pixel.IRenderer.addImage]].
func loadTexture(renderer: IRenderer, fileName: string)->Texture fail
    where ends renderer
    where waits
{
    let image = try Image.load(fileName)
    return renderer.addImage(image)
}

// Optional renderer capability for direct BC1, BC2, and BC3 texture uploads.
//
// Backends that do not implement this interface can still accept a
// [[Pixel.CompressedTextureSource]] through [[Pixel.CompressedTextureSource.upload]], which decodes
// it to an image and calls [[Pixel.IRenderer.addImage]].
public interface ICompressedTextureRenderer
{
    // Uploads an owned BC1, BC2, or BC3 source, borrowing its blocks for this call.
    //
    // Returns an invalid texture when the backend cannot upload the compressed representation.
    mtd addCompressedImage(source: *const CompressedTextureSource)->Texture
}
