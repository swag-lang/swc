#global public

using Core

// Configures an off-screen layer recording scope.
struct LayerBeginInfo
{
    public
    {
        width:        s32                       // Logical layer width, in pixels.
        height:       s32                       // Logical layer height, in pixels.
        renderScale:  s32          = 1          // Supersampling factor, clamped to the range `1` through `8`.
        paintAlpha:   bool         = true       // Preserve alpha through a separate resolve when needed.
        clearColor:   Color        = Color.fromArgb(Argb.Zero)     // Initial straight-alpha color.
        antialiased:  bool         = true       // Enable antialiasing while recording.
        blendingMode: BlendingMode = .Alpha     // Initial blend mode.
    }
}

// Configures the blurred shadow generated for an off-screen layer.
struct LayerShadowInfo
{
    public
    {
        enabled: bool          // Generate and draw a shadow when true.
        margin:  s32   = 8     // Extra pixels reserved around the layer for blur.
        radius:  f32   = 8     // Separable blur radius, in pixels.
        offsetX: f32           // Horizontal shadow offset, in pixels.
        offsetY: f32           // Vertical shadow offset, in pixels.
        color:   Color = Color.fromArgb(150, Argb.Black)     // Shadow tint and opacity.
    }
}

// Configures compositing an off-screen layer into the current painter target.
struct LayerDrawInfo
{
    public
    {
        dstRect:           Math.Rectangle                  // Destination rectangle in painter path space.
        color:             Color             = Color.fromArgb(Argb.White)     // Multiplicative tint.
        interpolationMode: InterpolationMode = .Linear     // Sampling used while scaling.
        blendingMode:      BlendingMode      = .Alpha      // Color blend operation used to composite the layer.
        writeAlpha:        bool              = true        // Composite the layer alpha channel separately.
        alphaBlendingMode: BlendingMode      = .Max        // Blend operation for the alpha-only pass.
        releaseAfterDraw:  bool              = true        // Queue layer targets for release after drawing.
        shadow:            LayerShadowInfo                 // Optional blurred shadow.
    }
}

// Records painter commands into an off-screen render target and composites the result.
//
// A layer owns renderer targets until [[Pixel.Layer.release]] or a draw configured with
// `releaseAfterDraw`. Calls must follow `begin`, drawing, `end`, then optional
// `resolve`/`blur`/`buildShadow`/`draw`.
struct Layer
{
    public
    {
        renderer:      maybe IRenderer         // Borrowed renderer used to allocate targets.
        painter:       maybe *Painter          // Borrowed painter receiving layer commands.
        paintTarget:   maybe *RenderTarget     // Supersampled recording target, if allocated.
        contentTarget: maybe *RenderTarget     // Resolved content target, if allocated.
        shadowTarget:  maybe *RenderTarget     // Shadow-composited target, if allocated.
        width:         s32                     // Logical content width, in pixels.
        height:        s32                     // Logical content height, in pixels.
        renderScale:   s32 = 1                 // Active supersampling factor.
        deviceScale:   f32 = 1                 // Painter content scale captured at `begin`.
        active:        bool                    // Whether recording is between `begin` and `end`.
        resolved:      bool                    // Whether content is at logical resolution.
    }

    private
    {
        shadowCacheValid:   bool
        shadowCacheMargin:  s32
        shadowCacheRadius:  f32
        shadowCacheOffsetX: f32
        shadowCacheOffsetY: f32
        shadowCacheColor:   Color
    }
}

impl Layer
{
    // Begins recording into a newly acquired off-screen target.
    //
    // The painter and its selected renderer are borrowed until release. Dimensions must be positive.
    mtd begin(painter: *Painter, info: LayerBeginInfo)
        where .painter keeps painter
        where .contentTarget keeps painter
        where .paintTarget keeps painter
        where me keeps me
        where painter keeps painter
        where .renderer keeps painter
        where .painter keeps .contentTarget
        where .painter keeps .paintTarget
        where .painter keeps .painter
        where .painter keeps .shadowTarget
        where painter keeps .contentTarget
        where painter keeps .paintTarget
        where painter keeps .painter
        where painter keeps .shadowTarget
        where ends .renderer
        where ends .contentTarget
        where ends .paintTarget
        where ends .painter
        where ends .shadowTarget
        where ends painter
    {
        Swag.assert(not .active)
        Swag.assert(info.width > 0 and info.height > 0)

        .release()
        let renderer = painter.renderer()
        .renderer    = renderer
        .painter     = painter
        .width       = info.width
        .height      = info.height
        .renderScale = Math.clamp(info.renderScale, 1, 8)

        // Dimensions are logical: the renderer maps recorded drawing to device
        // pixels, so the targets hold width x deviceScale texels per logical unit.
        .deviceScale   = painter.contentScale()
        .paintTarget   = renderer.acquireRenderTarget(.deviceWidth() * .renderScale, .deviceHeight() * .renderScale)
        .contentTarget = .paintTarget
        .active        = true
        .resolved      = .renderScale == 1

        let paintTarget = .paintTarget
        with painter
        {
            .bindRenderTarget(paintTarget, info.paintAlpha)
            .setAntialiased(info.antialiased)
            .setColorMaskFull()
            .clear(info.clearColor)
            .setColorMaskColor()
            .setBlendingMode(info.blendingMode)
        }
    }

