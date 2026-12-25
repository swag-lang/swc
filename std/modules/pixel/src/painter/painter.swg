#global public

using Core, Ogl, Core.Math

// Identifies a renderer-independent program understood by every painter backend.
enum DefaultShaderId
{
    Default     // Standard antialiased shape, texture, and text rendering.
    Simple      // Non-antialiased textured rendering.
    Blur        // Separable blur pass used by layers and effects.
    Resolve     // Supersampling resolve pass used by layers.
}

// Offsets the signed distance a measured stroke stores in the vertex coverage attribute.
//
// The attribute normally carries an extruded band's ramp, one inside the contour and zero on the
// outer edge. A measured stroke needs a *signed* distance instead, because one quad has to
// describe both of its sides, and the two meanings have to travel in the same batch so a stroke
// and the joins and caps around it still draw together. They are told apart by range: a band
// never leaves zero to one, so a measured stroke is written around this bias, and any value above
// half of it is read as a distance. The contour sits half a unit either side of the bias, which
// puts the signed distance on the same scale as the ramp it replaces and leaves the screen-space
// coverage both backends derive from it unchanged.
const StrokeCoverageBias = 4.0_f32

// Antialiasing fringe half-width, in untransformed path-space pixels.
//
// The fringe band is centered on the shape contour (AAHalf inside / AAHalf
// outside), giving a 1px transition with 50% coverage on the true edge.
const AAHalf = 0.5_f32

// Defines the packed vertex format consumed by [[Pixel.RenderOgl]] and [[Pixel.RenderCpu]].
#[Swag.Pack(1)]
struct VertexLayout
{
    public
    {
        pos:   Vector2     // Position in painter path-space pixels.
        uv:    Vector2     // Normalized or tiled texture coordinates.
        color: u32         // Vertex color packed for the renderer.
        cov:   f32         // Antialiasing coverage: `1` is solid and `0` is the outer fringe edge.
    }
}

// Identifies one command in the painter's deferred command stream.
enum CommandId
{
    Clear                     // Clear the active rendering surface.
    ColorMask                 // Change writable color channels.
    Transform                 // Change the current two-dimensional transform.
    DrawTriangles             // Draw a contiguous vertex-buffer range.
    BindTexture0              // Bind the current brush texture or gradient.
    ResetTexture0             // Restore the default brush texture.
    ReleaseTexture            // Release a transient renderer-owned texture.
    StartFont                 // Begin bitmap-font rendering.
    StartMsdfFont             // Begin multi-channel signed-distance-field text rendering.
    EndFont                   // End the current font batch.
    BindTextureFont           // Bind one font-atlas texture.
    ResetTextureFont          // Unbind the current font atlas.
    SetClippingRect           // Enable a rectangular scissor region.
    ResetClippingRect         // Disable the rectangular scissor region.
    StartClippingRegion       // Begin writing a stencil clipping region.
    EndClippingRegion         // Finish writing a stencil clipping region.
    ResetClippingRegion       // Clear stencil clipping.
    SetClippingRegionMode     // Change how subsequent shapes affect stencil clipping.
    UpdateFont                // Upload pending font-atlas changes.
    StartNoOverlap            // Begin overlap-safe alpha rendering.
    StopNoOverlap             // Finish overlap-safe alpha rendering.
    SetBlendingMode           // Change the framebuffer blend operation.
    BindRenderTarget          // Redirect drawing to an off-screen target.
    UnbindRenderTarget        // Restore the previous rendering target.
    ReleaseRenderTarget       // Release a renderer-owned target.
    SetDefaultShader          // Select a renderer-independent built-in program.
    SetShader                 // Select a custom shader.
    SetShaderParam            // Update one custom-shader uniform.
    SetFontEffect             // Update MSDF font-effect uniforms.
    CaptureBackdrop           // Snapshot already drawn target colors before filtering.
    SetBackdropShader         // Select a portable backdrop filter or material pass.
    DrawScanFill              // Composite one solid path fill through the CPU scan converter.
    DrawScanClip              // Write the intersection of CPU scan fills into the clipping region.
}

// Controls optional painter behaviors.
#[Swag.EnumFlags]
enum PaintParams
{
    Zero            // Disable every optional behavior.
    Antialiased     // Generate coverage fringes along vector edges.

    // Antialias a stroke from the fragment's distance to its centre line instead of from a
    // fringe band extruded along each side.
    //
    // A banded segment costs a quad and a band on each of its long edges, eighteen vertices; a
    // measured segment costs its two triangles. A document of strokes is bound by that emission,
    // so the saving is close to the ratio. What moves in exchange is the edge itself: the band
    // pair carries a solid core out to the full half width and softens beyond it, while the
    // distance places the same contour there and softens across it, which reads a shade finer.
    // Turn it on for content whose weight is its own, and compare before making it a default.
    DistanceStrokes
    Default = Antialiased     // Use the normal antialiased configuration.
}

// Selects the geometric approximation quality used for curved paths.
enum PaintQuality
{
    Draft      // Favor fewer segments and lower tessellation cost.
    Normal     // Balance visual quality and cost.
    High       // Favor smoother curves at additional tessellation cost.
}

// Selects how newly drawn geometry changes the stencil clipping region.
enum ClippingMode
{
    Set       // Add drawn coverage to the clipping region.
    Clear     // Remove drawn coverage from the clipping region.
}

// Selects how source and destination colors are combined.
enum BlendingMode
{
    Copy              // Replace the destination with the source.
    Alpha             // Composite using source alpha.
    Add               // Add source and destination components.
    Sub               // Subtract destination components from the source.
    SubDst            // Subtract source components from the destination.
    Min               // Keep the minimum raw source/destination component.
    Max               // Keep the maximum raw source/destination component.
    DstIn             // Multiply the destination by the source alpha, ignoring the source color.
    Multiply          // Multiply source and backdrop colors, producing a darker result.
    Screen            // Multiply inverted colors, producing a lighter result.
    Overlay           // Multiply or screen according to the backdrop color.
    Darken            // Select the darker source/backdrop color before compositing.
    Lighten           // Select the lighter source/backdrop color before compositing.
    ColorDodge        // Brighten the backdrop to reflect the source color.
    ColorBurn         // Darken the backdrop to reflect the source color.
    HardLight         // Multiply or screen according to the source color.
    SoftLight         // Apply a soft source-controlled highlight or shadow.
    Difference        // Use the absolute difference between source and backdrop colors.
    Exclusion         // Apply a lower-contrast difference between source and backdrop colors.
    Hue               // Use the source hue with backdrop saturation and luminosity.
    Saturation        // Use the source saturation with backdrop hue and luminosity.
    Color             // Use the source hue and saturation with backdrop luminosity.
    Luminosity        // Use the source luminosity with backdrop hue and saturation.
    Premultiplied     // Composite a source whose colour is already weighted by its alpha.
}

internal impl BlendingMode
{
    mtd usesAdvancedBlending()->bool
    {
        switch me
        {
        case .Multiply, .Screen, .Overlay, .Darken, .Lighten, .ColorDodge, .ColorBurn, .HardLight,
             .SoftLight, .Difference, .Exclusion, .Hue, .Saturation, .Color, .Luminosity:
            return true

        default: return false
        }
    }

    mtd isSeparable()->bool
    {
        switch me
        {
        case .Multiply, .Screen, .Overlay, .Darken, .Lighten, .ColorDodge,
             .ColorBurn, .HardLight, .SoftLight, .Difference, .Exclusion:
            return true

        default: return false
        }
    }
}

// Captures the complete mutable drawing state of a [[Pixel.Painter]].
struct PaintState
{
    public
    {
        paintParams:       PaintParams       = Default     // Enabled painter behaviors.
        paintQuality:      PaintQuality      = Normal      // Curve tessellation quality.
        transform:         Transform2                      // Current path-to-surface transform.
        blendingMode:      BlendingMode      = Alpha       // Current color blend operation.
        interpolationMode: InterpolationMode = .Pixel      // Current texture sampler mode.
        clippingRect:      Math.Rectangle                  // Active surface-space clipping rectangle.
        stackClipRect:     Array!{Math.Rectangle}          // Saved nested clipping rectangles.
        clippingRectOn:    bool                            // Whether `clippingRect` is active.
        colorMask:         ColorMask                       // Channels currently writable by the renderer.
    }
}

// Selects which framebuffer color channels may be written.
struct ColorMask
{
    public
    {
        r: bool     // Allow writes to the red channel.
        g: bool     // Allow writes to the green channel.
        b: bool     // Allow writes to the blue channel.
        a: bool     // Allow writes to the alpha channel.
    }
}

// Contains resolved MSDF font-effect values sent to the text shader.
//
// Applications normally configure [[Pixel.TextEffect]]; the painter derives this
// low-level representation for the renderer.
struct FontEffectParams
{
    public
    {
        enabled:      f32       // Nonzero when at least one effect is active.
        faceDilate:   f32       // Signed expansion of the glyph face in distance-field units.
        faceSoftness: f32       // Width of the softened face edge.
        outlineWidth: f32       // Outline thickness in distance-field units.
        outlineColor: Color     // Straight-alpha outline color.
        glowColor:    Color     // Straight-alpha glow color.
        glowOffset:   f32       // Signed glow displacement in distance-field units.
        glowInner:    f32       // Inner glow boundary.
        glowOuter:    f32       // Outer glow boundary.
        glowPower:    f32       // Glow falloff exponent.
        bevel:        f32       // Bevel intensity.
    }
}

