#global #[Swag.StrictSafety]
#global public

using Core, Core.Math

// Reports a renderer resource that the graphics backend could not allocate or update.
struct RenderResourceError
{
    public using base: Swag.BaseError     // Message describing the refused resource operation.
}

// Describes one drawable owned by an [[Pixel.IRenderer]].
//
// The renderer creates and invalidates this value. `data` is opaque backend
// state; callers preserve it unchanged and only read the dimensions and opaque
// render handle.
struct RenderContext
{
    public
    {
        renderHandle: maybe *const void     // Platform drawable handle, or `null` for an off-screen context.
        data:         maybe *void           // Opaque renderer-owned state.
        width:        s32                   // Drawable width, in pixels.
        height:       s32                   // Drawable height, in pixels.
    }
}

// Kind of native handle carrying external image memory and synchronization between graphics APIs.
enum ExternalImageHandleType
{
    Win32Opaque
    OpaqueFileDescriptor     // File descriptor plus one, with zero reserved for an absent handle.
}

// A Vulkan color image and its binary semaphores exported for import by a same-device OpenGL
// renderer. The owner either transfers all handles to [[Pixel.IRenderer.importExternalImage]]
// or releases them with [[Pixel.ExternalImage.close]].
struct ExternalImage
{
    public
    {
        handleType:     ExternalImageHandleType     // Native handle representation used by all three handles.
        memoryHandle:   maybe *void     // Native handle of one dedicated RGBA8 image allocation.
        memorySize:     u64             // Size of the dedicated Vulkan allocation.
        readyHandle:    maybe *void     // Signaled by Vulkan when the image is ready to sample.
        reusableHandle: maybe *void     // Signaled by OpenGL after the frame has sampled it.
        deviceUuid:     [16] u8         // UUID of the Vulkan physical device.
        driverUuid:     [16] u8         // UUID of the Vulkan driver.
        width:          s32             // Image width, in texels.
        height:         s32             // Image height, in texels.
    }
}

impl ExternalImage
{
    // Closes the unimported handles and clears the descriptor.
    mtd close()
    {
        #static if #os == Swag.TargetOs.Windows or #os == Swag.TargetOs.Linux
        {
            #[Swag.Trusted("The descriptor owns its handles, and forgets them once they are closed")]
            {
                closeExternalHandle(.handleType, .memoryHandle)
                closeExternalHandle(.handleType, .readyHandle)
                closeExternalHandle(.handleType, .reusableHandle)
            }
        }

        deref me = {}
    }
}

// Executes painter command streams and owns every resource created through it.
//
// `IRenderer` is a borrowed dynamic interface. [[Pixel.RenderOgl]],
// [[Pixel.RenderCpu]], and third-party backends implement the same contract, so
// code that records or submits painter work does not need a closed backend list.
// The concrete renderer must outlive the interface value, its painters, and all
// textures and render targets created through it.
interface IRenderer
{
    // Reports whether contexts created by this backend need a platform drawable.
    mtd const needsNativeWindow()->bool

    // Creates a context for an opaque platform drawable or an off-screen surface.
    //
    // `shared` is borrowed during the call and belongs to this same renderer.
    // The returned context remains owned by the caller until [[Pixel.IRenderer.deleteContext]].
    mtd createContext(renderHandle: maybe *const void, width, height: s32, shared: maybe *RenderContext = null)->RenderContext fail
        where result from renderHandle
        where me keeps renderHandle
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
    // OpenGL requires a current context; software backends may do nothing.
    mtd init()

    // Selects the rendering context used by following operations.
    //
    // A backend that does not use a platform context may use only its dimensions.
    mtd setCurrentContext(rc: RenderContext)
        where me keeps rc

    // Starts a frame for `rc` and resets the renderer transform.
    mtd begin(rc: RenderContext)
        where me keeps rc

    // Finishes the current frame and presents it when the backend has a display surface.
    mtd end()
        where ends me

    // Clears the active target to transparent black.
    mtd clear()

    // Returns the active target size in pixels.
    mtd targetSize()->{ width, height: s32 }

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

    // Imports a same-device Vulkan image and its binary semaphores as an OpenGL texture.
    //
    // Consumes the exported handles, including on failure. A renderer without compatible
    // external memory support fails with [[Pixel.RenderResourceError]].
    mtd importExternalImage(image: ExternalImage)->Texture fail

    // Queues a GPU wait for the external producer.
    //
    // By default, the renderer returns the image to the producer at the end of the next frame.
    // With `hold`, the texture can be drawn in multiple frames until
    // [[Pixel.IRenderer.releaseExternalImage]] returns it.
    mtd acquireExternalImage(texture: Texture, hold: bool = false) fail
        where ends me

    // Returns a held texture to its external producer after all previously queued draws.
    //
    // The texture must no longer be sampled until it is acquired again. Fails if this renderer
    // no longer owns the texture or it was not acquired with `hold`.
    mtd releaseExternalImage(texture: Texture) fail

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
    // Returns false when the backend cannot complete the upload. The caller must stop using
    // the texture because its contents may have changed before the failure was reported.
    mtd updateTexture(texture: Texture, pixels: *const u8)->bool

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