    // Ends the active off-screen recording scope.
    mtd end()
        where .painter keeps .painter
        where ends .painter
    {
        Swag.assert(.active)
        .painter!.unbindRenderTarget()
        .active = false
    }

    // Returns the allocation width of the resolved layer content, in whole device texels.
    private mtd const deviceWidth()->s32 => cast(s32, Math.ceil(.width * .deviceScale))

    // Returns the allocation height of the resolved layer content, in whole device texels.
    private mtd const deviceHeight()->s32 => cast(s32, Math.ceil(.height * .deviceScale))

    // Content extents in device texels, kept exact: rendering fills width x deviceScale
    // texels, so a ceil'ed source rectangle would minify the content into its logical
    // footprint and blend the cleared padding texels into the last column and row.
    private mtd const contentDeviceWidth()->f32 => .width * .deviceScale

    private mtd const contentDeviceHeight()->f32 => .height * .deviceScale

    // Downsamples supersampled content to the layer's device resolution.
    //
    // Calling this more than once is harmless.
    mtd resolve()
        where .contentTarget keeps .renderer
        where .painter keeps .painter
        where .painter keeps .paintTarget
        where .painter keeps .renderer
        where ends .paintTarget
        where ends .painter
        where ends .renderer
    {
        Swag.assert(not .active)
        if .resolved
        {
            return
        }

        let renderer       = unwrap .renderer
        let painter        = unwrap .painter
        let paintTarget    = unwrap .paintTarget
        let renderScale    = .renderScale
        let resolvedTarget = renderer.acquireRenderTarget(.deviceWidth(), .deviceHeight())

        // Source rectangles address target texels, destination rectangles are
        // logical painter units mapped to device pixels at draw time.
        let srcRect = Math.Rectangle{0, 0, .contentDeviceWidth() * renderScale, .contentDeviceHeight() * renderScale}
        let dstRect = Math.Rectangle{0, 0, .width, .height}

        with painter
        {
            .bindRenderTarget(resolvedTarget)
            .setResolveShader(renderScale)
            .setColorMaskFull()
            .setBlendingMode(.Copy)
            .clear(Argb.Zero)
            .drawTexture(dstRect, srcRect, paintTarget.colorBuffer)
            .setDefaultShader()
            .unbindRenderTarget()
            .releaseRenderTarget(paintTarget)
        }

        .paintTarget   = null
        .contentTarget = resolvedTarget
        .resolved      = true
    }

    // Replaces the resolved content with a separable Gaussian blur.
    //
    // `radius` is in target texels; nonpositive values leave the layer
    // unchanged. Repeated calls compose, and the blurred result lasts until release.
    mtd blur(radius: f32)
        where .contentTarget keeps .renderer
        where .painter keeps .paintTarget
        where .painter keeps .renderer
        where .painter keeps .shadowTarget
        where .painter keeps .contentTarget
        where .painter keeps .painter
        where ends .contentTarget
        where ends .paintTarget
        where ends .painter
        where ends .renderer
        where ends .shadowTarget
    {
        Swag.assert(not .active)
        if radius <= 0
        {
            return
        }

        if .shadowTarget
        {
            .painter!.releaseRenderTarget(.shadowTarget)
            .shadowTarget     = null
            .shadowCacheValid = false
        }

        .resolve()
        let renderer = unwrap .renderer
        let painter  = unwrap .painter
        let content  = unwrap .contentTarget
        let target1  = renderer.acquireRenderTarget(.deviceWidth(), .deviceHeight())
        let target2  = renderer.acquireRenderTarget(.deviceWidth(), .deviceHeight())
        let dstRect  = Math.Rectangle{0, 0, .width, .height}
        let srcRect  = Math.Rectangle{0, 0, .contentDeviceWidth(), .contentDeviceHeight()}

        with painter
        {
            .bindRenderTarget(target1)
            .setBlurShader(0, radius)
            .setBlendingMode(.Copy)
            .setColorMaskFull()
            .clear(Argb.Zero)
            .drawTexture(dstRect, srcRect, content.colorBuffer)
            .setDefaultShader()
            .unbindRenderTarget()
        }

        with painter
        {
            .bindRenderTarget(target2)
            .setBlurShader(1, radius)
            .setBlendingMode(.Copy)
            .setColorMaskFull()
            .clear(Argb.Zero)
            .drawTexture(dstRect, srcRect, target1.colorBuffer)
            .setDefaultShader()
            .unbindRenderTarget()
            .releaseRenderTarget(content)
            .releaseRenderTarget(target1)
        }

        if .paintTarget == content
        {
            .paintTarget = null
        }

        .contentTarget = target2
    }