// The vertex range a `DrawTriangles` command draws, with the bounds of the points it holds.
struct TriangleBatch
{
    public
    {
        start: u32         // First vertex in the painter's vertex buffer.
        count: u32         // Number of vertices, a multiple of three.
        bbMin: Vector2     // Smallest coordinates of the points drawn.
        bbMax: Vector2     // Largest coordinates of the points drawn.
    }

    internal
    {
        fullCoverageRect:    bool = false     // Every triangle is an aligned solid-color fillRectRaw interior.
        fullCoverageTexture: bool = false     // Every triangle uses the same full-coverage texture binding.
    }
}

// Identifies a scan fill in the painter's internal contour buffers.
struct ScanFillBatch
{
    public
    {
        first: u64              // First contour index.
        end:   u64              // Exclusive end of the contour range.
        low:   Vector2          // Minimum path-space coordinates.
        high:  Vector2          // Maximum path-space coordinates.
        color: Color            // Straight-alpha solid paint.
        rule:  PathFillRule     // Winding rule used to resolve the contours.
    }

    internal stroke:     bool     // Contours are stroke fragments with matching orientation.
    internal snapToGrid: bool     // Keeps combined coverage unchanged by integer tile translations.
}

// Describes the paint source bound by a `BindTexture0` command.
//
// Records what the brush samples and how its coordinates map onto the shapes drawn with it.
struct BrushBinding
{
    public
    {
        boundRect:         Vector4               // Area the brush covers, as minimum and maximum corners.
        textureRect:       Vector4               // Normalized texture rectangle sampled across that area.
        type:              BrushType             // Kind of paint source.
        hatch:             HatchStyle            // Pattern of a hatch brush.
        uvMode:            UVMode                // How texture coordinates follow the bound area.
        interpolationMode: InterpolationMode     // Texel filtering.
        texture:           Texture               // Sampled texture, when the brush has one.
        gradientStart:     Vector2               // Start point, or center, of a gradient.
        gradientEnd:       Vector2               // End point of a linear gradient.
        gradientRadius0:   f32                   // Inner radius of a radial gradient.
        gradientRadius1:   f32                   // Outer radius of a radial gradient.
        gradientAngle0:    f32                   // Start angle of a sweep gradient.
        gradientAngle1:    f32                   // End angle of a sweep gradient.
        gradientSpread:    GradientSpread        // How a gradient continues beyond its stops.
        gradientStopStart: u64                   // First stop in the painter's gradient-stop table.
        gradientStopCount: u64                   // Number of stops, or zero for no gradient.
    }

    // Inclusive texel bounds, kept before normalization so fractional edges cannot lose a texel.
    texturePixelBounds:       Vector4
    internal radialTransform: Vector4 = {1, 0, 0, 1}
    internal radialFocus:     Vector3
}

// The operation a command performs and the parameters it reads.
union CommandOp(CommandId)
{
    case .Clear: clear: struct{ color: Color }

    // The vertex range recorded by this draw, for readers of the painter's command stream.
    public case .DrawTriangles: drawTriangles: TriangleBatch
    case .DrawScanFill:         scanFill:      ScanFillBatch
    case .DrawScanClip:         scanClip:      struct{ first, end: u64 }

    // The transform recorded for subsequent drawing commands.
    public case .Transform:                            transform:       struct{ tr: Transform2 }
    case .SetClippingRect:                             clippingRect:    struct{ rect: Math.Rectangle }
    case .StartClippingRegion, .SetClippingRegionMode: clippingRegion:  struct{ mode: ClippingMode }
    case .UpdateFont:                                  font:            struct{ fontRef: *Font }
    case .SetBlendingMode:                             blendingMode:    struct{ mode: BlendingMode }
    case .BindTextureFont:                             textureFont:     struct{ font: *Font, atlasIndex: s32 }
    case .ColorMask:                                   colorMask:       ColorMask
    case .BindRenderTarget, .ReleaseRenderTarget:      renderTgt:       struct{ tgt: *RenderTarget, paintAlpha: bool }
    case .SetDefaultShader:                            defaultShader:   struct{ id: DefaultShaderId, axis: s32, radius: f32, factor: s32 }
    case .SetShader:                                   shader:          struct{ shader: maybe *ShaderBase }
    case .SetShaderParam:                              shaderParam:     struct{ param: ShaderParamHandle, type: typeinfo, _f32: f32, _s32: s32 }
    case .SetFontEffect:                               fontEffect:      FontEffectParams
    case .CaptureBackdrop:                             backdropCapture: struct{ tgt: *RenderTarget, rect: Math.Rectangle }
    case .SetBackdropShader:                           backdropPass:    BackdropPass
    case .BindTexture0, .ReleaseTexture:               texture0:        BrushBinding
}

// Stores one deferred painter command and its command-specific payload.
//
// This is the transport format consumed by Pixel renderers. Applications
// should use `Painter` methods instead of constructing commands directly.
struct Command
{
    public
    {
        using op: CommandOp = .ResetTexture0
    }
}

// Records drawing operations as a deferred command and vertex stream.
//
// Create it with an [[Pixel.IRenderer]], call [[Pixel.Painter.begin]], issue drawing
// operations, call [[Pixel.Painter.end]], then call [[Pixel.Painter.render]]. Coordinates are
// in path-space pixels and are transformed by the current [[Core.Math.Transform2]].
//
// ## Example
//
// ```swag
// var cpu: RenderCpu
// let renderer: IRenderer = ref cpu
// var painter = Painter.create(renderer)
// painter.begin()
// painter.clear(Color.fromRgb(24, 32, 48))
// painter.fillCircle(48, 48, 24, Color.fromRgb(72, 149, 239))
// painter.end()
// ```
struct Painter
{
    // Optional backend selected for [[Pixel.Painter.render]]. It is borrowed and may
    // remain unset when the painter is used only to inspect recorded commands.
    private rendererItf: maybe IRenderer

    // The recorded frame. A renderer, a golden test or a bounds pass reads it; only the
    // drawing methods append to it.

    public readonly
    {
        commandBuffer: Array!{Command}          // Deferred renderer command stream.
        vertexBuffer:  Array!{VertexLayout}     // Packed vertices referenced by draw commands.
    }

    // Gradient stops referenced by command ranges. Keeping them beside the command stream
    // makes every recorded brush independent of the caller's lifetime without imposing a cap.
    gradientStops: Array!{GradientStop}

    // Each range references its own immutable contour points through the contour end table.
    scanPoints:       Array!{Vector2}
    scanContourEnds:  Array!{u64}
    scanClipShapes:   Array!{ScanFillBatch}
    useScanlineFills: bool

    // The stroke walk collects consistently wound fragments before emitting one fill.
    scanStroke:     bool
    scanStrokeLow:  Vector2
    scanStrokeHigh: Vector2
    scanStrokeArc:  Array!{Vector2}

    // Reusable workspaces. They only hold intermediate results of the call in progress.

    private
    {
        triangulateIdx:   Array!{s32}                  // Reusable tessellation index workspace.
        sharedLinePath:   LinePath                     // Reusable single-path workspace.
        sharedContours:   Array!{u64}                  // Path indices of the list being filled, grouped by region.
        sharedRegions:    Array!{FillRegion}           // The regions those contours form.
        sharedDirections: HashTable!{u64, Vector2}     // Outward direction of each contour point of a region.
        sharedRoundTmp:   Array!{{ factor: f32, pos: Vector2 }}     // Reusable stroke-rounding workspace.
        tess: Poly2Tri.Tessellate                      // Reusable polygon tessellator.

        // Reusable shaped run for the immediate drawString path, so per-frame text drawing
        // shapes without allocating a fresh glyph buffer on every call.
        scratchShaped:     ShapedRun                 // Reusable shaping result for immediate text drawing.
        scratchPlaced:     Array!{PlacedGlyph}       // Quad positions and rasterizations of the run being drawn.
        transientTextures: Array!{Texture}           // Renderer-owned images released after the recorded frame.
        transientTargets:  Array!{*RenderTarget}     // Off-screen targets released after nested alpha replay.
        updatedFontCaches: Array!{*GlyphCache}       // Glyph caches with an upload command in this recording.
    }

    // Recording state: the saved-state stacks, the render-target stack, and the emitted-uniform
    // memos that keep the command stream free of redundant state changes.

    private
    {
        stackState:     Array!{PaintState}     // States saved by [[Pixel.Painter.pushState]].
        stackTransform: Array!{Transform2}     // Transforms saved by [[Pixel.Painter.pushTransform]].

        stackRT: Array!{maybe *RenderTarget}     // Nested off-screen render targets.
        curRT:   maybe *RenderTarget             // Active off-screen target, or `null` for the surface.

        // Whether the bound target rebuilds its alpha by replaying the recording, as the caller
        // asked when it bound. The target carries the same answer, but only once the renderer has
        // executed that bind: while a frame is being recorded, this is the one that is true.
        stackPaintAlpha: Array!{bool}
        curPaintAlpha:   bool

        lastTexture0Type:   BrushType = SolidColor     // Last brush type emitted to the command stream.
        lastTexture0Handle: TextureHandle     // Last brush texture handle emitted.
        hasTextureFont:     bool     // Whether a glyph atlas is currently bound.

        // The paintType / gradient uniforms live per shader program, but texture0 state
        // is tracked once. Switching program (AA <-> font <-> MSDF font) leaves the new
        // program's paint uniforms stale, so a program switch forces the next texture0
        // setup to re-emit. 0 = AA/non-text, 1 = bitmap font, 2 = MSDF font.
        texture0Dirty:     bool            // Whether brush uniforms must be re-emitted.
        curTextProgram:    s32             // Active text program: `0` none, `1` bitmap, `2` MSDF.
        usesDefaultShader: bool = true     // Whether plain copies may temporarily select the simple program.

        // Last blend operation written to this command stream. The renderer begins each
        // submission with unknown external state, so this memo is invalidated at begin and
        // whenever an arbitrary shader uniform might overwrite the blend-related uniforms.
        lastBlendMode:      BlendingMode
        lastBlendModeValid: bool

        // Last MSDF font-effect uniforms emitted this frame, to skip redundant
        // SetFontEffect commands (most text shares the same -- usually empty -- effect).
        lastFontEffect: FontEffectParams     // Last emitted MSDF effect values.
        hasFontEffect:  bool     // Whether `lastFontEffect` is initialized.

        // Currently bound glyph atlas, to skip redundant per-glyph BindTextureFont commands
        // (consecutive glyphs of a run share an atlas); this keeps their triangles in one batch.
        curTextureFont:      maybe *Font     // Font owning the currently bound glyph atlas.
        curTextureFontAtlas: s32 = -1        // Zero-based bound atlas index, or `-1`.

        drawingBegin:         bool            // Whether a `begin`/`end` recording scope is active.
        submissionPending:    bool            // Whether the ended command stream has not been submitted.
        layoutOnly:           bool            // Whether text layout skips rendering commands.
        overlapMode:          bool            // Whether overlap-safe alpha rendering is active.
        canSetTexture0:       bool = true     // Whether drawing operations may change the brush texture.
        curState:             PaintState      // Current mutable drawing state.
        lastTransformCommand: Transform2      // Last transform recorded in this stream.
        lastTransformValid:   bool            // Whether that command state is known.

        // Physical device pixels per painter path-space unit. The renderer multiplies
        // every recorded coordinate by it at draw time, so the whole stream stays in
        // logical units; the painter itself only consults it for antialiasing fringes,
        // text resolution, and device-grid snapping.
        curContentScale: f32 = 1     // Device pixels per logical unit for this stream.

        // Device pixels one path-space unit covers for the purpose of curve flattening,
        // quantized by [[Pixel.Painter.setFlattenScale]]. Kept apart from the content
        // scale: flattening tolerances were calibrated against it, and folding it in
        // would re-flatten every cached path of every consumer on a scaled display.
        curFlattenScale: f32 = 1     // Flattening scale for subsequent path draws.
    }
}

impl Painter
{
    // Creates a painter that borrows `renderer` for resource ownership and submission.
    //
    // The concrete renderer must outlive this painter and every resource referenced
    // by its command stream.
    func create(renderer: IRenderer)->Painter
    {
        var result: #returntype
        result.rendererItf = renderer
        return result
    }

    // Creates a CPU painter that scan-converts eligible solid paths.
    //
    // The renderer is borrowed for the painter's lifetime. Antialiased fills with explicit
    // winding rules and solid strokes can be submitted as contours on the main surface
    // and on RGB-only BGRA target draws. Their edge coverage follows the device
    // sample grid. Large axis-aligned texture spans reuse their sample coordinates.
    func createScanline(renderer: *RenderCpu)->Painter
    {
        var result = create(renderer)
        result.useScanlineFills = true
        return result
    }

    // Selects the renderer used by [[Pixel.Painter.render]].
    //
    // Change it only when no recording is active and no renderer-owned resource is
    // referenced by the painter.
    mtd setRenderer(renderer: IRenderer)
        where .rendererItf keeps renderer
    {
        Swag.assert(not .drawingBegin)
        Swag.assert(not .submissionPending or (.scanContourEnds.isEmpty() and .scanClipShapes.isEmpty()))
        .rendererItf      = renderer
        .useScanlineFills = false
    }

    // Sets the number of physical device pixels per painter path-space unit.
    //
    // Drawing keeps using logical units: the renderer scales every recorded
    // coordinate at draw time, while antialiasing fringes, text resolution, and
    // device-grid snapping account for the real on-screen pixel size. `1`, the
    // default, draws one path-space unit per device pixel. The value survives
    // [[Pixel.Painter.begin]]; set it once per owner, or per pass when a frame mixes
    // logical and physical passes.
    mtd setContentScale(scale: f32)
    {
        Swag.assert(scale > 0)
        .curContentScale = scale
    }

    // Returns the number of physical device pixels per painter path-space unit.
    #[Swag.Inline]
    mtd const contentScale() => .curContentScale

    // Sets how many device pixels one path-space unit covers for curve flattening.
    //
    // Flattening tolerances are expressed in path units, so a consumer that zooms vector
    // geometry through its transform — a document viewer scaling a page — declares the zoom
    // here and curves stay as smooth on screen as they are at scale one. The value is
    // quantized to the power of two at or below it, between a sixty-fourth and sixty-four, so the
    // derived caches re-key on zoom *buckets* rather than on every wheel step. `1`, the
    // default, keeps the calibrated path-space tolerances untouched. Set it per pass and
    // restore it, the way [[Pixel.Painter.setContentScale]] is managed.
    //
    // Below one it declares a *minified* pass, where a path unit covers less than a device
    // pixel: round joins and caps take fewer segments, and a stroke walks its contour in
    // steps of one tolerance rather than visiting points a shared pixel could not tell
    // apart. Curve flattening itself is never coarsened — a cached contour keeps the finest
    // tessellation anything asked of it, so the result cannot depend on the order two
    // consumers reached the same geometry.
    mtd setFlattenScale(scale: f32)
    {
        Swag.assert(scale > 0)
        .curFlattenScale = Painter.quantizeFlattenScale(scale)
    }

    // Returns the flattening scale a painter asked for `scale` would use.
    //
    // The value is bucketed to the power of two at or below it, between one sixty-fourth and
    // sixty-four, so that a zoom moving continuously re-keys the flattening caches a handful of
    // times rather than on every frame. Ask this before preparing geometry ahead of a frame, so
    // what is prepared is exactly what the frame will look for.
    func quantizeFlattenScale(scale: f32)->f32
    {
        Swag.assert(scale > 0)
        var bucket = 1.0_f32
        while bucket * 2 <= scale and bucket < 64
        {
            bucket *= 2
        }

        while bucket > scale and bucket > 1.0 / 64
        {
            bucket *= 0.5
        }

        return bucket
    }

    // Returns the quantized flattening scale of subsequent path draws.
    #[Swag.Inline]
    mtd const flattenScale() => .curFlattenScale

    // Rounds a horizontal path-space position to the physical device-pixel grid.
    //
    // Valid under a translation-only transform; other transforms return the value
    // unchanged. Use it to keep hairlines and carets on whole device pixels.
    mtd const snapToDeviceX(x: f32)->f32
    {
        if not .curState.transform.isTranslationOnly()
        {
            return x
        }

        let k = .curContentScale
        return Math.round((x + .curState.transform.tx) * k) / k - .curState.transform.tx
    }

    // Rounds a vertical path-space position to the physical device-pixel grid.
    //
    // See [[Pixel.Painter.snapToDeviceX]].
    mtd const snapToDeviceY(y: f32)->f32
    {
        if not .curState.transform.isTranslationOnly()
        {
            return y
        }

        let k = .curContentScale
        return Math.round((y + .curState.transform.ty) * k) / k - .curState.transform.ty
    }

    // Returns a stroke thickness covering a whole number of device pixels.
    //
    // The result is at least one device pixel, so a one-unit hairline stays a crisp
    // single pixel on every display scale instead of a blurred fraction.
    mtd const hairline(thickness: f32 = 1)->f32
    {
        let k = .curContentScale
        return Math.max(1.0, Math.round(thickness * k)) / k
    }

    // Returns the renderer selected for this painter.
    //
    // The returned interface borrows the concrete renderer.
    mtd renderer()->IRenderer
        where result from .rendererItf
    {
        Swag.assert(.rendererItf != null, "painter has no renderer")
        return .rendererItf
    }

    // Gives the physical bounds of the target currently receiving recorded commands.
    internal mtd recordingTargetSize()->{width, height: s32}
    {
        if .curRT
        {
            return {.curRT.colorBuffer.width, .curRT.colorBuffer.height}
        }

        return .renderer().targetSize()
    }

    // Reports whether commands are currently being recorded between `begin` and `end`.
    internal mtd const isRecording()->bool => .drawingBegin