    // Builds the optional blurred shadow and composites the layer content into it.
    //
    // Recording must have ended. A disabled shadow leaves the layer unchanged.
    mtd buildShadow(info: LayerShadowInfo)
        where .contentTarget keeps .renderer
        where .painter keeps .paintTarget
        where .painter keeps .renderer
        where .shadowTarget keeps .renderer
        where .painter keeps .painter
        where .painter keeps .shadowTarget
        where ends .paintTarget
        where ends .painter
        where ends .renderer
        where ends .shadowTarget
    {
        Swag.assert(not .active)
        if not info.enabled
        {
            return
        }

        .resolve()
        let margin = Math.max(info.margin, 0)
        if .shadowTarget
        {
            if .shadowCacheValid and
               .shadowCacheMargin == margin and
               .shadowCacheRadius == info.radius and
               .shadowCacheOffsetX == info.offsetX and
               .shadowCacheOffsetY == info.offsetY and
               .shadowCacheColor == info.color
            {
                return
            }

            .painter!.releaseRenderTarget(.shadowTarget)
            .shadowTarget     = null
            .shadowCacheValid = false
        }

        // Destination rectangles are logical, source rectangles address the texels
        // of the already device-resolution targets.
        let shadowWidth  = .width + 2 * margin
        let shadowHeight = .height + 2 * margin
        let devShadowW   = cast(s32, Math.ceil(shadowWidth * .deviceScale))
        let devShadowH   = cast(s32, Math.ceil(shadowHeight * .deviceScale))
        let sourceRect   = Math.Rectangle{0, 0, .contentDeviceWidth(), .contentDeviceHeight()}
        let targetRect   = Math.Rectangle{margin, margin, .width, .height}
        let fullDstRect  = Math.Rectangle{0, 0, shadowWidth, shadowHeight}
        let fullSrcRect  = Math.Rectangle{0, 0, shadowWidth * .deviceScale, shadowHeight * .deviceScale}
        let renderer     = unwrap .renderer
        let painter      = unwrap .painter
        let content      = unwrap .contentTarget
        let target1      = renderer.acquireRenderTarget(devShadowW, devShadowH)
        let target2      = renderer.acquireRenderTarget(devShadowW, devShadowH)

        with painter
        {
            .bindRenderTarget(target1)
            .setDefaultShader(.Simple)
            .setBlendingMode(.Copy)
            .setColorMaskFull()
            .clear(Argb.Zero)
            .drawTexture(targetRect, sourceRect, content.colorBuffer)
            .unbindRenderTarget()
        }

        with painter
        {
            .bindRenderTarget(target2)
            .setBlurShader(0, info.radius)
            .setBlendingMode(.Copy)
            .setColorMaskFull()
            .clear(Argb.Zero)
            .drawTexture(fullDstRect, fullSrcRect, target1.colorBuffer)
            .setDefaultShader()
            .unbindRenderTarget()
        }

        var imageRect = targetRect
        imageRect.offset(-info.offsetX, -info.offsetY)

        with painter
        {
            .bindRenderTarget(target1)
            .setBlurShader(1, info.radius)
            .setBlendingMode(.Copy)
            .setColorMaskFull()
            .drawTexture(fullDstRect, fullSrcRect, target2.colorBuffer, info.color)
            .setDefaultShader(.Simple)
            .setBlendingMode(.Alpha)
            .drawTexture(imageRect, sourceRect, content.colorBuffer)
            .setDefaultShader()
            .unbindRenderTarget()
            .releaseRenderTarget(target2)
        }

        .shadowTarget       = target1
        .shadowCacheValid   = true
        .shadowCacheMargin  = margin
        .shadowCacheRadius  = info.radius
        .shadowCacheOffsetX = info.offsetX
        .shadowCacheOffsetY = info.offsetY
        .shadowCacheColor   = info.color
    }