    // Marks a synchronous renderer submission complete.
    internal mtd markSubmitted()
    {
        .submissionPending = false
    }

    // Queues a transient texture for release after every preceding command has consumed it.
    internal mtd releaseTexture(texture: Texture)
        where ends .transientTextures
    {
        .transientTextures.add(texture)
    }

    // Submits the completed command stream to the selected renderer.
    //
    // Rendering is synchronous. Call [[Pixel.Painter.end]] before this method.
    // Backend failures follow [[Pixel.IRenderer.draw]]; do not present a failed submission.
    mtd render() fail
        where ends me
    {
        Swag.assert(not .drawingBegin)
        try .renderer().draw(me)
        .submissionPending = false
    }

    private func getTextureSize(brush: Brush)->{ w: s32, h: s32 }
    {
        var result: #returntype

        // For a hatch brush, texture size is always 8x8
        if brush.type == .Hatch
        {
            result.w, result.h = 8
        }
        else
        {
            result.w = brush.texture.width
            result.h = brush.texture.height
        }

        return result
    }

    private mtd resetTexture0()
    {
        if .texture0Dirty or .lastTexture0Handle or .lastTexture0Type != .SolidColor
        {
            .lastTexture0Handle = cast(TextureHandle, 0)
            .lastTexture0Type   = .SolidColor
            .texture0Dirty      = false
            .putCommand(.ResetTexture0, true)
        }
    }

    private mtd setTexture0(bvMin, bvMax: Vector2, brush: Brush)
    {
        if not .canSetTexture0
        {
            return
        }

        if brush.type == .SolidColor
        {
            .resetTexture0()
            return
        }

        let cmd = .putCommand(.BindTexture0, true)
        Swag.assert(cmd.op is .BindTexture0)
        let params = ref cmd.texture0

        // A brush normally covers the shape it fills, which is what a paint source local to the
        // shape means. A brush that states its own destination is anchored to the coordinate
        // system instead, so several shapes sample one continuous image: that is what a document
        // format's soft mask and tiled pattern both are, and neither of them moves when the shape
        // under it changes size.
        var min = bvMin
        var max = bvMax
        if brush.hasPaintRect
        {
            min = Vector2{brush.paintRect.x, brush.paintRect.y}
            max = Vector2{brush.paintRect.right(), brush.paintRect.bottom()}
        }

        params.boundRect.x = min.x
        params.boundRect.y = min.y
        params.boundRect.z = max.x
        params.boundRect.w = max.y

        let {w: wt, h: ht} = getTextureSize(brush)
        if brush.uvMode == .FillSubRect
        {
            params.texturePixelBounds = {
                Math.floor(brush.uvRect.x + 0.5),
                Math.floor(brush.uvRect.y + 0.5),
                Math.floor(brush.uvRect.right() - 0.5),
                Math.floor(brush.uvRect.bottom() - 0.5)}
            params.textureRect.x = brush.uvRect.x / wt
            params.textureRect.y = brush.uvRect.y / ht
            params.textureRect.z = brush.uvRect.right() / wt
            params.textureRect.w = brush.uvRect.bottom() / ht
            params.textureRect.x += 0.5 / wt
            params.textureRect.y += 0.5 / ht
            params.textureRect.z -= 0.5 / wt
            params.textureRect.w -= 0.5 / ht
        }
        else
        {
            params.texturePixelBounds = {}
            params.textureRect.x      = 0
            params.textureRect.y      = 0
            params.textureRect.z      = brush.tileSize.x > 0 ? brush.tileSize.x : wt
            params.textureRect.w      = brush.tileSize.y > 0 ? brush.tileSize.y : ht
        }

        params.type              = brush.type
        params.hatch             = brush.hatch
        params.texture           = brush.texture
        params.uvMode            = brush.uvMode
        params.gradientStart     = brush.gradientStart
        params.gradientEnd       = brush.gradientEnd
        params.gradientRadius0   = brush.gradientRadius0
        params.gradientRadius1   = brush.gradientRadius1
        params.radialTransform   = brush.radialTransform
        params.radialFocus       = brush.radialFocus
        params.gradientAngle0    = brush.gradientAngle0
        params.gradientAngle1    = brush.gradientAngle1
        params.gradientSpread    = brush.gradientSpread
        params.gradientStopStart = .gradientStops.count
        params.gradientStopCount = brush.gradientStops.count
        .gradientStops.add(brush.gradientStops.toSlice())

        // Pixel mode keeps its meaning at every scale: the renderers sharpen it to
        // one device pixel of smoothing per texel edge when the content scale makes
        // the texel-to-pixel mapping fractional.
        if brush.type == .Hatch
        {
            params.interpolationMode = .Pixel
        }
        else
        {
            params.interpolationMode = .curState.interpolationMode
        }

        .lastTexture0Handle = brush.texture.handle
        .lastTexture0Type   = brush.type
        .texture0Dirty      = false
    }

    private mtd startFont()
    {
        .usesDefaultShader = false
        if .curTextProgram != 1
        {
            .curTextProgram = 1
            .texture0Dirty  = true
        }

        .putCommand(.StartFont, true)
    }

    private mtd startMsdfFont()
    {
        .usesDefaultShader = false
        if .curTextProgram != 2
        {
            .curTextProgram = 2
            .texture0Dirty  = true
        }

        .putCommand(.StartMsdfFont, true)
    }

    private mtd endFont()
    {
        .usesDefaultShader = true
        if .curTextProgram != 0
        {
            .curTextProgram = 0
            .texture0Dirty  = true
        }

        .putCommand(.EndFont, true)
    }

    // Set the MSDF font-effect uniforms for the following glyph runs. Emitted only
    // when the effect changes (most runs share the same one), and must follow a
    // StartMsdfFont so the uniforms land on the MSDF font program.
    private mtd setFontEffect(fx: FontEffectParams)
    {
        if .hasFontEffect and
           .lastFontEffect.enabled == fx.enabled and
           .lastFontEffect.faceDilate == fx.faceDilate and
           .lastFontEffect.faceSoftness == fx.faceSoftness and
           .lastFontEffect.outlineWidth == fx.outlineWidth and
           .lastFontEffect.outlineColor.argb == fx.outlineColor.argb and
           .lastFontEffect.glowColor.argb == fx.glowColor.argb and
           .lastFontEffect.glowOffset == fx.glowOffset and
           .lastFontEffect.glowInner == fx.glowInner and
           .lastFontEffect.glowOuter == fx.glowOuter and
           .lastFontEffect.glowPower == fx.glowPower and
           .lastFontEffect.bevel == fx.bevel
        {
            return
        }

        .lastFontEffect = fx
        .hasFontEffect  = true

        .putCommand(.SetFontEffect{fx}, true)
    }

    private mtd resetTextureFont()
    {
        .curTextureFont      = null
        .curTextureFontAtlas = -1
        if not .hasTextureFont
        {
            return
        }

        .hasTextureFont = false
        .putCommand(.ResetTextureFont, true)
    }

    private mtd setTextureFont(font: *Font, atlasIndex: s32)
    {
        // Already bound to this atlas: nothing to emit, so the following glyph
        // triangles extend the current DrawTriangles batch instead of starting a new one.
        if .hasTextureFont and .curTextureFont == font and .curTextureFontAtlas == atlasIndex
        {
            return
        }

        .putCommand(.BindTextureFont{font, atlasIndex}, true)
        .hasTextureFont      = true
        .curTextureFont      = font
        .curTextureFontAtlas = atlasIndex
    }

    // The batch new triangles join: the last command when it already draws triangles, else a
    // new one starting at the end of the vertex buffer.
    private mtd pushTriangleBatch()->*TriangleBatch
    {
        if not .commandBuffer.isEmpty()
        {
            let last = .commandBuffer.storage() + .commandBuffer.count - 1
            if last.op is .DrawTriangles
            {
                return ref last.drawTriangles
            }
        }

        // An empty batch starts inverted, so the first point it takes in becomes both bounds.
        let cmd = .putCommand(.DrawTriangles{start: cast(u32, .vertexBuffer.count), bbMin: Vector2{Swag.F32.Max, Swag.F32.Max}, bbMax: Vector2{-Swag.F32.Max, -Swag.F32.Max}})
        Swag.assert(cmd.op is .DrawTriangles)
        return ref cmd.drawTriangles
    }

    // Grows a batch's bounds to hold one more point, in the space its vertices are recorded in.
    //
    // The bounds are what lets a backend touch only the part of the target a batch can reach.
    // The overlap-safe path is the one that needs them: it uses the destination alpha as a scratch
    // channel and has to start that channel from zero, which without bounds means clearing the
    // whole clipping rectangle once per batch — the cost of the window for the width of a stroke.
    #[Swag.Safety(.All, false)]
    private func expandBounds(bb: *TriangleBatch, pt: Vector2)
    {
        bb.bbMin.x = Math.min(bb.bbMin.x, pt.x)
        bb.bbMin.y = Math.min(bb.bbMin.y, pt.y)
        bb.bbMax.x = Math.max(bb.bbMax.x, pt.x)
        bb.bbMax.y = Math.max(bb.bbMax.y, pt.y)
    }

    private mtd pushTriangle(p1, p2, p3: Vector2, uv1, uv2, uv3: Vector2, color: Color)->u64
    {
        let batch = .pushTriangleBatch()
        batch.fullCoverageRect    = false
        batch.fullCoverageTexture = false
        batch.count += 3
        expandBounds(batch, p1)
        expandBounds(batch, p2)
        expandBounds(batch, p3)

        var ptr = .vertexBuffer.emplaceAddress(3)
        ptr.pos   = p1
        ptr.color = color.argb
        ptr.cov   = 1
        ptr.uv    = uv1
        ptr       += 1
        ptr.pos   = p2
        ptr.color = color.argb
        ptr.cov   = 1
        ptr.uv    = uv2
        ptr       += 1
        ptr.pos   = p3
        ptr.color = color.argb
        ptr.cov   = 1
        ptr.uv    = uv3

        return .vertexBuffer.count - 3
    }

    private mtd pushTriangle(p1, p2, p3: Vector2, color: Color, fullCoverageRect = false, fullCoverageTexture = false)->u64
    {
        let batch = .pushTriangleBatch()
        if batch.count == 0
        {
            batch.fullCoverageRect    = fullCoverageRect
            batch.fullCoverageTexture = fullCoverageTexture
        }
        else
        {
            batch.fullCoverageRect    = batch.fullCoverageRect and fullCoverageRect
            batch.fullCoverageTexture = batch.fullCoverageTexture and fullCoverageTexture
        }

        batch.count += 3
        expandBounds(batch, p1)
        expandBounds(batch, p2)
        expandBounds(batch, p3)

        // 'uv' is unused by the non-text shaders (they derive their texture coordinates from the
        // boundRect / textureRect uniforms), but the vertex storage is reused from frame to frame,
        // so leaving it alone would keep publishing stale bytes to anything that reads vertices
        // back.
        var ptr = .vertexBuffer.emplaceAddress(3)
        ptr.pos   = p1
        ptr.uv    = {0, 0}
        ptr.color = color.argb
        ptr.cov   = 1
        ptr       += 1
        ptr.pos   = p2
        ptr.uv    = {0, 0}
        ptr.color = color.argb
        ptr.cov   = 1
        ptr       += 1
        ptr.pos   = p3
        ptr.uv    = {0, 0}
        ptr.color = color.argb
        ptr.cov   = 1

        return .vertexBuffer.count - 3
    }

    // Emit a fringe quad: the (innerA, innerB) edge sits at full coverage and the
    // (outerA, outerB) edge fades to zero. Two triangles are appended to the
    // current draw command, reusing the given color.
    #[Swag.Safety(.All, false)]
    private mtd pushFringeQuad(innerA, outerA, innerB, outerB: Vector2, color: u32)
    {
        let batch = .pushTriangleBatch()
        batch.fullCoverageRect    = false
        batch.fullCoverageTexture = false
        batch.count += 6
        expandBounds(batch, innerA)
        expandBounds(batch, outerA)
        expandBounds(batch, innerB)
        expandBounds(batch, outerB)

        var ptr = .vertexBuffer.emplaceAddress(6)
        ptr.pos   = innerA
        ptr.uv    = {0, 0}
        ptr.color = color
        ptr.cov   = 1
        ptr       += 1
        ptr.pos   = innerB
        ptr.uv    = {0, 0}
        ptr.color = color
        ptr.cov   = 1
        ptr       += 1
        ptr.pos   = outerA
        ptr.uv    = {0, 0}
        ptr.color = color
        ptr.cov   = 0
        ptr       += 1
        ptr.pos   = innerB
        ptr.uv    = {0, 0}
        ptr.color = color
        ptr.cov   = 1
        ptr       += 1
        ptr.pos   = outerB
        ptr.uv    = {0, 0}
        ptr.color = color
        ptr.cov   = 0
        ptr       += 1
        ptr.pos   = outerA
        ptr.uv    = {0, 0}
        ptr.color = color
        ptr.cov   = 0
    }

    // Emits one stroke segment as the two triangles of a single quad.
    //
    // `p0` and `p1` are the segment's centre line, `extent` reaches from it to the quad's edge —
    // the half width plus the antialiasing margin — and `edge` is where the contour sits along
    // that reach, as a fraction of twice the half width. Coverage is written as the signed
    // distance described by [[Pixel.StrokeCoverageBias]], so the two sides come out of one span.
    #[Swag.Safety(.All, false)]
    private mtd pushStrokeSegment(p0, p1, extent: Vector2, edge: f32, color: u32)->u64
    {
        let w0 = p0 - extent
        let w1 = p1 - extent
        let w2 = p1 + extent
        let w3 = p0 + extent

        let batch = .pushTriangleBatch()
        batch.fullCoverageRect    = false
        batch.fullCoverageTexture = false
        batch.count += 6
        expandBounds(batch, w0)
        expandBounds(batch, w1)
        expandBounds(batch, w2)
        expandBounds(batch, w3)

        let covNeg = StrokeCoverageBias - edge
        let covPos = StrokeCoverageBias + edge

        // The two triangles keep the winding and the corner order the banded quad used, so a
        // caller that reads them back for a cap edge finds the same corners in the same places.
        let first = .vertexBuffer.count
        var ptr   = .vertexBuffer.emplaceAddress(6)
        ptr.pos   = w0
        ptr.uv    = {0, 0}
        ptr.color = color
        ptr.cov   = covNeg
        ptr       += 1
        ptr.pos   = w1
        ptr.uv    = {0, 0}
        ptr.color = color
        ptr.cov   = covNeg
        ptr       += 1
        ptr.pos   = w3
        ptr.uv    = {0, 0}
        ptr.color = color
        ptr.cov   = covPos
        ptr       += 1
        ptr.pos   = w1
        ptr.uv    = {0, 0}
        ptr.color = color
        ptr.cov   = covNeg
        ptr       += 1
        ptr.pos   = w3
        ptr.uv    = {0, 0}
        ptr.color = color
        ptr.cov   = covPos
        ptr       += 1
        ptr.pos   = w2
        ptr.uv    = {0, 0}
        ptr.color = color
        ptr.cov   = covPos

        return first
    }

    private mtd aaHalfPathSpace()->f32
    {
        let scale = .curState.transform.axisScale()
        let sc    = Math.min(scale.x, scale.y) * .curContentScale
        if sc <= 0.001
        {
            return AAHalf
        }

        return AAHalf / sc
    }

    private mtd aaHalfPathSpace(normal: Vector2)->f32
    {
        let device = .curState.transform.transformVector(normal)
        let length = device.x == 0 ? Math.abs(device.y) :
                     device.y == 0 ? Math.abs(device.x) : device.length()
        let sc = length * .curContentScale
        if sc <= 0.001
        {
            return AAHalf
        }

        return AAHalf / sc
    }

    // Axis-aligned edges have an exact unit normal. Skip the length and normalization
    // divisions for the two long edges and the butt ends of every small dash.
    internal func strokeUnitVector(value: Vector2)->Vector2
    {
        if value.x == 0 and Math.isFinite(value.y)
        {
            if Math.isZeroEpsilon(value.y)
            {
                return {}
            }

            return {value.x, value.y < 0 ? -1.0 : 1.0}
        }

        if value.y == 0 and Math.isFinite(value.x)
        {
            if Math.isZeroEpsilon(value.x)
            {
                return {}
            }

            return {value.x < 0 ? -1.0 : 1.0, value.y}
        }

        return value.normalizedOrZero()
    }

    // Emit a centered antialiasing fringe along the edge (startx,starty)-(endx,endy)
    // of the triangle 'tri'. The band straddles the edge (AAHalf inside / AAHalf
    // outside), the outside direction being the one pointing away from the
    // triangle centroid. Used by stroke geometry, where overlap on the inner half
    // is handled by the no-overlap blending pass.
    #[Swag.Safety(.All, false)]
    private mtd addEdgeAA(tri: u64, startx, starty, endx, endy: f32)
    {
        let v0 = .vertexBuffer.storage() + tri
        let p  = Vector2{startx, starty}
        let q  = Vector2{endx, endy}

        // Outward normal: perpendicular to the edge, pointing away from the centroid.
        let centroid = (v0[0].pos + v0[1].pos + v0[2].pos) * (1.0 / 3.0)
        var n        = strokeUnitVector({q.y - p.y, p.x - q.x})
        let mid      = (p + q) * 0.5
        if n.dot(mid - centroid) < 0
        {
            n = -n
        }

        let off = n * .aaHalfPathSpace(n)
        .pushFringeQuad(p - off, p + off, q - off, q + off, v0.color)
    }

    // Emits the same fringe for a silhouette edge whose outward side the caller already knows.
    //
    // `addEdgeAA` derives that side by reading the triangle back out of the vertex buffer and
    // comparing the edge against its centroid. A stroke does not need to be told: the quad it
    // just emitted puts the pen normal on one side of each of its two long edges. Skipping the
    // derivation removes three vertex loads per band out of a buffer that is tens of megabytes on
    // a document of strokes, and it is that walk, rather than the arithmetic, that the recording
    // was spending its time on.
    //
    // The band itself is built from the edge, exactly as `addEdgeAA` builds it, so the geometry
    // is the same to the bit: `flip` only replaces the comparison that would have chosen the
    // same direction.
    #[Swag.Safety(.All, false)]
    private mtd addEdgeAAFlipped(p, q: Vector2, flip: bool, color: u32)
    {
        var n = strokeUnitVector({q.y - p.y, p.x - q.x})
        if flip
        {
            n = -n
        }

        let off = n * .aaHalfPathSpace(n)
        .pushFringeQuad(p - off, p + off, q - off, q + off, color)
    }