    // Composites the resolved layer into the painter.
    //
    // The layer is released afterward when `info.releaseAfterDraw` is true.
    mtd draw(info: LayerDrawInfo)
        where .contentTarget keeps .renderer
        where .painter keeps .paintTarget
        where .painter keeps .renderer
        where .shadowTarget keeps .renderer
        where .painter keeps .contentTarget
        where .painter keeps .painter
        where .painter keeps .shadowTarget
        where ends .paintTarget
        where ends .painter
        where ends .renderer
        where ends .shadowTarget
        where ends .contentTarget
    {
        Swag.assert(not .active)

        // The destination is logical; the source addresses device texels.
        var dstRect = info.dstRect
        var srcRect = Math.Rectangle{0, 0, .contentDeviceWidth(), .contentDeviceHeight()}
        var texture = .texture()

        if info.shadow.enabled
        {
            .buildShadow(info.shadow)
            let margin = Math.max(info.shadow.margin, 0)

            // The shadow texture includes its margins and the shifted content. Scale
            // all of them together, or resizing a retained layer moves its content.
            let scaleX = dstRect.width / .width
            let scaleY = dstRect.height / .height
            dstRect.offset((info.shadow.offsetX - margin) * scaleX, (info.shadow.offsetY - margin) * scaleY)
            dstRect.width  += 2 * margin * scaleX
            dstRect.height += 2 * margin * scaleY
            srcRect        = Math.Rectangle{0, 0, (.width + 2 * margin) * .deviceScale, (.height + 2 * margin) * .deviceScale}
            texture        = .shadowTarget!.colorBuffer
        }
        else
        {
            .resolve()
        }

        with let painter = unwrap .painter
        {
            .pushState()
            .setDefaultShader()
            .setAntialiased(false)
            .setInterpolationMode(info.interpolationMode)
            .setColorMaskColor()
            .setBlendingMode(info.blendingMode)
            .drawTexture(dstRect, srcRect, texture, info.color)

            if info.writeAlpha
            {
                .setBlendingMode(info.alphaBlendingMode)
                .setColorMaskAlpha()
                .drawTexture(dstRect, srcRect, texture, info.color)
            }

            .popState()
        }

        if info.releaseAfterDraw
        {
            .release()
        }
    }

    // Returns the resolved layer texture.
    //
    // Supersampled content is resolved on demand. The texture remains renderer-owned
    // and valid until the layer is released.
    mtd texture()->Texture
        where .contentTarget keeps .renderer
        where .painter keeps .paintTarget
        where .painter keeps .renderer
        where .painter keeps .painter
        where ends .paintTarget
        where ends .painter
        where ends .renderer
    {
        .resolve()
        return .contentTarget!.colorBuffer
    }

    // Returns the logical layer rectangle with origin `(0, 0)`.
    //
    // Use it as a destination rectangle. When sampling the layer texture directly,
    // remember its texels are at device resolution: one logical unit covers the
    // painter content scale in texels.
    mtd sourceRect()->Math.Rectangle => Math.Rectangle{0, 0, .width, .height}

    // Releases every owned render target and resets the layer.
    //
    // During recording, targets are queued until `end`. After `end`, they are appended after the
    // pending commands; between submitted streams they return directly to the renderer. The
    // borrowed painter and renderer are cleared.
    // Calling `release` on an empty layer is harmless.
    mtd release()
        where .painter keeps .contentTarget
        where .painter keeps .paintTarget
        where .painter keeps .shadowTarget
        where ends .contentTarget
        where ends .paintTarget
        where ends .painter
        where ends .shadowTarget
        where ends .renderer
    {
        let painter       = .painter
        let renderer      = .renderer
        let paintTarget   = .paintTarget
        let contentTarget = .contentTarget
        let shadowTarget  = .shadowTarget

        if painter
        {
            painter.releaseRenderTarget(paintTarget)
            if contentTarget != paintTarget
            {
                painter.releaseRenderTarget(contentTarget)
            }

            painter.releaseRenderTarget(shadowTarget)
        }
        else if renderer
        {
            renderer.releaseRenderTarget(paintTarget)
            if contentTarget != paintTarget
            {
                renderer.releaseRenderTarget(contentTarget)
            }

            renderer.releaseRenderTarget(shadowTarget)
        }

        .paintTarget      = null
        .contentTarget    = null
        .shadowTarget     = null
        .painter          = null
        .renderer         = null
        .shadowCacheValid = false
        .active           = false
        .resolved         = false
    }

    // Releases every owned render target safely for the painter's current recording state.
    //
    // This is an alias for [[Pixel.Layer.release]], which preserves command order for an active
    // recording or ended submission and releases targets directly between submitted streams.
    mtd releaseImmediate()
        where .painter keeps .contentTarget
        where .painter keeps .paintTarget
        where .painter keeps .shadowTarget
        where ends .contentTarget
        where ends .paintTarget
        where ends .painter
        where ends .shadowTarget
        where ends .renderer
    {
        .release()
    }
}