    #[Swag.Inline]
    private mtd addEdgeAA(tri: u64, start, end: Vector2)
    {
        .addEdgeAA(tri, start.x, start.y, end.x, end.y)
    }

    // Records an operation with its parameters. It overwrites the previous command when
    // `replaceLast` finds the same operation there, else it appends a new command to the
    // stream. The command written is returned for callers that go on to fill its payload.
    #[Swag.Discardable, Swag.Inline]
    private mtd putCommand(op: CommandOp, replaceLast = false)->*Command
    {
        Swag.assert(.drawingBegin, "begin() not called before")

        if replaceLast and .commandBuffer.count
        {
            let last = .commandBuffer.storage() + .commandBuffer.count - 1
            if Swag.kindOf(last.op) == Swag.kindOf(op)
            {
                last.op = op
                return last
            }
        }

        let slot = .commandBuffer.emplaceAddress(1)
        slot.op = op
        return slot
    }

    private mtd updateFont(fontRef: *Font)
    {
        let cache = fontRef.cache
        if not cache.dirty or .updatedFontCaches.contains(cache)
        {
            return
        }

        .updatedFontCaches.add(cache)
        .putCommand(.UpdateFont{fontRef})
    }

    private mtd startOverlapMode(pen: Pen)
    {
        var alpha = false
        if .curState.paintParams & .Antialiased
        {
            alpha = true
        }

        if not pen.brush.isOpaque()
        {
            alpha = true
        }

        if .curPaintAlpha and .curState.paintParams & .Antialiased
        {
            alpha = true
        }

        if alpha and .curState.blendingMode == .Alpha
        {
            .overlapMode = true
            .putCommand(.StartNoOverlap, true)
            .lastBlendModeValid = false
        }
    }

    private mtd stopOverlapMode()
    {
        if .overlapMode
        {
            .overlapMode = false
            .putCommand(.StopNoOverlap, true)
            .lastBlendModeValid = false
        }
    }

    // Returns the temporary resources of an ended recording without executing its commands.
    internal mtd discardPendingSubmission()
    {
        Swag.assert(not .drawingBegin)

        if .submissionPending and .rendererItf
        {
            let renderer = .renderer()
            for command in .commandBuffer
            {
                if command.op is .ReleaseTexture
                {
                    var texture = command.texture0.texture
                    renderer.removeTexture(ref texture)
                }
                else if command.op is .ReleaseRenderTarget
                {
                    renderer.releaseRenderTarget(command.renderTgt.tgt)
                }
            }
        }

        .submissionPending = false
    }

    // Starts a fresh recording scope and resets drawing state.
    //
    // A previous scope must have ended. Existing commands and vertices are discarded.
    // Set `layoutOnly` to compute layout without emitting text geometry.
    mtd begin(layoutOnly = false)
        where ends me
    {
        .discardPendingSubmission()

        .commandBuffer.clear()
        .vertexBuffer.clear()
        .gradientStops.clear()
        .scanPoints.clear()
        .scanContourEnds.clear()
        .scanClipShapes.clear()
        .transientTextures.clear()
        .transientTargets.clear()
        .updatedFontCaches.clear()

        .drawingBegin       = true
        .lastTransformValid = false
        .layoutOnly         = layoutOnly
        .canSetTexture0     = true
        .overlapMode        = false
        .hasFontEffect      = false
        .texture0Dirty      = true
        .curTextProgram     = 0
        .usesDefaultShader  = true
        .lastBlendModeValid = false
        .curRT              = null
        .curPaintAlpha      = false
        .stackRT.clear()
        .stackPaintAlpha.clear()

        .resetState()
    }

    // Ends the active recording scope.
    mtd end()
        where ends .commandBuffer
    {
        Swag.assert(.drawingBegin)
        for texture in .transientTextures
        {
            .putCommand(.ReleaseTexture{texture: texture})
        }

        for target in .transientTargets
        {
            .putCommand(.ReleaseRenderTarget{tgt: target})
        }

        .drawingBegin      = false
        .submissionPending = true
    }

    // Records a clear of the active rendering surface.
    //
    // The current clipping rectangle and color mask apply. Enable alpha writes before clearing
    // when later blend equations need the cleared color to be an opaque backdrop.
    mtd clear(color: Color)
        where ends .commandBuffer
    {
        .putCommand(.Clear{color})
    }

    // Restores default transform, clipping, blending, interpolation, and color masks.
    mtd resetState()
        where ends .commandBuffer
        where ends .curState.stackClipRect
    {
        let previousColorMask = .curState.colorMask
        with me.curState
        {
            .paintParams  = .Default
            .paintQuality = .Normal
            .transform.setIdentity()
            .interpolationMode = .Pixel
            .blendingMode      = .Alpha
            .colorMask.r, .colorMask.g, .colorMask.b = true
            .colorMask.a       = false
        }

        .resetClippingRect()
        .resetTexture0()
        .resetTextureFont()
        .emitState(previousColorMask, true)
    }

    // Replaces the current drawing state and emits its renderer-visible changes.
    mtd setState(state: PaintState)
        where ends .commandBuffer
        where ends .curState
    {
        let hadClippingRect   = .curState.clippingRectOn
        let previousClipRect  = .curState.clippingRect
        let previousColorMask = .curState.colorMask
        .curState = state
        let clippingChanged = hadClippingRect != .curState.clippingRectOn or
                              (hadClippingRect and
                               .curState.clippingRectOn and
                               previousClipRect != .curState.clippingRect)
        if hadClippingRect and not .curState.clippingRectOn
        {
            .putCommand(.ResetClippingRect, true)
        }

        .emitState(previousColorMask, clippingChanged: clippingChanged)
    }

    private mtd emitState(previousColorMask: ColorMask, forceColorMask = false, clippingChanged = false)
    {
        .emitTransform()
        .setBlendingMode(.curState.blendingMode)
        let colorMask = .curState.colorMask
        if forceColorMask or
           previousColorMask.r != colorMask.r or
           previousColorMask.g != colorMask.g or
           previousColorMask.b != colorMask.b or
           previousColorMask.a != colorMask.a
        {
            .setColorMask(colorMask)
        }

        if .curState.clippingRectOn and clippingChanged
        {
            .emitClippingRect()
        }
    }

    // Returns a copy of the complete current drawing state.
    mtd const state()->PaintState
    {
        var result: #returntype = .curState
        return result
    }

    // Pushes a copy of the current drawing state.
    mtd pushState()
    {
        .stackState.add(.curState)
    }

    // Pops and restores the most recently pushed drawing state.
    mtd popState()
        where ends .commandBuffer
        where ends .curState
    {
        let state = .stackState.popBack()
        .setState(state)
    }

    // Adds and removes painter behavior flags atomically.
    mtd setParams(add: PaintParams, remove: PaintParams = .Zero)
    {
        .curState.paintParams |= add
        .curState.paintParams &= ~remove
    }

    // Enables the specified painter behavior flags.
    mtd addParams(add: PaintParams)
    {
        .curState.paintParams |= add
    }

    // Disables the specified painter behavior flags.
    mtd removeParams(remove: PaintParams)
    {
        .curState.paintParams &= ~remove
    }

    // Enables or disables antialiased path fringes.
    mtd setAntialiased(aa = true)
    {
        if aa
        {
            .curState.paintParams |= .Antialiased
        }
        else
        {
            .curState.paintParams &= ~.Antialiased
        }
    }

    // Enables or disables measuring a stroke's antialiasing from its centre line.
    //
    // See [[Pixel.PaintParams.DistanceStrokes]] for what it costs and what it changes.
    mtd setDistanceStrokes(on = true)
    {
        if on
        {
            .curState.paintParams |= .DistanceStrokes
        }
        else
        {
            .curState.paintParams &= ~.DistanceStrokes
        }
    }

    // Returns the currently enabled painter behavior flags.
    #[Swag.Inline]
    mtd const params() => .curState.paintParams

    // Returns the current curve tessellation quality.
    #[Swag.Inline]
    mtd const quality() => .curState.paintQuality

    // Sets the curve tessellation quality for subsequent paths.
    mtd setQuality(quality: PaintQuality)
    {
        .curState.paintQuality = quality
    }

    // Appends a translation, in path-space pixels, to the current transform.
    mtd translateTransform(x, y: f32)
        where ends .commandBuffer
    {
        if isZeroEpsilon(x) and isZeroEpsilon(y)
        {
            return
        }

        let tr = Transform2.createTranslation(x, y)
        .curState.transform.multiply(tr)
        .emitTransform()
    }

    // Appends a rotation around the path-space origin.
    mtd rotateTransform(angle: Math.Angle)
        where ends .commandBuffer
    {
        if isZeroEpsilon(angle.radians)
        {
            return
        }

        let tr = Transform2.createRotation(angle.radians, 0, 0)
        .curState.transform.multiply(tr)
        .emitTransform()
    }

    // Appends a rotation around the specified path-space center.
    mtd rotateTransform(angle: Math.Angle, centerX, centerY: f32)
        where ends .commandBuffer
    {
        if isZeroEpsilon(angle.radians)
        {
            return
        }

        let tr = Transform2.createRotation(angle.radians, centerX, centerY)
        .curState.transform.multiply(tr)
        .emitTransform()
    }

    // Appends a rotation around the current translation of the transform.
    //
    // The pivot is the transform's translation, so a shape placed there turns on the spot.
    mtd rotateTransformInPlace(angle: Math.Angle)
        where ends .commandBuffer
    {
        if isZeroEpsilon(angle.radians)
        {
            return
        }

        let tr = Transform2.createRotation(angle.radians, .curState.transform.tx, .curState.transform.ty)
        .curState.transform.multiply(tr)
        .emitTransform()
    }

    // Appends independent horizontal and vertical scale factors.
    mtd scaleTransform(x, y: f32)
        where ends .commandBuffer
    {
        if isZeroEpsilon(x - 1) and isZeroEpsilon(y - 1)
        {
            return
        }

        let tr = Transform2.createScale(x, y, 0, 0)
        .curState.transform.multiply(tr)
        .emitTransform()
    }

    // Appends a uniform scale factor.
    mtd scaleTransform(x: f32)
        where ends .commandBuffer
    {
        if isZeroEpsilon(x - 1)
        {
            return
        }

        let tr = Transform2.createScale(x, x, 0, 0)
        .curState.transform.multiply(tr)
        .emitTransform()
    }

    // Pushes a copy of the current transform.
    mtd pushTransform()
        where ends .stackTransform
    {
        .stackTransform.add(.curState.transform)
    }

    // Pops and restores the most recently pushed transform.
    mtd popTransform()
        where ends .commandBuffer
    {
        .setTransform(.stackTransform.popBack())
    }

    // Restores the identity transform.
    mtd resetTransform()
        where ends .commandBuffer
    {
        .curState.transform.setIdentity()
        .emitTransform()
    }

    // Replaces the current path-to-surface transform.
    mtd setTransform(tr: Transform2)
        where ends .commandBuffer
    {
        .curState.transform = tr
        .emitTransform()
    }

    private mtd emitTransform()
    {
        let tr = .curState.transform
        if .lastTransformValid and
           .lastTransformCommand.m11 == tr.m11 and
           .lastTransformCommand.m12 == tr.m12 and
           .lastTransformCommand.m21 == tr.m21 and
           .lastTransformCommand.m22 == tr.m22 and
           .lastTransformCommand.tx == tr.tx and
           .lastTransformCommand.ty == tr.ty
        {
            return
        }

        .lastTransformCommand = tr
        .lastTransformValid   = true
        .putCommand(.Transform{tr}, true)
    }

    // Returns the current path-to-surface transform.
    mtd const transform()->Transform2
    {
        var result: #returntype = .curState.transform
        return result
    }

    // Sets texture interpolation for subsequent textured and gradient draws.
    mtd setInterpolationMode(mode: InterpolationMode)
    {
        .curState.interpolationMode = mode
    }

    // Returns the current texture interpolation mode.
    #[Swag.Inline]
    mtd const interpolationMode() => .curState.interpolationMode

    // Replaces the current clipping rectangle with a surface-space rectangle.
    //
    // The rectangle is used as given: it is neither transformed nor intersected with the
    // previous clip. Use [[Pixel.Painter.pushClippingRect]] to nest clips.
    mtd setClippingRect(x, y, width, height: f32)
        where ends .commandBuffer
    {
        .setClippingRect({x, y, width, height})
    }

    // Replaces the current clipping rectangle with a surface-space rectangle.
    mtd setClippingRect(rect: Math.Rectangle)
        where ends .commandBuffer
    {
        if .curState.clippingRect == rect and .curState.clippingRectOn
        {
            return
        }

        .curState.clippingRect = rect
        .emitClippingRect()
    }

    private mtd emitClippingRect()
    {
        .curState.clippingRectOn = true
        .putCommand(.SetClippingRect{.curState.clippingRect}, true)
    }

    // Disables rectangular clipping and forgets every pushed clipping rectangle.
    mtd resetClippingRect()
        where ends .commandBuffer
        where ends .curState.stackClipRect
    {
        if .curState.clippingRectOn
        {
            .curState.clippingRectOn = false
            .curState.stackClipRect.clear()
            .putCommand(.ResetClippingRect, true)
        }
    }

    // Pushes the intersection of a surface-space rectangle and the current clip.
    mtd pushClippingSurfaceRect(rect: Math.Rectangle)
        where ends .commandBuffer
        where ends .curState.stackClipRect
    {
        .pushClippingRect(rect, true)
    }

    // Pushes the intersection of `rect` and the current clipping rectangle.
    //
    // Unless `isSurfacePos` is true, `rect` is moved to surface space by the translation of
    // the current transform; rotation and scale are ignored. The result is rounded to whole
    // pixels. Restore the previous clip with [[Pixel.Painter.popClippingRect]].
    mtd pushClippingRect(rect: Math.Rectangle, isSurfacePos = false)
        where ends .commandBuffer
        where ends .curState.stackClipRect
    {
        var rrect = rect
        if not isSurfacePos
        {
            rrect.offset(.curState.transform.tx, .curState.transform.ty)
        }

        rrect.round()

        if .curState.clippingRectOn
        {
            .curState.stackClipRect.add(.curState.clippingRect)
            var newRect = .curState.clippingRect
            newRect.intersect(rrect)
            .setClippingRect(newRect)
        }
        else
        {
            .setClippingRect(rrect)
        }
    }

    // Restores the clipping rectangle saved by the matching [[Pixel.Painter.pushClippingRect]].
    //
    // Popping the outermost rectangle disables rectangular clipping.
    mtd popClippingRect()
        where ends .commandBuffer
        where ends .curState.stackClipRect
    {
        if .curState.stackClipRect.isEmpty()
        {
            .resetClippingRect()
        }
        else
        {
            let clipRect = .curState.stackClipRect.popBack()
            .setClippingRect(clipRect)
        }
    }

    // Returns the current clipping rectangle, or an unbounded rectangle when clipping is disabled.
    mtd const clippingRect()->Math.Rectangle
    {
        if .curState.clippingRectOn
        {
            return .curState.clippingRect
        }

        return {0, 0, Swag.F32.Max, Swag.F32.Max}
    }

    // Reports whether rectangular clipping is currently enabled.
    mtd const hasClippingRect()->bool => .curState.clippingRectOn

    // Reports whether rectangular clipping currently rejects all drawing.
    mtd const isEmptyClippingRect()->bool => .curState.clippingRectOn and .curState.clippingRect.isEmpty()

    // Starts drawing a clipping region, which begins empty.
    //
    // Until [[Pixel.Painter.endClippingRegion]], what is drawn shades nothing: its coverage —
    // the antialiased edge, the alpha of a texture, the transparency of a colour — joins the
    // region under `mode` instead. Everything painted after that, up to
    // [[Pixel.Painter.resetClippingRegion]], is cut by the region's coverage per device pixel,
    // so a shape cut along a curve keeps a smooth edge. A render target bound inside a region
    // is not cut while it is being painted; the region applies to the layer when it is drawn.
    //
    // ```swag
    // painter.startClippingRegion()
    // painter.fillRoundRect(frame, 12, 12, Argb.White)
    // painter.endClippingRegion()
    // painter.drawTexture(frame, photo)
    // painter.resetClippingRegion()
    // ```
    mtd startClippingRegion(mode = ClippingMode.Set)
        where ends .commandBuffer
    {
        .putCommand(.StartClippingRegion{mode}, true)
        .lastBlendModeValid = false
    }

    // Changes how what is drawn next joins the region being written.
    mtd setClippingRegionMode(mode: ClippingMode)
        where ends .commandBuffer
    {
        .putCommand(.SetClippingRegionMode{mode}, true)
        .lastBlendModeValid = false
    }

    // Finishes the region and puts it into effect.
    mtd endClippingRegion()
        where ends .commandBuffer
    {
        .putCommand(.EndClippingRegion, true)
        .lastBlendModeValid = false
    }

    // Lifts the clipping region.
    mtd resetClippingRegion()
        where ends .commandBuffer
    {
        .putCommand(.ResetClippingRegion, true)
        .lastBlendModeValid = false
    }

    // Sets the color blend operation used by subsequent drawing commands.
    //
    // The artistic modes blend non-premultiplied source and backdrop colors, then composite
    // the result with source-over coverage. [[Pixel.BlendingMode.Min]] and
    // [[Pixel.BlendingMode.Max]] remain raw component equations and therefore differ from
    // [[Pixel.BlendingMode.Darken]] and [[Pixel.BlendingMode.Lighten]] when alpha is partial.
    mtd setBlendingMode(mode: BlendingMode)
        where ends .commandBuffer
    {
        .curState.blendingMode = mode
        if .lastBlendModeValid and .lastBlendMode == mode
        {
            return
        }

        .putCommand(.SetBlendingMode{mode}, true)
        .lastBlendMode      = mode
        .lastBlendModeValid = true
    }

    // Returns the color blend operation subsequent drawing commands use.
    //
    // A caller that changes the mode for part of what it draws reads it first and restores it,
    // the way it does for the transform and the flattening scale.
    mtd const blendingMode()->BlendingMode => .curState.blendingMode

    // Reports whether painting with `color` cannot change the destination.
    //
    // Both renderers drop a zero-alpha fragment under every blending mode except
    // [[Pixel.BlendingMode.Copy]], where the source replaces the destination whatever its
    // alpha: there a fully transparent fill is the erase operation, and must reach the
    // renderer instead of being culled at the recording boundary.
    internal mtd const isInvisible(color: Color)->bool => color.a == 0 and .curState.blendingMode != .Copy

    // Reports whether painting with `brush` cannot change the destination; see the color overload.
    internal mtd const isInvisible(brush: Brush)->bool => not brush.hasVisibleAlpha() and .curState.blendingMode != .Copy

    // Sets the writable framebuffer channels from a mask value.
    mtd setColorMask(cm: ColorMask)
        where ends .commandBuffer
    {
        .putCommand(.ColorMask{cm}, true)
        .curState.colorMask = cm
    }

    // Sets the writable red, green, blue, and alpha channels.
    mtd setColorMask(r, g, b, a: bool)
        where ends .commandBuffer
    {
        .setColorMask(ColorMask{r, g, b, a})
    }

    // Enables writes to RGB and disables writes to alpha.
    mtd setColorMaskColor()
        where ends .commandBuffer => .setColorMask(true, true, true, false)

    // Enables writes to all color channels.
    mtd setColorMaskFull()
        where ends .commandBuffer => .setColorMask(true, true, true, true)

    // Enables writes only to alpha.
    mtd setColorMaskAlpha()
        where ends .commandBuffer => .setColorMask(false, false, false, true)

    // Redirects subsequent drawing to an off-screen target and saves the drawing state.
    //
    // The state is reset to its defaults for the target and restored by
    // [[Pixel.Painter.unbindRenderTarget]]; binds nest. Set `paintAlpha` when the target's alpha
    // must be meaningful afterwards: the renderer then rebuilds the alpha channel by replaying
    // the draws recorded while the target was bound.
    mtd bindRenderTarget(tgt: *RenderTarget, paintAlpha = false)
        where .curRT keeps tgt
        where ends me
    {
        // The backend recomputes its model matrix when the target changes.
        .lastTransformValid = false
        .pushState()
        .putCommand(.BindRenderTarget{tgt, paintAlpha}, true)

        // A target switch may run renderer-owned passes. Emit the reset state's blend mode
        // after the bind even when it matches the stream's preceding mode.
        .lastBlendModeValid = false
        .resetState()

        if .curRT
        {
            .stackRT.add(.curRT)
        }

        .stackPaintAlpha.add(.curPaintAlpha)
        .curRT         = tgt
        .curPaintAlpha = paintAlpha
    }

    // Restores the target and drawing state active before the matching [[Pixel.Painter.bindRenderTarget]].
    mtd unbindRenderTarget()
        where ends me
    {
        // Unbinding recalculates the backend matrix before `popState` restores this one.
        .lastTransformValid = false
        .putCommand(.UnbindRenderTarget, true)

        // A paintAlpha target rebuilds its alpha using a temporary max equation on OGL. The
        // state restored by popState must re-emit its blend even when it equals the prior mode.
        .lastBlendModeValid = false
        .popState()

        if not .stackRT.isEmpty()
        {
            .curRT = .stackRT.popBack()
        }
        else
        {
            Swag.assert(.curRT != null)
            .curRT = null
        }

        .curPaintAlpha = .stackPaintAlpha.isEmpty() ? false : .stackPaintAlpha.popBack()
    }

    // Releases a pooled render target after the current recording or pending submission consumes it.
    //
    // `null` is ignored. During recording, release waits for [[Pixel.Painter.end]]. After `end`,
    // the release is appended after the commands already recorded. Between submissions, the
    // target is returned to the renderer immediately.
    mtd releaseRenderTarget(tgt: maybe *RenderTarget)
        where .commandBuffer keeps tgt
        where .transientTargets keeps tgt
        where ends me
        where ends tgt
    {
        if not tgt
        {
            return
        }

        if .drawingBegin
        {
            .transientTargets.add(tgt)
        }
        else if .submissionPending
        {
            .commandBuffer.emplaceAddress(1).op = .ReleaseRenderTarget{tgt: tgt}
        }
        else
        {
            .renderer().releaseRenderTarget(tgt)
        }
    }

    // Selects a custom shader for subsequent drawing, or restores the built-in program with `null`.
    //
    // Custom shaders are OpenGL programs; submitting one to [[Pixel.RenderCpu]] is a programmer error.
    mtd setShader(shader: maybe *ShaderBase = null)
        where ends .commandBuffer
    {
        .usesDefaultShader = shader == null
        .texture0Dirty     = true
        .putCommand(.SetShader{shader}, true)
    }

    // Selects the default antialiased or simple textured built-in program.
    //
    // Use [[Pixel.Painter.setBlurShader]] or [[Pixel.Painter.setResolveShader]]
    // for the parameterized programs.
    mtd setDefaultShader(shader: DefaultShaderId = .Default)
        where ends .commandBuffer
    {
        Swag.assert(shader == .Default or shader == .Simple)
        .usesDefaultShader = shader == .Default
        .texture0Dirty     = true
        .putCommand(.SetDefaultShader{id: shader}, true)
    }

    // Selects one separable blur pass.
    //
    // `axis` is `0` for horizontal sampling and `1` for vertical sampling.
    // `radius` must be positive.
    mtd setBlurShader(axis: s32, radius: f32)
        where ends .commandBuffer
    {
        Swag.assert((axis == 0 or axis == 1) and radius > 0)
        .usesDefaultShader = false
        .texture0Dirty     = true
        .putCommand(.SetDefaultShader{id: .Blur, axis: axis, radius: radius}, true)
    }

    internal mtd backdropTargetBounds()->Math.Rectangle
    {
        let size   = .renderer().targetSize()
        let width  = .curRT ? .curRT.colorBuffer.width : size.width
        let height = .curRT ? .curRT.colorBuffer.height : size.height
        return {0, 0, width / .contentScale(), height / .contentScale()}
    }

    internal mtd captureBackdrop(target: *RenderTarget, rect: Math.Rectangle)
        where ends .commandBuffer
    {
        .putCommand(.CaptureBackdrop{target, rect}, true)
    }

    // Records a pixel-for-pixel copy from the active target into the top left of `target`.
    //
    // `sourcePixels` uses whole device pixels from the top left of the active target.
    // The painter's transform and clip do not affect the copy. The caller owns a distinct
    // destination from the same renderer and keeps it alive until submission. Submit with the
    // same starting target that was active during recording. An empty, unaligned or out-of-bounds
    // region, or an invalid destination, returns false without recording a command. Backend
    // failures are reported by [[Pixel.IRenderer.draw]].
    mtd tryCopyTargetRegion(target: *RenderTarget, sourcePixels: Math.Rectangle)->bool
        where ends .commandBuffer
    {
        var aligned = sourcePixels
        aligned.round()
        let {width, height} = .recordingTargetSize()
        if sourcePixels.isEmpty() or
           sourcePixels != aligned or
           not Math.Rectangle{0, 0, width, height}.contains(sourcePixels) or
           not target.colorBuffer.isValid() or
           (.curRT and target.handle == .curRT.handle) or
           sourcePixels.width > target.colorBuffer.width or
           sourcePixels.height > target.colorBuffer.height
        {
            return false
        }

        .captureBackdrop(target, sourcePixels)
        return true
    }

    internal mtd setBackdropShader(params: BackdropPass)
        where ends .commandBuffer
    {
        .usesDefaultShader = false
        .texture0Dirty     = true
        .putCommand(.SetBackdropShader{params}, true)
    }

    // Selects the supersampling resolve program.
    //
    // `factor` must be between `1` and `8`, inclusive.
    mtd setResolveShader(factor: s32)
        where ends .commandBuffer
    {
        Swag.assert(factor >= 1 and factor <= 8)
        .usesDefaultShader = false
        .texture0Dirty     = true
        .putCommand(.SetDefaultShader{id: .Resolve, factor: factor}, true)
    }

    // Records a new value for one uniform of the current custom shader.
    mtd setShaderParam(param: ShaderParamHandle, val: s32)
        where ends .commandBuffer
    {
        .lastTransformValid = false
        .lastBlendModeValid = false
        .putCommand(.SetShaderParam{param: param, type: s32, _s32: val})
    }

    // Records a new floating-point value for one uniform of the current custom shader.
    mtd setShaderParam(param: ShaderParamHandle, val: f32)
        where ends .commandBuffer
    {
        .lastTransformValid = false
        .lastBlendModeValid = false
        .putCommand(.SetShaderParam{param: param, type: f32, _f32: val})
    }
}
