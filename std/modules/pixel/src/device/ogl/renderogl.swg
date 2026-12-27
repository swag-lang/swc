#global public

using Swag, Core, Core.Math, Core.StrConv, Ogl

private
{
    const BaseVertexShader = #include("shaders/base.vert")
    const BasePixelShader  = #include("shaders/base.frag")

    const VertexShaderSimple = #include("shaders/simple.vert")
    const PixelShaderSimple  = #include("shaders/simple.frag")

    const VertexShaderAA = #include("shaders/aa.vert")
    const PixelShaderAA  = #include("shaders/aa.frag")

    const PixelShaderYuv      = #include("shaders/yuv.frag")
    const VertexShaderHdr     = #include("shaders/hdr.vert")
    const PixelShaderHdr      = #include("shaders/hdr.frag")
    const PixelShaderBlur     = #include("shaders/blur.frag")
    const PixelShaderResolve  = #include("shaders/resolve.frag")
    const PixelShaderBackdrop = #include("shaders/backdrop.frag")

    const VertexShaderFont    = #include("shaders/font.vert")
    const PixelShaderFont     = #include("shaders/font.frag")
    const PixelShaderFontMsdf = #include("shaders/font_msdf.frag")

    const KhrAdvancedBlendShaderHeader = "#extension GL_KHR_blend_equation_advanced : require\nlayout(blend_support_all_equations) out;\n"

    const AdvancedBlendingNone:        u8 = 0
    const AdvancedBlendingKhrCoherent: u8 = 1
    const AdvancedBlendingNvCoherent:  u8 = 2
    const AdvancedBlendingKhrBarrier:  u8 = 3
    const AdvancedBlendingNvBarrier:   u8 = 4

    // How the context answers whether the driver reset the device: not at all, through the core
    // entry point of OpenGL 4.5, or through `GL_ARB_robustness`.
    const ResetQueryNone: u8 = 0
    const ResetQueryCore: u8 = 1
    const ResetQueryArb:  u8 = 2

    // Coverage masks kept alive at once. A mask costs a full render-target plane, and only the
    // surface and the layers open over it are ever sampled together.
    const MaxClipMasks = 4_u64
}

// Sets the glyph-coverage exponent used by the font shaders.
//
// This approximates linear-space text compositing when framebuffer blending uses
// nonlinear sRGB.
// 1.0 = off; ~1.33 (= 1/0.75) is a mild, safe correction for dark-on-light text.
const FontGamma = 1.0_f32 / 0.75

// MSDF distance range in atlas texels mapped to the stored [0,1] range.
//
// The value must remain twice the font atlas spread.
const MsdfRange = 16.0_f32

#[Swag.Strict]
alias TextureHandle = u64     // Opaque renderer texture identifier.
const InvalidTextureHandle: TextureHandle = cast(TextureHandle, 0)     // Sentinel that identifies no texture.

#[Swag.Strict]
alias RenderTargetHandle = u64     // Opaque renderer framebuffer identifier.
const InvalidRenderTargetHandle: RenderTargetHandle = cast(RenderTargetHandle, 0)     // Sentinel that identifies no framebuffer.

#[Swag.Strict]
alias RenderTargetSurfaceHandle = u64     // Opaque renderer depth/stencil-surface identifier.
const InvalidRenderTargetSurfaceHandle: RenderTargetSurfaceHandle = cast(RenderTargetSurfaceHandle, 0)     // Sentinel that identifies no surface.

// Holds the coded planes of a high dynamic range picture, beside the sRGB texture they were converted to.
internal struct HdrPlanes
{
    internal luma, chromaB, chromaR, alpha: GLuint
}

// Holds the planes of a planar texture, beside the luma handle the caller carries.
//
// Public only because it names the type of a renderer field, which the generated module surface
// spells out; nothing outside this backend has any use for it.
internal struct ChromaPlanes
{
    internal
    {
        chromaB:     GLuint
        chromaR:     GLuint
        alpha:       GLuint     // Zero until a picture with an opacity is uploaded.
        hasAlpha:    bool       // Whether the current picture has one.
        factors:     YuvConversionFactors
        matrix:      YuvMatrix
        studioRange: bool
    }
}

// GL objects imported from one Vulkan image's dedicated allocation and semaphores.
private struct ImportedExternalImage
{
    memory:   GLuint
    ready:    GLuint
    reusable: GLuint
    held:     bool
}

// A clipping region drawn as coverage: one channel per device pixel of the target it serves.
#[Swag.Opaque]
internal struct ClipMask
{
    framebuffer: GLuint
    texture:     GLuint
    width:       s32
    height:      s32
    lastUse:     u64     // Stamp of the last request that selected this mask, for reuse order.
    dirty:       Math.Rectangle
}

// Clipping state suspended while a render target is painted independently.
internal struct SuspendedClipMask
{
    index: s32
    on:    bool
}

// Executes [[Pixel.Painter]] command streams through OpenGL.
//
// A renderer is non-copyable and owns its shaders, textures, buffers, and queued
// render targets. Borrow it as an [[Pixel.IRenderer]], create a
// [[Pixel.RenderContext]], call `init`, then bracket frames with `begin` and `end`.
// The artistic blend modes use advanced blend equations, with explicit barriers when the
// context does not provide coherent ordering; call
// [[Pixel.RenderOgl.supportsAdvancedBlending]] after `init` before selecting one on
// a context whose driver capabilities are not known.
#[Swag.NoCopy, Swag.ReflectPublic]
struct RenderOgl
{
    public
    {
        // Glyph storage and font views of this renderer. A glyph atlas carries a GPU texture created
        // in this renderer's context, so it must not outlive it: fonts are created through this cache
        // and released with the renderer.
        fonts: FontCache

        // The built-in shaders. Bind one with [[Pixel.Painter.setShader]] and feed its uniforms
        // with [[Pixel.Painter.setShaderParam]] to build a custom pass.
        shaderSimple:   ShaderSimple      // Built-in non-antialiased shader.
        shaderAA:       ShaderAA          // Built-in antialiased shader.
        shaderYuv:      ShaderYuv         // Built-in planar 4:2:0 shader.
        shaderBlur:     ShaderBlur        // Built-in separable-blur shader.
        shaderResolve:  ShaderResolve     // Built-in supersampling-resolve shader.
        shaderFont:     ShaderFont        // Built-in bitmap-font shader.
        shaderFontMsdf: ShaderFont        // Built-in MSDF-font shader.

        // Device pixels the overlap-safe path has cleared as alpha scratch.
        //
        // Compare with [[Pixel.RenderOgl.scratchFullPixels]] to measure the saving on the same
        // batches. Reset both counters with [[Pixel.RenderOgl.resetScratchCounters]].
        readonly scratchClearedPixels: u64

        // Device pixels the same batches would clear using their whole clipping rectangles.
        //
        // This is the reference cost for [[Pixel.RenderOgl.scratchClearedPixels]], accumulated
        // since the last call to [[Pixel.RenderOgl.resetScratchCounters]].
        readonly scratchFullPixels: u64

        // Times [[Pixel.RenderOgl.recoverLostDevice]] rebuilt this renderer after a device reset.
        readonly deviceResets: u32
    }

    // The GPU objects and the state mirror of the context. Everything here belongs to the
    // OpenGL context this renderer owns; reaching in from outside would desynchronize the mirror.

    private
    {
        using native:   NativeRenderOgl     // Platform-specific context operations.
        vertexbuffer:   GLuint              // OpenGL streaming vertex buffer.
        worldTransform: Transform2          // Current painter world transform.

        // The transform the model matrix was last built from, and the scissor currently in force,
        // in device pixels from the top left. Both are what lets a draw narrow the region it
        // touches to the geometry it is about to draw.
        deviceTransform: Transform2
        scissorBox:      Math.Rectangle
        scissorOn:       bool
        zeroStrokeAlpha: Math.Rectangle          // Known zero destination alpha in the current target.
        orthoMatrix:     Matrix4x4               // Current surface projection matrix.
        modelMatrix:     Matrix4x4               // Current model matrix.
        whiteTexture:    GLuint                  // Built-in one-pixel white texture.
        clearTexture:    GLuint                  // Built-in one-pixel transparent texture, drawn for a lost texture.
        hatchTextures:   [HatchStyle] GLuint     // Built-in hatch texture handles.
        // The two chroma planes of every planar texture, keyed by the luma handle the caller
        // holds. A texture is one handle everywhere else in this module, and a planar picture is
        // three: keeping the other two here is what lets it travel as an ordinary texture.
        chromaPlanes: HashTable!{TextureHandle, ChromaPlanes}

        // Same-device Vulkan images imported by GL_EXT_memory_object_win32, keyed by their GL
        // texture names. The app closes the exported Win32 handles immediately after import.
        // The coded planes of every texture made from a high dynamic range view, by its handle.
        hdrPlanes:   HashTable!{TextureHandle, HdrPlanes}
        shaderHdr:   ShaderHdr
        hdrVertices: GLuint     // A vertex array without attributes.

        externalImages:         HashTable!{TextureHandle, ImportedExternalImage}
        pendingExternalSignals: Array!{TextureHandle}

        // Textures that store their top row first, as the compressed blocks of a top-down
        // container do when they cannot be reversed in place. Drawing one flips its vertical
        // texture coordinate, and reading it back reverses its rows.
        topDownTextures: HashSet!{TextureHandle}

        // The program a planar texture displaced, restored as soon as one stops being drawn.
        planarPrevShader: maybe *ShaderBase

        gradientTexture:         GLuint                              // Dynamically sized gradient-stop table.
        gradientTextureCapacity: u64                                 // Stop slots allocated in `gradientTexture`.
        gradientUploadValid:     bool                                // Upload arrays match the stop table in the current texture.
        boundProgram:            GLuint                              // Program bound by this submission.
        boundProgramValid:       bool                                // Whether `boundProgram` is known for this submission.
        shaderUniformsValid:     bool                                // Base uniforms match state in the current shader.
        paintType0:              BrushType         = .SolidColor     // Paint source last bound on texture unit 0.
        paintBoundRect:          Vector4                             // Last texture-0 brush bounds.
        paintTextureRect:        Vector4                             // Last normalized texture-0 source rectangle.
        paintTexturePixelBounds: Vector4                             // Last texture-0 inclusive texel bounds.
        paintTextureW:           f32                                 // Last texture-0 width.
        paintTextureH:           f32                                 // Last texture-0 height.
        paintTextureFlipY:       f32                                 // Last texture-0 vertical flip, 1 for a top-down texture.
        paintUVMode:             UVMode            = .Fill           // Last texture-0 UV mode.
        paintInterpolation:      InterpolationMode = .Pixel          // Last texture-0 interpolation.
        textureSamplers:         [6]GLuint                           // Brush filters plus bitmap/MSDF font filters.
        boundSampler0:           GLuint                              // Last unit-0 sampler bound in the current submission.
        boundSampler0Valid:      bool                                // Whether `boundSampler0` is known for unit 0.
        boundSampler1:           GLuint                              // Last unit-1 font sampler bound in the current submission.
        boundSampler1Valid:      bool                                // Whether `boundSampler1` is known for unit 1.
        gradientOffsetUpload:    Array!{Vector4}                     // Reused first texture row.
        gradientColorUpload:     Array!{Vector4}                     // Reused second texture row.
        blendingMode:            BlendingMode      = .Alpha          // Active OpenGL blending mode.
        blendStateMode:          BlendingMode      = .Alpha          // Logical mode last written to OpenGL.
        blendStateValid:         bool                                // Whether that mode still describes OpenGL state.
        colorMask:               ColorMask         = {true, true, true, false}     // Painter-requested channel mask.
        curRC:                   RenderContext                       // Active drawable and viewport.
        activeTextureUnit:       GLenum                              // Active unit last selected in a painter submission.
        activeTextureValid:      bool                                // Whether that unit is known in the active submission.
        activeTextureCaching:    bool                                // Direct renderer operations stay uncached outside drawImpl.

        #[Swag.Owns]
        stackReleasedRT: Array!{maybe *RenderTarget}     // Targets queued for deferred release.
        stackRT:         Array!{maybe *RenderTarget}     // Nested bound render targets.
        curRT:           maybe *RenderTarget             // Active off-screen target, if any.
        shaderBackdrop:  ShaderBackdrop
        curShader:       maybe *ShaderBase     // Active shader, or the default shader.
        overlapMode:     bool        // Whether overlap-safe alpha drawing is active.
        alphaReplay:     bool        // Whether commands are being replayed to rebuild a target's alpha plane.
        contentScale:    f32 = 1     // Device pixels per unit of the painter stream being drawn.

        // The clipping region, rendered as coverage into a texture the size of the target and read
        // by every fragment at its device position. The hardware stencil holds one bit per pixel,
        // and a region cut along a curve needs the fraction of each pixel its edge covers.
        clipMasks:             Array!{ClipMask}              // One mask per target size a region was drawn for.
        clipMaskClock:         u64                           // Counter stamping each mask request, for reuse order.
        clipMaskIndex:         s32 = -1                      // Mask of the region in force, or none yet.
        clipMaskOn:            bool                          // Whether fragments are cut by the region.
        clipMaskWriting:       bool                          // Whether fragments are writing the region.
        stackClipMaskOn:       Array!{SuspendedClipMask}     // Regions suspended by the render targets bound inside them.
        nativeContext:         maybe *const void             // Shared native OpenGL context owned by interface-created drawables.
        offscreen:             bool                          // Contexts own invisible drawables and never present to the desktop.
        contextCount:          u32                           // Number of live interface-created drawables.
        contexts:              Array!{*OglContext}           // The live interface-created drawables, which share `nativeContext`.
        generation:            TextureGeneration             // Device generation stamped on every texture and target.
        exportGeneration:      TextureGeneration             // Receiving renderer's device generation for an offscreen peer.
        resetQuery:            u8                            // How the context reports a device reset, if it does.
        rendererName:          String                        // Driver name copied while the context is healthy.
        deviceLost:            bool                          // Whether a reported reset still waits for a replacement context.
        advancedBlending:      u8                            // Advanced blend-equation family supplied by the current context.
        advancedBarrierActive: bool                          // Whether this context must keep later framebuffer touches in separate passes.
    }
}

private impl RenderOgl
{
    mtd setActiveTexture(unit: GLenum)
    {
        if not .activeTextureCaching
        {
            glActiveTexture(unit)
            return
        }

        if .activeTextureValid and .activeTextureUnit == unit
        {
            return
        }

        glActiveTexture(unit)
        .activeTextureUnit  = unit
        .activeTextureValid = true
    }

    func oglContext(rc: RenderContext)->*OglContext
    {
        Swag.assert(rc.data != null, "OpenGL render context has no backend state")
        return cast(*OglContext, rc.data)
    }

    internal func hasExtension(name: string)->bool
    {
        var count: GLint
        glGetIntegerv(GL_NUM_EXTENSIONS, ref count)
        for idx in count
        {
            let value = glGetStringi(GL_EXTENSIONS, cast(GLuint, idx))
            if value and cast(string, cast(const cstring, value)) == name
            {
                return true
            }
        }

        return false
    }

    internal func supportsCoreVersion(requiredMajor, requiredMinor: GLint)->bool
    {
        var major, minor: GLint
        glGetIntegerv(GL_MAJOR_VERSION, ref major)
        glGetIntegerv(GL_MINOR_VERSION, ref minor)
        return major > requiredMajor or (major == requiredMajor and minor >= requiredMinor)
    }

    func advancedBlendEquation(mode: BlendingMode)->GLenum
    {
        switch mode
        {
        case .Multiply:   return GL_MULTIPLY_KHR
        case .Screen:     return GL_SCREEN_KHR
        case .Overlay:    return GL_OVERLAY_KHR
        case .Darken:     return GL_DARKEN_KHR
        case .Lighten:    return GL_LIGHTEN_KHR
        case .ColorDodge: return GL_COLORDODGE_KHR
        case .ColorBurn:  return GL_COLORBURN_KHR
        case .HardLight:  return GL_HARDLIGHT_KHR
        case .SoftLight:  return GL_SOFTLIGHT_KHR
        case .Difference: return GL_DIFFERENCE_KHR
        case .Exclusion:  return GL_EXCLUSION_KHR
        case .Hue:        return GL_HSL_HUE_KHR
        case .Saturation: return GL_HSL_SATURATION_KHR
        case .Color:      return GL_HSL_COLOR_KHR
        case .Luminosity: return GL_HSL_LUMINOSITY_KHR
        default:          return GL_FUNC_ADD
        }
    }

    mtd const usesKhrAdvancedBlending()->bool => .advancedBlending == AdvancedBlendingKhrCoherent or .advancedBlending == AdvancedBlendingKhrBarrier

    mtd const requiresAdvancedBlendBarrier()->bool => .advancedBlending == AdvancedBlendingKhrBarrier or .advancedBlending == AdvancedBlendingNvBarrier

    // Starts a new framebuffer-touching pass on contexts whose advanced equations are not
    // coherent. Once a command stream selects an artistic mode, every later touch is isolated:
    // standard draws and clears also count as touches in the extension contract.
    mtd prepareFramebufferTouch()
    {
        if not .advancedBarrierActive
        {
            return
        }

        switch .advancedBlending
        {
        case AdvancedBlendingKhrBarrier: glBlendBarrierKHR()
        case AdvancedBlendingNvBarrier:  glBlendBarrierNV()
        }
    }

    mtd finishAdvancedBlendPass()
    {
        // Keep the barrier state latched across draw calls. Swapping or ending a command stream
        // does not end the extension's framebuffer-touch ordering contract; the first clear or
        // draw of the next stream must still start behind a barrier.
        .prepareFramebufferTouch()
    }

    // Returns the text of one shader source, past the byte-order mark it may start with.
    //
    // A shader travels as the bytes of its file, and GLSL accepts nothing at all before
    // `#version`: a mark an editor left at the start of one makes every program built from it
    // fail to compile, which reaches the screen as a picture that simply never draws.
    internal func shaderSource(bytes: [..] const u8)->string
    {
        if bytes.count >= 3 and bytes[0] == 0xEF and bytes[1] == 0xBB and bytes[2] == 0xBF
        {
            return Swag.makeString(bytes.buffer + 3, bytes.count - 3)
        }

        return Swag.makeString(bytes.buffer, bytes.count)
    }

    // Fails with the driver's log when the shader did not compile.
    //
    // A driver may fill the log after a successful compile too, so only the status decides.
    func checkShaderCompiled(shaderID: GLuint) fail
    {
        var status: GLint
        glGetShaderiv(shaderID, GL_COMPILE_STATUS, ref status)
        if status
        {
            return
        }

        var logLength: GLint
        glGetShaderiv(shaderID, GL_INFO_LOG_LENGTH, ref logLength)
        var log: String
        log.reserve(cast(u64, logLength) + 1)
        var written: GLsizei
        glGetShaderInfoLog(shaderID, logLength, ref written, log.buffer)
        log.resizeUninitialized(cast(u64, written))
        fail Swag.SystemError{Errors.mkString(Format.toString("cannot compile a shader: %", log))}
    }

    // Fails with the driver's log when the program did not link.
    func checkProgramLinked(programID: GLuint) fail
    {
        var status: GLint
        glGetProgramiv(programID, GL_LINK_STATUS, ref status)
        if status
        {
            return
        }

        var logLength: GLint
        glGetProgramiv(programID, GL_INFO_LOG_LENGTH, ref logLength)
        var log: String
        log.reserve(cast(u64, logLength) + 1)
        var written: GLsizei
        glGetProgramInfoLog(programID, logLength, ref written, log.buffer)
        log.resizeUninitialized(cast(u64, written))
        fail Swag.SystemError{Errors.mkString(Format.toString("cannot link a shader program: %", log))}
    }

    mtd createShaders()
    {
        // Programs share three vertex stages. Keep those compiled objects for the whole batch
        // instead of compiling the same source again for each fragment stage.
        func compileVertex(source: [..] const u8)->GLuint fail
        {
            var text: String = shaderSource(source)
            text.replace("#include base", shaderSource(BaseVertexShader))
            let shader = glCreateShader(GL_VERTEX_SHADER)
            defer #fail glDeleteShader(shader)
            var pointer: maybe *const u8 = text.buffer
            var length = cast(GLint, text.length)
            glShaderSource(shader, 1, ref pointer, ref length)
            glCompileShader(shader)
            try checkShaderCompiled(shader)
            return shader
        }

        let simple = expect compileVertex(VertexShaderSimple)
        defer glDeleteShader(simple)
        let aa = expect compileVertex(VertexShaderAA)
        defer glDeleteShader(aa)
        let font = expect compileVertex(VertexShaderFont)
        defer glDeleteShader(font)
        let hdr = expect compileVertex(VertexShaderHdr)
        defer glDeleteShader(hdr)

        var baseBuilder: StringBuilder
        if .usesKhrAdvancedBlending()
        {
            baseBuilder.appendString(KhrAdvancedBlendShaderHeader)
        }

        baseBuilder.appendString(shaderSource(BasePixelShader))
        let baseSource = baseBuilder.moveToString()

        scope
        {
            expect .createShader(ref .shaderSimple, simple, PixelShaderSimple, baseSource)
            let text0 = glGetUniformLocation(cast(GLuint, .shaderSimple.handle), ("inTexture0").buffer)
            glUseProgram(cast(GLuint, .shaderSimple.handle))
            glUniform1i(text0, 0)
        }

        scope
        {
            expect .createShader(ref .shaderAA, aa, PixelShaderAA, baseSource)
            let text0 = glGetUniformLocation(cast(GLuint, .shaderAA.handle), ("inTexture0").buffer)
            let text1 = glGetUniformLocation(cast(GLuint, .shaderAA.handle), ("inTexture1").buffer)
            glUseProgram(cast(GLuint, .shaderAA.handle))
            glUniform1i(text0, 0)
            glUniform1i(text1, 1)
        }

        scope
        {
            // The picture arrives as planes on units 0, 3, 4 and 6, and the shader converts
            // while it samples: that is what lets a decoder skip the conversion entirely.
            expect .createShader(ref .shaderYuv, simple, PixelShaderYuv, baseSource)
            let text0   = glGetUniformLocation(cast(GLuint, .shaderYuv.handle), ("inTexture0").buffer)
            let chromaB = glGetUniformLocation(cast(GLuint, .shaderYuv.handle), ("inChromaB").buffer)
            let chromaR = glGetUniformLocation(cast(GLuint, .shaderYuv.handle), ("inChromaR").buffer)
            let opacity = glGetUniformLocation(cast(GLuint, .shaderYuv.handle), ("inOpacity").buffer)
            .shaderYuv.lumaRed = cast(ShaderParamHandle, glGetUniformLocation(cast(GLuint, .shaderYuv.handle), ("yuvLumaRed").buffer))
            .shaderYuv.green   = cast(ShaderParamHandle, glGetUniformLocation(cast(GLuint, .shaderYuv.handle), ("yuvGreen").buffer))
            glUseProgram(cast(GLuint, .shaderYuv.handle))
            glUniform1i(text0, 0)
            glUniform1i(chromaB, 3)
            glUniform1i(chromaR, 4)
            glUniform1i(opacity, 6)
        }

        scope
        {
            expect .createShader(ref .shaderHdr, hdr, PixelShaderHdr, baseSource)
            let handle = cast(GLuint, .shaderHdr.handle)
            glUseProgram(handle)
            glUniform1i(glGetUniformLocation(handle, ("inLuma").buffer), 0)
            glUniform1i(glGetUniformLocation(handle, ("inChromaB").buffer), 1)
            glUniform1i(glGetUniformLocation(handle, ("inChromaR").buffer), 2)
            glUniform1i(glGetUniformLocation(handle, ("inOpacity").buffer), 3)
            .shaderHdr.levels       = glGetUniformLocation(handle, ("levels").buffer)
            .shaderHdr.opacityScale = glGetUniformLocation(handle, ("opacityScale").buffer)
            .shaderHdr.halved       = glGetUniformLocation(handle, ("halved").buffer)
            .shaderHdr.toCoded      = glGetUniformLocation(handle, ("toCoded").buffer)
            .shaderHdr.toSrgb       = glGetUniformLocation(handle, ("toSrgb").buffer)
            .shaderHdr.luminance    = glGetUniformLocation(handle, ("luminance").buffer)
            .shaderHdr.systemGamma  = glGetUniformLocation(handle, ("systemGamma").buffer)
        }

        scope
        {
            expect .createShader(ref .shaderFont, font, PixelShaderFont, baseSource)
            let text0 = glGetUniformLocation(cast(GLuint, .shaderFont.handle), ("inTexture0").buffer)
            let text1 = glGetUniformLocation(cast(GLuint, .shaderFont.handle), ("inTexture1").buffer)
            let gamma = glGetUniformLocation(cast(GLuint, .shaderFont.handle), ("fontGamma").buffer)
            glUseProgram(cast(GLuint, .shaderFont.handle))
            glUniform1i(text0, 0)
            glUniform1i(text1, 1)
            glUniform1f(gamma, FontGamma)
        }

        scope
        {
            expect .createShader(ref .shaderFontMsdf, font, PixelShaderFontMsdf, baseSource)
            let text0 = glGetUniformLocation(cast(GLuint, .shaderFontMsdf.handle), ("inTexture0").buffer)
            let text1 = glGetUniformLocation(cast(GLuint, .shaderFontMsdf.handle), ("inTexture1").buffer)
            let gamma = glGetUniformLocation(cast(GLuint, .shaderFontMsdf.handle), ("fontGamma").buffer)
            let range = glGetUniformLocation(cast(GLuint, .shaderFontMsdf.handle), ("msdfRange").buffer)
            glUseProgram(cast(GLuint, .shaderFontMsdf.handle))
            glUniform1i(text0, 0)
            glUniform1i(text1, 1)
            glUniform1f(gamma, FontGamma)
            glUniform1f(range, MsdfRange)

            let h = cast(GLuint, .shaderFontMsdf.handle)
            .shaderFontMsdf.fxEnabled      = cast(ShaderParamHandle, glGetUniformLocation(h, ("fxEnabled").buffer))
            .shaderFontMsdf.fxFaceDilate   = cast(ShaderParamHandle, glGetUniformLocation(h, ("fxFaceDilate").buffer))
            .shaderFontMsdf.fxFaceSoftness = cast(ShaderParamHandle, glGetUniformLocation(h, ("fxFaceSoftness").buffer))
            .shaderFontMsdf.fxOutlineWidth = cast(ShaderParamHandle, glGetUniformLocation(h, ("fxOutlineWidth").buffer))
            .shaderFontMsdf.fxOutlineColor = cast(ShaderParamHandle, glGetUniformLocation(h, ("fxOutlineColor").buffer))
            .shaderFontMsdf.fxGlowColor    = cast(ShaderParamHandle, glGetUniformLocation(h, ("fxGlowColor").buffer))
            .shaderFontMsdf.fxGlowOffset   = cast(ShaderParamHandle, glGetUniformLocation(h, ("fxGlowOffset").buffer))
            .shaderFontMsdf.fxGlowInner    = cast(ShaderParamHandle, glGetUniformLocation(h, ("fxGlowInner").buffer))
            .shaderFontMsdf.fxGlowOuter    = cast(ShaderParamHandle, glGetUniformLocation(h, ("fxGlowOuter").buffer))
            .shaderFontMsdf.fxGlowPower    = cast(ShaderParamHandle, glGetUniformLocation(h, ("fxGlowPower").buffer))
            .shaderFontMsdf.fxBevel        = cast(ShaderParamHandle, glGetUniformLocation(h, ("fxBevel").buffer))
        }

        scope
        {
            expect .createShader(ref .shaderBlur, simple, PixelShaderBlur, baseSource)
            let text0 = glGetUniformLocation(cast(GLuint, .shaderBlur.handle), ("inTexture0").buffer)
            glUseProgram(cast(GLuint, .shaderBlur.handle))
            glUniform1i(text0, 0)
            .shaderBlur.axis   = cast(ShaderParamHandle, glGetUniformLocation(cast(GLuint, .shaderBlur.handle), ("axis").buffer))
            .shaderBlur.radius = cast(ShaderParamHandle, glGetUniformLocation(cast(GLuint, .shaderBlur.handle), ("radius").buffer))
        }

        scope
        {
            expect .createShader(ref .shaderResolve, simple, PixelShaderResolve, baseSource)
            let text0 = glGetUniformLocation(cast(GLuint, .shaderResolve.handle), ("inTexture0").buffer)
            glUseProgram(cast(GLuint, .shaderResolve.handle))
            glUniform1i(text0, 0)
            .shaderResolve.factor = cast(ShaderParamHandle, glGetUniformLocation(cast(GLuint, .shaderResolve.handle), ("factor").buffer))
        }

        scope
        {
            expect .createShader(ref .shaderBackdrop, simple, PixelShaderBackdrop, baseSource)
            let handle = cast(GLuint, .shaderBackdrop.handle)
            glUseProgram(handle)
            glUniform1i(glGetUniformLocation(handle, ("inTexture0").buffer), 0)
            .shaderBackdrop.mode       = cast(ShaderParamHandle, glGetUniformLocation(handle, ("mode").buffer))
            .shaderBackdrop.radius     = cast(ShaderParamHandle, glGetUniformLocation(handle, ("radius").buffer))
            .shaderBackdrop.saturation = cast(ShaderParamHandle, glGetUniformLocation(handle, ("saturation").buffer))
            .shaderBackdrop.tint       = cast(ShaderParamHandle, glGetUniformLocation(handle, ("tint").buffer))
            .shaderBackdrop.sourceSize = cast(ShaderParamHandle, glGetUniformLocation(handle, ("sourceSize").buffer))
        }
    }

    func generateTexture(datas: [..] const u8, w, h: s32)->GLuint
    {
        Swag.assert(datas.count <= 8 * 8)
        var previousTexture, previousBuffer, previousAlignment, previousRowLength, previousSkipRows, previousSkipPixels: GLint
        glGetIntegerv(GL_TEXTURE_BINDING_2D, ref previousTexture)
        glGetIntegerv(GL_PIXEL_UNPACK_BUFFER_BINDING, ref previousBuffer)
        glGetIntegerv(GL_UNPACK_ALIGNMENT, ref previousAlignment)
        glGetIntegerv(GL_UNPACK_ROW_LENGTH, ref previousRowLength)
        glGetIntegerv(GL_UNPACK_SKIP_ROWS, ref previousSkipRows)
        glGetIntegerv(GL_UNPACK_SKIP_PIXELS, ref previousSkipPixels)
        defer
        {
            glBindTexture(GL_TEXTURE_2D, cast(GLuint, previousTexture))
            glBindBuffer(GL_PIXEL_UNPACK_BUFFER, cast(GLuint, previousBuffer))
            glPixelStorei(GL_UNPACK_ALIGNMENT, previousAlignment)
            glPixelStorei(GL_UNPACK_ROW_LENGTH, previousRowLength)
            glPixelStorei(GL_UNPACK_SKIP_ROWS, previousSkipRows)
            glPixelStorei(GL_UNPACK_SKIP_PIXELS, previousSkipPixels)
        }

        // A pattern is authored from its top row down, and a texture is stored from its bottom
        // row up like every image this renderer uploads: hand the rows over in that order, or a
        // forward diagonal is drawn backward.
        var arr: [64] u32
        for y in h
        {
            for x in w
            {
                arr[cast(u64, ((h - y - 1) * w + x))] = datas[cast(u64, (y * w + x))] ? 0xFFFFFFFF : 0
            }
        }

        var result: GLuint
        glGenTextures(1, ref result)
        let nameError = glGetError()
        if not result or nameError != GL_NO_ERROR
        {
            Swag.panic("OpenGL cannot allocate a built-in texture", #curlocation)
        }

        glBindTexture(GL_TEXTURE_2D, result)
        glBindBuffer(GL_PIXEL_UNPACK_BUFFER, 0)
        glPixelStorei(GL_UNPACK_ALIGNMENT, 1)
        glPixelStorei(GL_UNPACK_ROW_LENGTH, 0)
        glPixelStorei(GL_UNPACK_SKIP_ROWS, 0)
        glPixelStorei(GL_UNPACK_SKIP_PIXELS, 0)
        glTexImage2D(GL_TEXTURE_2D, 0, GL_RGBA, w, h, 0, GL_RGBA, GL_UNSIGNED_BYTE, ref arr[0])
        if glGetError() != GL_NO_ERROR
        {
            Swag.panic("OpenGL cannot initialize a built-in texture", #curlocation)
        }

        return result
    }

    func ortho(b, t, l, r, n, f: f32)->Matrix4x4
    {
        var result: #returntype
        result.m[0, 0] = 2 / (r - l)
        result.m[0, 1] = 0
        result.m[0, 2] = 0
        result.m[0, 3] = 0

        result.m[1, 0] = 0
        result.m[1, 1] = 2 / (t - b)
        result.m[1, 2] = 0
        result.m[1, 3] = 0

        result.m[2, 0] = 0
        result.m[2, 1] = 0
        result.m[2, 2] = -2 / (f - n)
        result.m[2, 3] = 0

        result.m[3, 0] = -(r + l) / (r - l)
        result.m[3, 1] = -(t + b) / (t - b)
        result.m[3, 2] = -(f + n) / (f - n)
        result.m[3, 3] = 1
        return result
    }

    mtd buildModelMatrix(modelTransform: Transform2)
    {
        var tr = .worldTransform
        tr.multiply(modelTransform)

        // The painter stream is recorded in logical units; the content scale maps
        // them to device pixels. Applied last, it scales positions and translations
        // alike, so widget code never sees physical coordinates.
        if .contentScale != 1
        {
            tr.multiply(Transform2.createScale(.contentScale, .contentScale, 0, 0))
        }

        // Vertices reach the screen through this, so a bound recorded in vertex space becomes a
        // device rectangle through the same transform.
        .deviceTransform = tr

        // Received matrix is in row major order, so transpose it

        // x
        .modelMatrix.m[0, 0] = tr.m11
        .modelMatrix.m[0, 1] = tr.m12

        // y
        .modelMatrix.m[1, 0] = tr.m21
        .modelMatrix.m[1, 1] = tr.m22

        // z
        .modelMatrix.m[2, 2] = 1

        // translation
        .modelMatrix.m[3, 0] = tr.m31
        .modelMatrix.m[3, 1] = tr.m32
    }

    mtd setBlendingMode(bm: BlendingMode)
    {
        .blendingMode = bm
        if bm.usesAdvancedBlending() and .requiresAdvancedBlendBarrier()
        {
            .advancedBarrierActive = true
        }

        // The fragment shader must know when a zero-alpha fragment is meaningful: its
        // zero-coverage discard is an optimization under alpha compositing and a bug under
        // 'Copy', where a transparent source is the erase operation. The uniform lives per
        // program, so it is refreshed here and on every program switch, never only when a
        // texture brush happens to be bound.
        if .curShader
        {
            glUniform1i(cast(GLint, .curShader.copyMode), cast(GLint, (bm == .Copy)))
            glUniform1i(cast(GLint, .curShader.premultiplyBlendSource), cast(GLint, (.usesKhrAdvancedBlending() and bm.usesAdvancedBlending())))
        }

        // Uniforms belong to the active program and must be refreshed even when the GL blend
        // state is unchanged. The caller can mutate the public context between submissions, and
        // internal passes temporarily install their own blend state, so this cache is only
        // trusted while the renderer has exclusive control of the stream.
        if .blendStateValid and .blendStateMode == bm
        {
            return
        }

        switch #complete bm
        {
        case .Copy:
            glDisable(GL_BLEND)

        case .Alpha:

            // The alpha channel composites with its own factors. Running it through the colour
            // rule scales the source alpha by itself, so coverage accumulates as the square of
            // what was asked for and a stack of faint layers reaches almost no opacity at all:
            // a soft gradient built from many rings comes out as nothing. Only the destination
            // is weighted for alpha, which is the "over" operator this mode names.
            glEnable(GL_BLEND)
            glBlendFuncSeparate(GL_SRC_ALPHA, GL_ONE_MINUS_SRC_ALPHA, GL_ONE, GL_ONE_MINUS_SRC_ALPHA)
            glBlendEquation(GL_FUNC_ADD)

        case .Add:
            glEnable(GL_BLEND)
            glBlendFunc(GL_ONE, GL_ONE)
            glBlendEquation(GL_FUNC_ADD)

        case .Sub:
            glEnable(GL_BLEND)
            glBlendFunc(GL_ONE, GL_ONE)
            glBlendEquation(GL_FUNC_SUBTRACT)

        case .SubDst:
            glEnable(GL_BLEND)
            glBlendFunc(GL_ONE, GL_ONE)
            glBlendEquation(GL_FUNC_REVERSE_SUBTRACT)

        case .Min:
            glEnable(GL_BLEND)
            glBlendFunc(GL_ONE, GL_ONE)
            glBlendEquation(GL_MIN)

        case .Max:
            glEnable(GL_BLEND)
            glBlendFunc(GL_ONE, GL_ONE)
            glBlendEquation(GL_MAX)

        case .DstIn:
            glEnable(GL_BLEND)
            glBlendFuncSeparate(GL_ZERO, GL_SRC_ALPHA, GL_ZERO, GL_SRC_ALPHA)
            glBlendEquation(GL_FUNC_ADD)

        case .Premultiplied:
            glEnable(GL_BLEND)
            glBlendFuncSeparate(GL_ONE, GL_ONE_MINUS_SRC_ALPHA, GL_ONE, GL_ONE_MINUS_SRC_ALPHA)
            glBlendEquation(GL_FUNC_ADD)

        case .Multiply, .Screen, .Overlay, .Darken, .Lighten, .ColorDodge, .ColorBurn, .HardLight,
             .SoftLight, .Difference, .Exclusion, .Hue, .Saturation, .Color, .Luminosity:
            Swag.assert(.advancedBlending != AdvancedBlendingNone, "OpenGL renderer does not support advanced blending modes on this context")
            if .advancedBlending == AdvancedBlendingNone
            {
                glEnable(GL_BLEND)
                glBlendFuncSeparate(GL_SRC_ALPHA, GL_ONE_MINUS_SRC_ALPHA, GL_ONE, GL_ONE_MINUS_SRC_ALPHA)
                glBlendEquation(GL_FUNC_ADD)
                .blendStateMode  = bm
                .blendStateValid = true
                return
            }

            glEnable(GL_BLEND)
            glBlendEquation(advancedBlendEquation(bm))
        }

        .blendStateMode  = bm
        .blendStateValid = true
    }

    mtd setColorMask(mask: ColorMask)
    {
        .colorMask = mask
        glColorMask(mask.r ? GL_TRUE : GL_FALSE,
                    mask.g ? GL_TRUE : GL_FALSE,
                    mask.b ? GL_TRUE : GL_FALSE,
                    mask.a ? GL_TRUE : GL_FALSE)
    }
}

impl RenderOgl
{
    // Selects GPU rendering without a visible native window.
    //
    // Call before creating any context. When enabled, [[Pixel.IRenderer.createContext]] accepts
    // a null drawable and owns an invisible platform context host. Frames are read through
    // render targets; `end` does not swap a desktop back buffer. Disabling restores the normal
    // window-backed contract. Context creation still fails when OpenGL is unavailable.
    mtd setOffscreen(enabled = true)
    {
        Swag.assert(.contextCount == 0, "offscreen mode can only change before creating renderer contexts")
        .offscreen = enabled
    }

    // Resets the scratch-clear counters, so a caller measures a frame rather than a session.
    mtd resetScratchCounters()
    {
        .scratchClearedPixels, .scratchFullPixels = 0
    }

    // Reports whether the current context provides advanced blend equations.
    //
    // Call this after [[Pixel.IRenderer.init]]. A `false` result means
    // [[Pixel.RenderCpu]] remains available for the artistic blend modes, while
    // this OpenGL context can use the traditional modes only.
    mtd const supportsAdvancedBlending()->bool => .advancedBlending != AdvancedBlendingNone

    // Rebuilds the renderer after the driver reset its graphics device, and reports whether it had to.
    //
    // A reset â€” a GPU timeout under heavy load, a driver update, an adapter removal â€” destroys
    // every resource of the context without making a single call fail: drawing then produces
    // nothing and every readback returns stale bytes, for good. Call this before recording a
    // frame. It answers `false` while the device is healthy, and always on a context that cannot
    // report a reset.
    //
    // After it answers `true`, every [[Pixel.Texture]] and [[Pixel.RenderTarget]] created before
    // reads as invalid. The renderer restores its own shaders, buffers and glyph atlases; owners
    // upload their textures again, and every drawable must be repainted completely. It fails when
    // no replacement context can be created: the renderer then draws nothing, and the next call
    // tries again.
    mtd recoverLostDevice()->bool fail
    {
        if .resetQuery == ResetQueryNone or .contexts.count == 0
        {
            return false
        }

        let first = .contexts[0]
        if not .deviceLost
        {
            try .native.makeCurrent(deref first)
            let status = .deviceResetStatus()
            if status == GL_NO_ERROR
            {
                return false
            }

            // Retire everything at once, so nothing of the lost device is drawn or released
            // while the replacement is not there yet.
            .deviceLost = true
            .generation = .generation.next()
            .forgetDeviceResources()
            .logDeviceReset(status)
        }

        if .exportGeneration.tag
        {
            fail RenderResourceError{"OpenGL shared offscreen context must be recreated after a reset"}
        }

        .nativeContext = try .native.replaceLostContext(.contexts.toSlice(), .nativeContext)
        .initImpl()
        .deviceLost   = false
        .deviceResets += 1
        return true
    }

    private mtd logDeviceReset(status: GLenum)
    {
        var name: string
        switch status
        {
        case GL_GUILTY_CONTEXT_RESET:   name = "GL_GUILTY_CONTEXT_RESET"
        case GL_INNOCENT_CONTEXT_RESET: name = "GL_INNOCENT_CONTEXT_RESET"
        case GL_UNKNOWN_CONTEXT_RESET:  name = "GL_UNKNOWN_CONTEXT_RESET"
        default: name = "unrecognized status"
        }

        let message = Format.toString("% % [%] OpenGL reset: % (0x%{X}), renderer: %\n",
                                      Time.DateTime.now().toString(),
                                      Path.fileName(Env.executablePath()),
                                      Env.Process.currentProcessId(),
                                      name,
                                      status,
                                      .rendererName)
        Debugger.log(message)

        let appData = Env.getSpecialDirectory(.UserAppData)
        if appData.isEmpty()
        {
            return
        }

        let directory = Path.combine(appData, "Swag")
        catch Directory.create(directory, recurse: true)
        {
            return
        }

        let path   = Path.combine(directory, "opengl-resets.log")
        var stream = catch File.open(path, .Append, .Write, .Read)
        {
            return
        }

        catch stream.writeAll(cast([..] const u8, message.toString()))
    }

    // Returns what the context reports about a device reset, `GL_NO_ERROR` when nothing happened.
    private mtd deviceResetStatus()->GLenum
    {
        switch .resetQuery
        {
        case ResetQueryCore: return glGetGraphicsResetStatus()
        case ResetQueryArb:  return glGetGraphicsResetStatusARB()
        }

        return GL_NO_ERROR
    }

    // Forgets every object of a lost context without handing it back.
    //
    // Their names died with the context, and the replacement may give the same names to new
    // objects: releasing one now would destroy someone else's resource.
    private mtd forgetDeviceResources()
    {
        // Glyph atlases keep their pixels, so each page is uploaded again, whole, on next use.
        for it in .fonts.glyphCaches
        {
            let cache = unwrap it
            for ref atlas in cache.atlases
            {
                atlas.texture.clear()
                atlas.markDirty(0, 0, atlas.width / atlas.bytesPerPixel, atlas.height)
            }

            cache.dirty = cache.atlases.count != 0
        }

        // Pooled targets are this renderer's own; bound ones belong to their callers.
        for rt in .stackReleasedRT
        {
            Memory.delete(rt)
        }

        .stackReleasedRT.clear()
        .stackRT.clear()
        .curRT = null

        .clipMasks.clear()
        .clipMaskIndex   = -1
        .clipMaskOn      = false
        .clipMaskWriting = false
        .stackClipMaskOn.clear()

        .chromaPlanes.clear()
        .hdrPlanes.clear()
        .hdrVertices = 0
        .externalImages.clear()
        .pendingExternalSignals.clear()
        .topDownTextures.clear()
        .gradientTextureCapacity = 0
        .gradientUploadValid     = false
        .curShader               = null
        .planarPrevShader        = null
        .boundProgramValid       = false
        .shaderUniformsValid     = false
        .advancedBarrierActive   = false
        .blendStateValid         = false
        .boundSampler0           = 0
        .boundSampler0Valid      = false
        .boundSampler1           = 0
        .boundSampler1Valid      = false
        for i in 6
        {
            .textureSamplers[i] = 0
        }
    }

    // Releases queued and currently bound render-target descriptors, and the glyph atlases.
    mtd opDrop()
    {
        Swag.assert(.contextCount == 0, "renderer contexts must be deleted before the renderer")
        .releaseFontTextures()

        for rt in .stackReleasedRT
        {
            Memory.delete(rt)
        }

        for rt in .stackRT
        {
            Memory.delete(rt)
        }

        Memory.delete(.curRT)
    }

    // The owner keeps the share group alive after the peer closes. Release the peer's
    // private resources explicitly, leaving transferred color textures with the owner.
    internal mtd releasePeerResources()
    {
        for target in .stackReleasedRT
        {
            .deleteRenderTargetImpl(unwrap target)
        }

        for handle, plane in .chromaPlanes
        {
            var planes = [cast(GLuint, handle), plane.chromaB, plane.chromaR, plane.alpha]
            glDeleteTextures(4, ref planes[0])
        }

        for handle, plane in .hdrPlanes
        {
            var planes = [cast(GLuint, handle), plane.luma, plane.chromaB, plane.chromaR, plane.alpha]
            glDeleteTextures(5, ref planes[0])
        }

        if .hdrVertices
        {
            glDeleteVertexArrays(1, ref .hdrVertices)
        }

        glDeleteBuffers(1, ref .vertexbuffer)
        var builtins = [.whiteTexture, .clearTexture, .gradientTexture]
        glDeleteTextures(3, ref builtins[0])
        glDeleteTextures(cast(s32, .hatchTextures.count), ref .hatchTextures[HatchStyle.Dot])
        glUseProgram(0)
        let programs = [.shaderSimple.handle, .shaderAA.handle, .shaderYuv.handle, .shaderHdr.handle, .shaderFont.handle,
                        .shaderFontMsdf.handle, .shaderBlur.handle, .shaderResolve.handle, .shaderBackdrop.handle]
        for program in programs where program != InvalidShaderHandle
        {
            glDeleteProgram(cast(GLuint, program))
        }
    }

    // Deletes the GPU textures of every glyph atlas of this renderer.
    //
    // The atlases themselves are plain CPU pixels and go away with the cache; only the texture
    // names belong to the graphics context and have to be handed back to it here.
    internal mtd releaseFontTextures()
    {
        for it in .fonts.glyphCaches
        {
            let cache = unwrap it
            for ref atlas in cache.atlases where atlas.texture.handle != InvalidTextureHandle
            {
                var id: GLuint = cast(GLuint, atlas.texture.handle)
                glDeleteTextures(1, ref id)
                atlas.texture.clear()
            }
        }
    }

    // Deletes immutable sampler states while the renderer's shared context is current.
    internal mtd releaseTextureSamplers()
    {
        .boundSampler0      = 0
        .boundSampler0Valid = false
        .boundSampler1      = 0
        .boundSampler1Valid = false
        if not .textureSamplers[0]
        {
            return
        }

        glDeleteSamplers(6, ref .textureSamplers[0])
        for i in 6
        {
            .textureSamplers[i] = 0
        }
    }

    private mtd createTextureSamplers()
    {
        .boundSampler0      = 0
        .boundSampler0Valid = false
        .boundSampler1      = 0
        .boundSampler1Valid = false
        if .textureSamplers[0]
        {
            return
        }

        // Immutable sampler states replace per-texture parameter mutation on every draw.
        // The first four indices are wrap mode * 2 + filter mode; the last two are bitmap/MSDF fonts.
        glGenSamplers(6, ref .textureSamplers[0])
        if not .textureSamplers[0] or
           not .textureSamplers[1] or
           not .textureSamplers[2] or
           not .textureSamplers[3] or
           not .textureSamplers[4] or
           not .textureSamplers[5] or
           glGetError() != GL_NO_ERROR
        {
            Swag.panic("OpenGL cannot allocate texture samplers", #curlocation)
        }

        for wrapMode in 2
        {
            for filterMode in 2
            {
                let sampler = .textureSamplers[wrapMode * 2 + filterMode]
                let wrap    = wrapMode == 0 ? GL_CLAMP_TO_EDGE : GL_REPEAT
                let filter  = filterMode == 0 ? GL_NEAREST : GL_LINEAR
                glBindSampler(0, sampler)
                glSamplerParameteri(sampler, GL_TEXTURE_WRAP_S, cast(GLint, wrap))
                glSamplerParameteri(sampler, GL_TEXTURE_WRAP_T, cast(GLint, wrap))
                glSamplerParameteri(sampler, GL_TEXTURE_MAG_FILTER, cast(GLint, filter))
                glSamplerParameteri(sampler, GL_TEXTURE_MIN_FILTER, cast(GLint, filter))
            }
        }

        let bitmapFontSampler = .textureSamplers[4]
        glSamplerParameteri(bitmapFontSampler, GL_TEXTURE_WRAP_S, cast(GLint, GL_CLAMP_TO_EDGE))
        glSamplerParameteri(bitmapFontSampler, GL_TEXTURE_WRAP_T, cast(GLint, GL_CLAMP_TO_EDGE))
        glSamplerParameteri(bitmapFontSampler, GL_TEXTURE_MAG_FILTER, cast(GLint, GL_NEAREST))
        glSamplerParameteri(bitmapFontSampler, GL_TEXTURE_MIN_FILTER, cast(GLint, GL_NEAREST))

        let msdfFontSampler = .textureSamplers[5]
        glSamplerParameteri(msdfFontSampler, GL_TEXTURE_WRAP_S, cast(GLint, GL_CLAMP_TO_EDGE))
        glSamplerParameteri(msdfFontSampler, GL_TEXTURE_WRAP_T, cast(GLint, GL_CLAMP_TO_EDGE))
        glSamplerParameteri(msdfFontSampler, GL_TEXTURE_MAG_FILTER, cast(GLint, GL_LINEAR))

        // font_msdf.frag reads level 0 with texelFetch and supersamples there.
        glSamplerParameteri(msdfFontSampler, GL_TEXTURE_MIN_FILTER, cast(GLint, GL_LINEAR))

        glBindSampler(0, 0)
        .boundSampler0      = 0
        .boundSampler0Valid = false
        .boundSampler1      = 0
        .boundSampler1Valid = false

        if glGetError() != GL_NO_ERROR
        {
            Swag.panic("OpenGL cannot configure texture samplers", #curlocation)
        }
    }

    // Makes `rc` current and starts a frame.
    internal mtd beginImpl(rc: RenderContext)
        where .curRC.renderHandle keeps rc
    {
        .setCurrentContextImpl(rc)
    }

    // Finishes and presents the current frame.
    //
    // Do not force GPU completion here: a swap is ordered after the submitted drawing.
    // The native present can still block on driver backpressure or display synchronization;
    // callers presenting on the UI thread cannot process input during that wait.
    internal mtd endImpl()
    {
        let context = oglContext(.curRC)
        for texture in .pendingExternalSignals
        {
            let imported = .externalImages.tryFind(texture)
            if imported
            {
                let textures: [1] GLuint = [cast(GLuint, texture)]
                let layouts:  [1] GLenum = [GL_LAYOUT_GENERAL_EXT]
                glSignalSemaphoreEXT(imported.value.reusable, 0, null, 1, ref textures[0], ref layouts[0])
            }
        }

        .pendingExternalSignals.clear()
        .retireFrameScratch()

        if .exportGeneration.tag and not .deviceLost
        {
            // A peer can stay alive between requests. Its next submission uploads fresh
            // vertices, so it only needs to keep the buffer name and vertex layout.
            glBindBuffer(GL_ARRAY_BUFFER, .vertexbuffer)
            glBufferData(GL_ARRAY_BUFFER, 0, null, GL_STREAM_DRAW)
        }

        // A window swap submits the drawing on this thread. Offscreen work needs its own flush.
        if not context.hWnd or context.ownsWindow
        {
            glFlush()
        }

        .native.swapBuffers(deref context)
    }

    // Finishes the current frame while retaining the contents of the native front buffer.
    //
    // Use when recording into an offscreen target for a later presentation or when abandoning
    // a frame that could not be rendered. GPU commands remain ordered with later submissions.
    mtd finishFrameWithoutPresent()
    {
        .retireFrameScratch()
        glFlush()
    }

    #[Swag.Trusted("The renderer owns the targets that it deletes: they ended for their users when they came back to it")]
    private mtd retireFrameScratch()
    {
        // Keep hot scratch images, but retire those unused by this frame (for example,
        // the full-window backdrop targets after the lens closes).
        for index in reversed(.stackReleasedRT.count)
        {
            let target = unwrap .stackReleasedRT[index]
            if not target.poolUsed
            {
                .stackReleasedRT.removeAt(index)
                .deleteRenderTargetImpl(target)
                Memory.delete(target)
            }
            else
            {
                target.poolUsed = false
            }
        }
    }

    // Copies the visible top-left rectangle of a render target into the window back buffer.
    //
    // Call after unbinding the target, with its window context current. The target may be
    // larger than the drawable. Returns false when the rectangle is invalid or OpenGL
    // rejects the copy. Call [[Pixel.IRenderer.end]] to present the copied frame.
    mtd blitRenderTargetToWindow(target: *const RenderTarget, width, height: s32)->bool fail
    {
        let context = oglContext(.curRC)
        if not context.hWnd or
           context.ownsWindow or
           not target.colorBuffer.isValid() or
           width <= 0 or
           height <= 0 or
           width > target.colorBuffer.width or
           height > target.colorBuffer.height
        {
            return false
        }

        try .native.resizeWindowBackBuffer(context, width, height)

        var previousRead, previousDraw: GLint
        glGetIntegerv(GL_READ_FRAMEBUFFER_BINDING, ref previousRead)
        glGetIntegerv(GL_DRAW_FRAMEBUFFER_BINDING, ref previousDraw)
        let scissorEnabled = glIsEnabled(GL_SCISSOR_TEST) != 0
        defer
        {
            glBindFramebuffer(GL_READ_FRAMEBUFFER, cast(GLuint, previousRead))
            glBindFramebuffer(GL_DRAW_FRAMEBUFFER, cast(GLuint, previousDraw))
            if scissorEnabled
            {
                glEnable(GL_SCISSOR_TEST)
            }
        }

        glDisable(GL_SCISSOR_TEST)
        glBindFramebuffer(GL_READ_FRAMEBUFFER, cast(GLuint, target.handle))
        glReadBuffer(GL_COLOR_ATTACHMENT0)
        glBindFramebuffer(GL_DRAW_FRAMEBUFFER, 0)
        glBlitFramebuffer(0, target.colorBuffer.height - height, width, target.colorBuffer.height, 0, 0, width, height, GL_COLOR_BUFFER_BIT, GL_NEAREST)
        return glGetError() == GL_NO_ERROR
    }

    // Makes `rc` the current rendering context.
    internal mtd setCurrentContextImpl(rc: RenderContext)
        where .curRC.renderHandle keeps rc
    {
        // Selecting a drawable makes it the target everything reports and draws against
        // until something binds another one, and starts it from the identity transform.
        // This is what the CPU backend has always done, and starting a frame is nothing
        // more: a submission recorded before the first frame would otherwise find a
        // zero-sized target and a zero transform, and draw nothing at all.
        .curRC = rc
        .native.setCurrentContext(deref oglContext(rc))
        .boundSampler0       = 0
        .boundSampler0Valid  = false
        .boundSampler1       = 0
        .boundSampler1Valid  = false
        .boundProgramValid   = false
        .shaderUniformsValid = false
        .resetTransformImpl()
    }

    // Clears the current render buffers.
    internal mtd clearImpl()
    {
        glClearStencil(0)
        glColorMask(GL_TRUE, GL_TRUE, GL_TRUE, GL_TRUE)
        glClearColor(0, 0, 0, 0)
        .prepareFramebufferTouch()
        glClear(GL_COLOR_BUFFER_BIT | GL_STENCIL_BUFFER_BIT)
    }

    // Returns the active render-target size in pixels.
    internal mtd targetSizeImpl()->{ width, height: s32 }
    {
        if .curRT
        {
            return {width: .curRT.colorBuffer.width, height: .curRT.colorBuffer.height}
        }

        return {width: .curRC.width, height: .curRC.height}
    }

    // Restricts following writes to a surface-space rectangle.
    internal mtd setScissorRectImpl(rect: Math.Rectangle)
    {
        .applyScissor(rect)
    }

    // Disables the surface-space scissor rectangle.
    internal mtd resetScissorRectImpl()
    {
        .clearScissor()
    }

    // Restricts drawing to `rect`, in device pixels from the top left of the bound target.
    //
    // Every scissor change goes through here so the mirror the overlap-safe path narrows from
    // says what OpenGL is actually clipping to.
    private mtd applyScissor(rect: Math.Rectangle, alreadyEnabled = false)
    {
        // Empty rectangles clip every pixel. OpenGL rejects negative extents instead of treating
        // them as empty, leaving an error for an unrelated operation in the next submission.
        let scissor = rect.width <= 0 or rect.height <= 0 ? Math.Rectangle{} : rect
        .scissorBox = scissor
        .scissorOn  = true
        let {width: _, height: h} = .targetSizeImpl()
        if not alreadyEnabled
        {
            glEnable(GL_SCISSOR_TEST)
        }

        glScissor(cast(GLint, scissor.x),
                  cast(GLint, (cast(f32, h) - scissor.y - scissor.height)),
                  cast(GLint, scissor.width),
                  cast(GLint, scissor.height))
    }

    // Lets drawing reach the whole bound target again.
    private mtd clearScissor()
    {
        .scissorOn = false
        glDisable(GL_SCISSOR_TEST)
    }

    // Returns the whole bound target, in device pixels from its top left.
    private mtd targetRect()->Math.Rectangle
    {
        let {width: w, height: h} = .targetSizeImpl()
        return Math.Rectangle{0, 0, cast(f32, w), cast(f32, h)}
    }

    private mtd markClipMaskDirty(bounds: Math.Rectangle)
    {
        let mask = ref .clipMasks[cast(u64, .clipMaskIndex)]
        if not bounds.isEmpty()
        {
            mask.dirty = mask.dirty.isEmpty() ? bounds : Math.Rectangle.combined(mask.dirty, bounds)
        }
    }

    // The paint shader maps the recorded positions without displacing them. Other shaders
    // can move vertices, so only the device scissor bounds those writes.
    private mtd clipMaskDrawBounds(batch: *const TriangleBatch, clip: Math.Rectangle)->Math.Rectangle
    {
        if .curShader != ref .shaderAA
        {
            return clip
        }

        let min = batch.bbMin
        let max = batch.bbMax
        let tr  = .deviceTransform
        const CoordinateLimit = 65_536.0_f32
        let limit = CoordinateLimit / Math.max(1, Math.max(Math.abs(tr.m11) + Math.abs(tr.m21), Math.abs(tr.m12) + Math.abs(tr.m22)))
        if not (min.x >= -limit and
                min.y >= -limit and
                max.x <= limit and
                max.y <= limit and
                min.x <= max.x and
                min.y <= max.y and
                Math.abs(tr.tx) <= CoordinateLimit and
                Math.abs(tr.ty) <= CoordinateLimit)
        {
            return clip
        }

        let box = tr.transformBounds({min.x, min.y, max.x - min.x, max.y - min.y})

        // Leave room for the GPU's projection and edge rounding.
        let x = Math.floor(box.x) - 1
        let y = Math.floor(box.y) - 1
        return Math.Rectangle.intersect(clip, {x, y, Math.ceil(box.right()) + 1 - x, Math.ceil(box.bottom()) + 1 - y})
    }

    // Sets the destination alpha to one where a batch bounded by `bbMin`/`bbMax` can reach.
    //
    // The clear is confined to the batch the way the overlap-safe scratch clear is, so a page of
    // blended marks costs their own area rather than the whole clip once per mark.
    private mtd makeBackdropOpaque(bbMin, bbMax: Math.Vector2)
    {
        .zeroStrokeAlpha = {}
        let savedOn  = .scissorOn
        let savedBox = .scissorBox
        let narrowed = .narrowScissorToBatch(bbMin, bbMax)

        .prepareFramebufferTouch()
        glColorMask(GL_FALSE, GL_FALSE, GL_FALSE, GL_TRUE)
        glClearColor(0, 0, 0, 1)
        glClear(GL_COLOR_BUFFER_BIT)
        .setColorMask(.colorMask)

        if narrowed
        {
            if savedOn
            {
                .applyScissor(savedBox, alreadyEnabled: true)
            }
            else
            {
                .clearScissor()
            }
        }
    }

    // Adds one overlap-safe batch to the scratch-clear counters.
    private mtd countScratchClear(bounded: Math.Rectangle, unbounded: Math.Rectangle)
    {
        .scratchClearedPixels += cast(u64, Math.max(bounded.width * bounded.height, 0.0_f32))
        .scratchFullPixels    += cast(u64, Math.max(unbounded.width * unbounded.height, 0.0_f32))
    }

    // Narrows the scissor to what a batch bounded by `bbMin`/`bbMax` in vertex space can reach.
    //
    // Reports whether it changed anything, so a caller that has to put the previous scissor back
    // knows whether it must. A batch whose bounds are empty â€” one that recorded no vertex â€” or
    // that reaches outside the target on every side is left alone: there is nothing to gain, and
    // an inverted rectangle would clip away geometry that must still be drawn.
    private mtd narrowScissorToBatch(bbMin, bbMax: Math.Vector2)->bool
    {
        if bbMin.x > bbMax.x or bbMin.y > bbMax.y
        {
            return false
        }

        var box = .deviceTransform.transformBounds(Math.Rectangle{bbMin.x, bbMin.y, bbMax.x - bbMin.x, bbMax.y - bbMin.y})

        // Grow to whole pixels, which is a superset of the pixels the batch can shade: a fragment
        // is lit from its centre, and every centre inside the bound falls in this range. It is the
        // rounding [[Pixel.RenderCpu.triangleRangeBounds]] uses, so both backends narrow to the
        // same region and leave the same alpha behind.
        let x0 = Math.floor(box.x)
        let y0 = Math.floor(box.y)
        let x1 = Math.ceil(box.right())
        let y1 = Math.ceil(box.bottom())

        let {width: w, height: h} = .targetSizeImpl()
        var clip = Math.Rectangle{0, 0, cast(f32, w), cast(f32, h)}
        if .scissorOn
        {
            clip = .scissorBox
        }

        let nx0 = Math.max(x0, clip.x)
        let ny0 = Math.max(y0, clip.y)
        let nx1 = Math.min(x1, clip.right())
        let ny1 = Math.min(y1, clip.bottom())

        // Nothing of the batch survives the clip: keep the scissor as it is and let the two draw
        // passes produce no fragment, rather than installing an empty rectangle the clear would
        // read as the whole target on a backend that normalizes it.
        if nx1 <= nx0 or ny1 <= ny0
        {
            return false
        }

        // Already at least as tight as what the bounds give: changing it would only cost two
        // calls per batch.
        if nx0 <= clip.x and ny0 <= clip.y and nx1 >= clip.right() and ny1 >= clip.bottom()
        {
            return false
        }

        .applyScissor(Math.Rectangle{nx0, ny0, nx1 - nx0, ny1 - ny0}, alreadyEnabled: .scissorOn)
        return true
    }

    // Initializes OpenGL extensions, built-in shaders, buffers, and hatch textures.
    //
    // Call this once after a native context is current.
    internal mtd initImpl()
    {
        .boundSampler0           = 0
        .boundSampler0Valid      = false
        .boundSampler1           = 0
        .boundSampler1Valid      = false
        .gradientTextureCapacity = 0
        .gradientUploadValid     = false
        glInitExtensions()
        .applyPresentPolicy()
        .createTextureSamplers()

        let renderer = glGetString(GL_RENDERER)
        .rendererName = renderer ? cast(string, cast(const cstring, renderer)) : "unavailable"

        // Only a context created to report resets is asked about them, and only through an entry
        // point it publishes: the extension wrappers end the process on a missing one.
        .resetQuery = ResetQueryNone
        if .native.notifiesReset
        {
            var major, minor: GLint
            glGetIntegerv(GL_MAJOR_VERSION, ref major)
            glGetIntegerv(GL_MINOR_VERSION, ref minor)
            if major > 4 or (major == 4 and minor >= 5)
            {
                .resetQuery = ResetQueryCore
            }
            else if hasExtension("GL_ARB_robustness")
            {
                .resetQuery = ResetQueryArb
            }
        }

        if hasExtension("GL_KHR_blend_equation_advanced_coherent")
        {
            .advancedBlending = AdvancedBlendingKhrCoherent
        }
        else if hasExtension("GL_NV_blend_equation_advanced_coherent")
        {
            .advancedBlending = AdvancedBlendingNvCoherent
            glBlendParameteriNV(GL_BLEND_PREMULTIPLIED_SRC_NV, cast(GLint, GL_FALSE))
        }
        else if hasExtension("GL_KHR_blend_equation_advanced")
        {
            .advancedBlending = AdvancedBlendingKhrBarrier
        }
        else if hasExtension("GL_NV_blend_equation_advanced")
        {
            .advancedBlending = AdvancedBlendingNvBarrier
            glBlendParameteriNV(GL_BLEND_PREMULTIPLIED_SRC_NV, cast(GLint, GL_FALSE))
        }

        .createShaders()

        glGenBuffers(1, ref .vertexbuffer)
        let vertexBufferError = glGetError()
        if not .vertexbuffer or vertexBufferError != GL_NO_ERROR
        {
            Swag.panic("OpenGL cannot allocate the vertex buffer", #curlocation)
        }

        glBindBuffer(GL_ARRAY_BUFFER, .vertexbuffer)

        // Vertex buffer layout
        var offset: maybe [*] const u8 = null
        glVertexAttribPointer(0, 2, GL_FLOAT, GL_FALSE, #sizeof(VertexLayout), offset)
        offset += #sizeof(Vector2)
        glVertexAttribPointer(1, 2, GL_FLOAT, GL_FALSE, #sizeof(VertexLayout), offset)
        offset += #sizeof(Vector2)
        glVertexAttribPointer(2, 4, GL_UNSIGNED_BYTE, GL_TRUE, #sizeof(VertexLayout), offset)
        offset += #sizeof(u32)

        // antialiasing coverage
        glVertexAttribPointer(3, 1, GL_FLOAT, GL_FALSE, #sizeof(VertexLayout), offset)

        // The shared context keeps this vertex layout active across painter submissions.
        for i in 4
        {
            glEnableVertexAttribArray(cast(GLuint, i))
        }

        // Generate predefined textures
        .whiteTexture = generateTexture([1], 1, 1)
        .clearTexture = generateTexture([0], 1, 1)
        glGenTextures(1, ref .gradientTexture)
        let gradientNameError = glGetError()
        if not .gradientTexture or gradientNameError != GL_NO_ERROR
        {
            Swag.panic("OpenGL cannot allocate the gradient texture", #curlocation)
        }

        .setActiveTexture(GL_TEXTURE2)
        glBindTexture(GL_TEXTURE_2D, .gradientTexture)
        glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MAG_FILTER, GL_NEAREST)
        glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MIN_FILTER, GL_NEAREST)
        glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_S, GL_CLAMP_TO_EDGE)
        glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_T, GL_CLAMP_TO_EDGE)
        .setActiveTexture(GL_TEXTURE0)
        using HatchStyle
        .hatchTextures[Dot]                   = generateTexture(Hatch.Dot, 8, 8)
        .hatchTextures[Horizontal]            = generateTexture(Hatch.Horizontal, 8, 8)
        .hatchTextures[HorizontalLight]       = generateTexture(Hatch.HorizontalLight, 8, 8)
        .hatchTextures[HorizontalNarrow]      = generateTexture(Hatch.HorizontalNarrow, 8, 8)
        .hatchTextures[Vertical]              = generateTexture(Hatch.Vertical, 8, 8)
        .hatchTextures[VerticalLight]         = generateTexture(Hatch.VerticalLight, 8, 8)
        .hatchTextures[VerticalNarrow]        = generateTexture(Hatch.VerticalNarrow, 8, 8)
        .hatchTextures[SolidDiamond]          = generateTexture(Hatch.SolidDiamond, 8, 8)
        .hatchTextures[OutlinedDiamond]       = generateTexture(Hatch.OutlinedDiamond, 8, 8)
        .hatchTextures[HorizontalDark]        = generateTexture(Hatch.HorizontalDark, 8, 8)
        .hatchTextures[VerticalDark]          = generateTexture(Hatch.VerticalDark, 8, 8)
        .hatchTextures[Grid]                  = generateTexture(Hatch.Grid, 8, 8)
        .hatchTextures[GridLarge]             = generateTexture(Hatch.GridLarge, 8, 8)
        .hatchTextures[GridDotted]            = generateTexture(Hatch.GridDotted, 8, 8)
        .hatchTextures[Cross]                 = generateTexture(Hatch.Cross, 8, 8)
        .hatchTextures[CrossLarge]            = generateTexture(Hatch.CrossLarge, 8, 8)
        .hatchTextures[Percent5]              = generateTexture(Hatch.Percent5, 8, 8)
        .hatchTextures[Percent10]             = generateTexture(Hatch.Percent10, 8, 8)
        .hatchTextures[Percent20]             = generateTexture(Hatch.Percent20, 8, 8)
        .hatchTextures[Percent25]             = generateTexture(Hatch.Percent25, 8, 8)
        .hatchTextures[Percent30]             = generateTexture(Hatch.Percent30, 8, 8)
        .hatchTextures[Percent40]             = generateTexture(Hatch.Percent40, 8, 8)
        .hatchTextures[Percent50]             = generateTexture(Hatch.Percent50, 8, 8)
        .hatchTextures[Percent60]             = generateTexture(Hatch.Percent60, 8, 8)
        .hatchTextures[Percent70]             = generateTexture(Hatch.Percent70, 8, 8)
        .hatchTextures[Percent75]             = generateTexture(Hatch.Percent75, 8, 8)
        .hatchTextures[Percent80]             = generateTexture(Hatch.Percent80, 8, 8)
        .hatchTextures[Percent90]             = generateTexture(Hatch.Percent90, 8, 8)
        .hatchTextures[CheckBoard]            = generateTexture(Hatch.CheckBoard, 8, 8)
        .hatchTextures[CheckBoardLarge]       = generateTexture(Hatch.CheckBoardLarge, 8, 8)
        .hatchTextures[Weave]                 = generateTexture(Hatch.Weave, 8, 8)
        .hatchTextures[DiagonalForward]       = generateTexture(Hatch.DiagonalForward, 8, 8)
        .hatchTextures[DiagonalForwardLight]  = generateTexture(Hatch.DiagonalForwardLight, 8, 8)
        .hatchTextures[DiagonalBackward]      = generateTexture(Hatch.DiagonalBackward, 8, 8)
        .hatchTextures[DiagonalBackwardLight] = generateTexture(Hatch.DiagonalBackwardLight, 8, 8)
        .hatchTextures[DiagonalCross]         = generateTexture(Hatch.DiagonalCross, 8, 8)
    }

    // Binds an off-screen target for following direct operations or painter submission.
    internal mtd bindRenderTargetImpl(rt: *RenderTarget, vp: maybe *Math.Rectangle = null)
        where .curRT keeps rt
        where ends .stackRT
    {
        Swag.assert(rt != null)
        if not rt.colorBuffer.isValid()
        {
            return
        }

        if .curRT
        {
            .stackRT.add(.curRT)
        }

        .curRT = rt
        .curRT.paintAlpha = false

        glBindFramebuffer(GL_FRAMEBUFFER, cast(GLuint, .curRT.handle))
        if vp
        {
            glViewport(cast(GLint, vp.x), cast(GLint, vp.y), cast(GLsizei, vp.width), cast(GLsizei, vp.height))
        }
        else
        {
            glViewport(0, 0, .curRT.colorBuffer.width, .curRT.colorBuffer.height)
        }
    }

    // Reads a rectangle of any render target back as an image.
    //
    // Unlike [[RenderOgl.unbindRenderTargetToImage]] this does not touch the target stack, so a
    // target filled by a painter command stream, which binds and unbinds it as it runs, can
    // still be read afterwards.
    internal mtd readRenderTargetImpl(rt: *const RenderTarget, x, y, w, h: s32)->Image
    {
        if not rt.colorBuffer.isValid()
        {
            return {}
        }

        var previousRead: GLint
        glGetIntegerv(GL_READ_FRAMEBUFFER_BINDING, ref previousRead)
        defer glBindFramebuffer(GL_READ_FRAMEBUFFER, cast(GLuint, previousRead))

        glBindFramebuffer(GL_READ_FRAMEBUFFER, cast(GLuint, rt.handle))
        glReadBuffer(GL_COLOR_ATTACHMENT0)
        return .readBoundTargetToImage(rt, x, y, w, h)
    }

    // Reads the active target into a new image, then restores the previous target.
    internal mtd unbindRenderTargetToImageImpl(x, y, w, h: s32)->Image
    {
        let curRT = unwrap .curRT

        // Name the framebuffer to read from rather than trusting whatever the command stream
        // left bound. A painter binds and unbinds targets as it runs, and reading the ambient
        // binding takes the DEFAULT framebuffer instead - a blank buffer, or a foreign window -
        // which is the whole-image mismatch the parity tests were retrying around.
        glBindFramebuffer(GL_READ_FRAMEBUFFER, cast(GLuint, curRT.handle))
        glReadBuffer(GL_COLOR_ATTACHMENT0)
        let result = .readBoundTargetToImage(curRT, x, y, w, h)
        .unbindRenderTargetImpl()
        return result
    }

    // Reads the selected framebuffer with a CPU destination regardless of ambient pack state.
    private mtd readBoundTargetToImage(rt: *const RenderTarget, x, y, w, h: s32)->Image
    {
        var result: #returntype = Image.create(w, h, .BGRA8)
        var buffer, alignment, rowLength, skipRows, skipPixels: GLint
        glGetIntegerv(GL_PIXEL_PACK_BUFFER_BINDING, ref buffer)
        glGetIntegerv(GL_PACK_ALIGNMENT, ref alignment)
        glGetIntegerv(GL_PACK_ROW_LENGTH, ref rowLength)
        glGetIntegerv(GL_PACK_SKIP_ROWS, ref skipRows)
        glGetIntegerv(GL_PACK_SKIP_PIXELS, ref skipPixels)
        defer
        {
            glBindBuffer(GL_PIXEL_PACK_BUFFER, cast(GLuint, buffer))
            glPixelStorei(GL_PACK_ALIGNMENT, alignment)
            glPixelStorei(GL_PACK_ROW_LENGTH, rowLength)
            glPixelStorei(GL_PACK_SKIP_ROWS, skipRows)
            glPixelStorei(GL_PACK_SKIP_PIXELS, skipPixels)
        }

        glBindBuffer(GL_PIXEL_PACK_BUFFER, 0)
        glPixelStorei(GL_PACK_ALIGNMENT, 4)
        glPixelStorei(GL_PACK_ROW_LENGTH, 0)
        glPixelStorei(GL_PACK_SKIP_ROWS, 0)
        glPixelStorei(GL_PACK_SKIP_PIXELS, 0)
        glReadPixels(x, rt.colorBuffer.height - h - y, w, h, GL_BGRA, GL_UNSIGNED_BYTE, cast([*] u8, result.pixels.storage()))
        if glGetError() != GL_NO_ERROR
        {
            return {}
        }

        return result
    }

    // Restores the previous render target, or the frame buffer.
    internal mtd unbindRenderTargetImpl()
    {
        if .stackRT.count
        {
            .curRT = .stackRT.popBack()
            let curRT = unwrap .curRT
            glBindFramebuffer(GL_FRAMEBUFFER, cast(GLuint, curRT.handle))
            glViewport(0, 0, curRT.colorBuffer.width, curRT.colorBuffer.height)
        }
        else
        {
            .curRT = null
            glBindFramebuffer(GL_FRAMEBUFFER, 0)
            glViewport(0, 0, .curRC.width, .curRC.height)
        }
    }

    // Creates an off-screen target owned by this renderer.
    internal mtd createRenderTargetImpl(w, h: s32)->RenderTarget
    {
        Swag.assert(w > 0 and h > 0)
        var previousRead, previousDraw: GLint
        var previousTexture, previousUnpackBuffer: GLint
        glGetIntegerv(GL_READ_FRAMEBUFFER_BINDING, ref previousRead)
        glGetIntegerv(GL_DRAW_FRAMEBUFFER_BINDING, ref previousDraw)
        glGetIntegerv(GL_TEXTURE_BINDING_2D, ref previousTexture)
        glGetIntegerv(GL_PIXEL_UNPACK_BUFFER_BINDING, ref previousUnpackBuffer)
        defer
        {
            glBindFramebuffer(GL_READ_FRAMEBUFFER, cast(GLuint, previousRead))
            glBindFramebuffer(GL_DRAW_FRAMEBUFFER, cast(GLuint, previousDraw))
            glBindTexture(GL_TEXTURE_2D, cast(GLuint, previousTexture))
            glBindBuffer(GL_PIXEL_UNPACK_BUFFER, cast(GLuint, previousUnpackBuffer))
        }

        var colorID: GLuint
        glGenTextures(1, ref colorID)
        let textureNameError = glGetError()
        if not colorID or textureNameError != GL_NO_ERROR
        {
            if colorID
            {
                glDeleteTextures(1, ref colorID)
            }

            return {}
        }

        glBindTexture(GL_TEXTURE_2D, colorID)
        glBindBuffer(GL_PIXEL_UNPACK_BUFFER, 0)
        glTexImage2D(GL_TEXTURE_2D, 0, GL_RGBA8, w, h, 0, GL_RGBA, GL_UNSIGNED_BYTE, null)
        if glGetError() != GL_NO_ERROR
        {
            glDeleteTextures(1, ref colorID)
            return {}
        }

        var fbo: GLuint
        glGenFramebuffers(1, ref fbo)
        let framebufferNameError = glGetError()
        if not fbo or framebufferNameError != GL_NO_ERROR
        {
            if fbo
            {
                glDeleteFramebuffers(1, ref fbo)
            }

            glDeleteTextures(1, ref colorID)
            return {}
        }

        glBindFramebuffer(GL_FRAMEBUFFER, fbo)
        glFramebufferTexture2D(GL_FRAMEBUFFER, GL_COLOR_ATTACHMENT0, GL_TEXTURE_2D, colorID, 0)
        let status = glCheckFramebufferStatus(GL_FRAMEBUFFER)
        let attachmentError = glGetError()
        if status != GL_FRAMEBUFFER_COMPLETE or attachmentError != GL_NO_ERROR
        {
            glDeleteFramebuffers(1, ref fbo)
            glDeleteTextures(1, ref colorID)
            return {}
        }

        // Clipping uses coverage textures; no draw enables hardware depth or stencil tests.
        var result: #returntype
        result.attach(cast(RenderTargetHandle, fbo), cast(TextureHandle, colorID), .RGBA8, w, h, .generation)
        return result
    }

    // Releases an off-screen target and invalidates its descriptor.
    internal mtd deleteRenderTargetImpl(rt: *RenderTarget, keepColor = false)
    {
        if rt.handle == InvalidRenderTargetHandle
        {
            return
        }

        // A target of a lost device went with it; its names may already belong to new resources.
        if not rt.colorBuffer.isValid()
        {
            rt.clear()
            return
        }

        if not keepColor
        {
            var cb: GLuint = cast(GLuint, rt.colorBuffer.handle)
            glDeleteTextures(1, ref cb)
        }

        var ds: GLuint = cast(GLuint, rt.depthStencil)
        glDeleteRenderbuffers(1, ref ds)

        var fb: GLuint = cast(GLuint, rt.handle)
        glDeleteFramebuffers(1, ref fb)

        rt.clear()
    }

    // Creates one single-channel plane of a planar picture, or a texture of another format without content.
    private mtd createPlaneTexture(width, height: s32, format: GLint = GL_R8)->GLuint
    {
        var previousTexture, previousUnpackBuffer, previousAlignment: GLint
        glGetIntegerv(GL_TEXTURE_BINDING_2D, ref previousTexture)
        glGetIntegerv(GL_PIXEL_UNPACK_BUFFER_BINDING, ref previousUnpackBuffer)
        glGetIntegerv(GL_UNPACK_ALIGNMENT, ref previousAlignment)
        defer
        {
            glBindTexture(GL_TEXTURE_2D, cast(GLuint, previousTexture))
            glBindBuffer(GL_PIXEL_UNPACK_BUFFER, cast(GLuint, previousUnpackBuffer))
            glPixelStorei(GL_UNPACK_ALIGNMENT, previousAlignment)
        }

        var textureID: GLuint
        glGenTextures(1, ref textureID)
        let nameError = glGetError()
        if not textureID or nameError != GL_NO_ERROR
        {
            if textureID
            {
                glDeleteTextures(1, ref textureID)
            }

            return 0
        }

        glBindTexture(GL_TEXTURE_2D, textureID)
        glBindBuffer(GL_PIXEL_UNPACK_BUFFER, 0)
        glPixelStorei(GL_UNPACK_ALIGNMENT, 1)
        glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_S, GL_CLAMP_TO_EDGE)
        glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_T, GL_CLAMP_TO_EDGE)
        glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MIN_FILTER, GL_LINEAR)
        glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MAG_FILTER, GL_LINEAR)
        glTexImage2D(GL_TEXTURE_2D, 0, format, cast(GLsizei, width), cast(GLsizei, height), 0, GL_RED, GL_UNSIGNED_BYTE, null)
        if glGetError() != GL_NO_ERROR
        {
            glDeleteTextures(1, ref textureID)
            return 0
        }

        return textureID
    }

    // Uploads one plane, letting the driver skip whatever padding the source rows carry. `stride` counts samples.
    private mtd uploadPlane!{T}(handle: GLuint, pixels: [..] const T, stride: u64, width, height: s32)->bool
    {
        glBindTexture(GL_TEXTURE_2D, handle)
        glBindBuffer(GL_PIXEL_UNPACK_BUFFER, 0)
        glPixelStorei(GL_UNPACK_ALIGNMENT, 1)
        glPixelStorei(GL_UNPACK_ROW_LENGTH, cast(GLint, stride))
        glPixelStorei(GL_UNPACK_SKIP_ROWS, 0)
        glPixelStorei(GL_UNPACK_SKIP_PIXELS, 0)
        glTexSubImage2D(GL_TEXTURE_2D, 0, 0, 0, cast(GLsizei, width), cast(GLsizei, height), GL_RED, T == u16 ? GL_UNSIGNED_SHORT : GL_UNSIGNED_BYTE, pixels.buffer)
        return glGetError() == GL_NO_ERROR
    }

    // Uploads a planar picture while saving and restoring shared GL unpack state once.
    //
    // The opacity plane is created with the first picture that has one.
    private mtd uploadPlanarPlanes(lumaHandle: GLuint, planes: *ChromaPlanes, view: *const YuvPlanarView)->bool
    {
        planes.hasAlpha = view.alpha != null
        if planes.hasAlpha and not planes.alpha
        {
            planes.alpha = .createPlaneTexture(view.width, view.height)
            if not planes.alpha
            {
                return false
            }
        }

        var previousTexture, previousBuffer, previousAlignment, previousRowLength, previousSkipRows, previousSkipPixels: GLint
        glGetIntegerv(GL_TEXTURE_BINDING_2D, ref previousTexture)
        glGetIntegerv(GL_PIXEL_UNPACK_BUFFER_BINDING, ref previousBuffer)
        glGetIntegerv(GL_UNPACK_ALIGNMENT, ref previousAlignment)
        glGetIntegerv(GL_UNPACK_ROW_LENGTH, ref previousRowLength)
        glGetIntegerv(GL_UNPACK_SKIP_ROWS, ref previousSkipRows)
        glGetIntegerv(GL_UNPACK_SKIP_PIXELS, ref previousSkipPixels)
        defer
        {
            glBindTexture(GL_TEXTURE_2D, cast(GLuint, previousTexture))
            glBindBuffer(GL_PIXEL_UNPACK_BUFFER, cast(GLuint, previousBuffer))
            glPixelStorei(GL_UNPACK_ALIGNMENT, previousAlignment)
            glPixelStorei(GL_UNPACK_ROW_LENGTH, previousRowLength)
            glPixelStorei(GL_UNPACK_SKIP_ROWS, previousSkipRows)
            glPixelStorei(GL_UNPACK_SKIP_PIXELS, previousSkipPixels)
        }

        return .uploadPlane!{u8}(lumaHandle, view.luma, view.lumaStride, view.width, view.height) and
               .uploadPlane!{u8}(planes.chromaB, view.chromaB, view.chromaStride, view.chromaWidth(), view.chromaHeight()) and
               .uploadPlane!{u8}(planes.chromaR, view.chromaR, view.chromaStride, view.chromaWidth(), view.chromaHeight()) and
               (not planes.hasAlpha or .uploadPlane!{u8}(planes.alpha, unwrap view.alpha, view.alphaStride, view.width, view.height))
    }

    // Registers a planar picture as three single-channel planes the shader converts.
    internal mtd addImageImpl(view: *const YuvPlanarView)->Texture
    {
        if not view.isValidLayout()
        {
            return {}
        }

        let luma = .createPlaneTexture(view.width, view.height)
        if not luma
        {
            return {}
        }

        var planes: ChromaPlanes
        planes.chromaB = .createPlaneTexture(view.chromaWidth(), view.chromaHeight())
        planes.chromaR = .createPlaneTexture(view.chromaWidth(), view.chromaHeight())
        if not planes.chromaB or not planes.chromaR
        {
            var lumaID = luma
            glDeleteTextures(1, ref lumaID)
            if planes.chromaB
            {
                glDeleteTextures(1, ref planes.chromaB)
            }

            if planes.chromaR
            {
                glDeleteTextures(1, ref planes.chromaR)
            }

            return {}
        }

        var result: #returntype
        result.attach(cast(TextureHandle, luma), view.planarFormat(), view.width, view.height, .generation)
        planes.matrix      = view.matrix
        planes.studioRange = view.studioRange
        .chromaPlanes.add(result.handle, planes)
        if not .updatePlanarImpl(result, view)
        {
            .removeTextureImpl(ref result)
            return {}
        }

        return result
    }

    // Replaces the planar picture held by a texture, converting nothing.
    internal mtd updatePlanarImpl(texture: Texture, view: *const YuvPlanarView)->bool
    {
        if not view.isValidLayout() or
           not texture.isValid() or
           view.width != texture.width or
           view.height != texture.height
        {
            return false
        }

        if texture.pixelFormat != view.planarFormat()
        {
            return false
        }

        let planes = .chromaPlanes.tryFind(texture.handle)
        if not planes
        {
            return false
        }

        if not .uploadPlanarPlanes(cast(GLuint, texture.handle), ref planes.value, view)
        {
            return false
        }

        planes.value.factors     = view.conversionFactors()
        planes.value.matrix      = view.matrix
        planes.value.studioRange = view.studioRange
        return true
    }

    // Converts a high dynamic range picture into an sRGB texture, on the graphics processor.
    //
    // Its planes stay beside the texture for the next picture.
    internal mtd addImageImpl(view: *const HdrPlanarView)->Texture
    {
        if not view.isValidLayout()
        {
            return {}
        }

        let handle = .createPlaneTexture(view.width, view.height, GL_RGBA8)
        if not handle
        {
            return {}
        }

        var result: #returntype
        result.attach(cast(TextureHandle, handle), view.alpha ? .RGBA8 : .RGB8, view.width, view.height, .generation)
        var planes: HdrPlanes
        planes.luma    = .createPlaneTexture(view.width, view.height, GL_R16)
        planes.chromaB = .createPlaneTexture(view.chromaWidth(), view.chromaHeight(), GL_R16)
        planes.chromaR = .createPlaneTexture(view.chromaWidth(), view.chromaHeight(), GL_R16)
        planes.alpha   = view.alpha ? .createPlaneTexture(view.width, view.height, GL_R16) : 0
        .hdrPlanes.add(result.handle, planes)
        if not planes.luma or
           not planes.chromaB or
           not planes.chromaR or
           (view.alpha and not planes.alpha) or
           not .updateHdrImpl(result, view)
        {
            .removeTextureImpl(ref result)
            return {}
        }

        return result
    }

    // Replaces the picture of a texture created from a high dynamic range view.
    internal mtd updateHdrImpl(texture: Texture, view: *const HdrPlanarView)->bool
    {
        if not view.isValidLayout() or
           not texture.isValid() or
           view.width != texture.width or
           view.height != texture.height or
           texture.pixelFormat != (view.alpha ? PixelFormat.RGBA8 : PixelFormat.RGB8)
        {
            return false
        }

        let entry = .hdrPlanes.tryFind(texture.handle)
        if not entry
        {
            return false
        }

        var failure: Swag.Error
        let color = catch HdrColor.create(view.transfer, view.primaries) into failure orelse {}
        if not failure.isEmpty()
        {
            return false
        }

        // Only what this pass changes is saved: painter submissions find their state as they left it.
        const Units      = 4_u32
        const Switches   = [GL_BLEND, GL_SCISSOR_TEST, GL_STENCIL_TEST, GL_DEPTH_TEST, GL_CULL_FACE]
        const PackStates = [GL_UNPACK_ALIGNMENT, GL_UNPACK_ROW_LENGTH, GL_UNPACK_SKIP_ROWS, GL_UNPACK_SKIP_PIXELS]
        var previousProgram, previousUnit, previousTarget, previousVertices, previousBuffer: GLint
        var bindings:  [Units] GLint
        var viewport:  [4] GLint
        var packState: [PackStates.count] GLint
        var switches:  [Switches.count] GLboolean
        var mask:      [4] GLboolean
        glGetIntegerv(GL_CURRENT_PROGRAM, ref previousProgram)
        glGetIntegerv(GL_ACTIVE_TEXTURE, ref previousUnit)
        glGetIntegerv(GL_DRAW_FRAMEBUFFER_BINDING, ref previousTarget)
        glGetIntegerv(GL_VERTEX_ARRAY_BINDING, ref previousVertices)
        glGetIntegerv(GL_PIXEL_UNPACK_BUFFER_BINDING, ref previousBuffer)
        glGetIntegerv(GL_VIEWPORT, ref viewport[0])
        glGetBooleanv(GL_COLOR_WRITEMASK, ref mask[0])
        for state, index in PackStates
        {
            glGetIntegerv(state, ref packState[index])
        }

        for state, index in Switches
        {
            switches[index] = glIsEnabled(state)
        }

        for unit in Units
        {
            .setActiveTexture(GL_TEXTURE0 + unit)
            glGetIntegerv(GL_TEXTURE_BINDING_2D, ref bindings[unit])
        }

        var framebuffer: GLuint
        defer
        {
            for unit in Units
            {
                .setActiveTexture(GL_TEXTURE0 + unit)
                glBindTexture(GL_TEXTURE_2D, cast(GLuint, bindings[unit]))
            }

            for state, index in Switches where switches[index]
            {
                glEnable(state)
            }

            for state, index in PackStates
            {
                glPixelStorei(state, packState[index])
            }

            .setActiveTexture(cast(GLenum, previousUnit))
            glBindBuffer(GL_PIXEL_UNPACK_BUFFER, cast(GLuint, previousBuffer))
            glUseProgram(cast(GLuint, previousProgram))
            glBindVertexArray(cast(GLuint, previousVertices))
            glColorMask(mask[0], mask[1], mask[2], mask[3])
            glViewport(viewport[0], viewport[1], viewport[2], viewport[3])
            glBindFramebuffer(GL_DRAW_FRAMEBUFFER, cast(GLuint, previousTarget))
            if framebuffer
            {
                glDeleteFramebuffers(1, ref framebuffer)
            }
        }

        // Planes keep the size they were created with, which a view of another chroma layout does not have.
        let planes = entry.value
        .setActiveTexture(GL_TEXTURE1)
        glBindTexture(GL_TEXTURE_2D, planes.chromaB)
        var chromaWidth, chromaHeight: GLint
        glGetTexLevelParameteriv(GL_TEXTURE_2D, 0, GL_TEXTURE_WIDTH, ref chromaWidth)
        glGetTexLevelParameteriv(GL_TEXTURE_2D, 0, GL_TEXTURE_HEIGHT, ref chromaHeight)
        if chromaWidth != view.chromaWidth() or chromaHeight != view.chromaHeight()
        {
            return false
        }

        .setActiveTexture(GL_TEXTURE0)
        if not .uploadPlane!{u16}(planes.luma, view.luma, view.lumaStride, view.width, view.height) or
           not .uploadPlane!{u16}(planes.chromaB, view.chromaB, view.chromaStride, view.chromaWidth(), view.chromaHeight()) or
           not .uploadPlane!{u16}(planes.chromaR, view.chromaR, view.chromaStride, view.chromaWidth(), view.chromaHeight()) or
           (view.alpha and not .uploadPlane!{u16}(planes.alpha, view.alpha, view.alphaStride, view.width, view.height))
        {
            return false
        }

        for handle, unit in [planes.luma, planes.chromaB, planes.chromaR, planes.alpha]
        {
            .setActiveTexture(GL_TEXTURE0 + cast(GLenum, unit))
            glBindTexture(GL_TEXTURE_2D, handle)
        }

        for state in Switches
        {
            glDisable(state)
        }

        if not .hdrVertices
        {
            glGenVertexArrays(1, ref .hdrVertices)
        }

        glGenFramebuffers(1, ref framebuffer)
        glBindFramebuffer(GL_DRAW_FRAMEBUFFER, framebuffer)
        glFramebufferTexture2D(GL_DRAW_FRAMEBUFFER, GL_COLOR_ATTACHMENT0, GL_TEXTURE_2D, cast(GLuint, texture.handle), 0)
        if glCheckFramebufferStatus(GL_DRAW_FRAMEBUFFER) != GL_FRAMEBUFFER_COMPLETE
        {
            return false
        }

        glViewport(0, 0, view.width, view.height)
        glColorMask(GL_TRUE, GL_TRUE, GL_TRUE, GL_TRUE)
        glBindVertexArray(.hdrVertices)
        glUseProgram(cast(GLuint, .shaderHdr.handle))
        .setHdrUniforms(view, ref color)
        glDrawArrays(GL_TRIANGLES, 0, 3)
        return glGetError() == GL_NO_ERROR
    }

    // Describes the samples and the colors of `view` to the program that converts it.
    private mtd const setHdrUniforms(view: *const HdrPlanarView, color: *const HdrColor)
    {
        // The texture unit gives samples as fractions of 65535.
        let isIdentity = view.matrix == .Identity
        let luma       = sampleLevels(view.bitDepth, view.studioRange, isChroma: false)
        let chroma     = sampleLevels(view.chromaBitDepth, view.studioRange, isChroma: not isIdentity)
        let toCoded    = view.codedMatrix()
        let program    = ref .shaderHdr
        var toSrgb     = color.toSrgb
        for row in 3
        {
            for column in 3
            {
                toSrgb.m[row, column] *= color.scale
            }
        }

        glUniform4f(program.levels, 65535 * luma.scale, luma.zero * luma.scale, 65535 * chroma.scale, chroma.zero * chroma.scale)
        glUniform1f(program.opacityScale, view.alpha ? 65535 / cast(f32, (1_u32 << view.alphaBitDepth) - 1) : 0)
        glUniform2i(program.halved, view.chromaShift, view.chromaShift and not view.fullHeightChroma ? 1 : 0)
        glUniform3f(program.luminance, color.luminance[0], color.luminance[1], color.luminance[2])
        glUniform1f(program.systemGamma, view.transfer == .Hlg ? color.system : 0)

        // A matrix of this module multiplies a row, so its rows are the columns of the shader.
        glUniformMatrix3fv(program.toCoded, 1, GL_FALSE, ref toCoded.m[0, 0])
        glUniformMatrix3fv(program.toSrgb, 1, GL_FALSE, ref toSrgb.m[0, 0])
    }

    // Copies an image into a texture owned by this renderer.
    internal mtd addImageImpl(image: *const Image)->Texture
    {
        if not image.isValid()
        {
            return {}
        }

        // A planar picture has no single upload format; it goes through the plane path.
        if not image.pixelFormat.isPacked()
        {
            Swag.assert(false, "a planar picture is added through its view")
            return {}
        }

        if image.colorEncoding == .Linear
        {
            let shown = image.encodedForDisplay()
            return .addImageImpl(ref shown)
        }

        var straight: Image
        var source = image
        if image.alphaMode == .Premultiplied
        {
            straight = image.convertedAlphaTo(.Straight)
            source   = ref straight
        }

        let fmt       = pixelFormatToNative(source.pixelFormat)
        let tinternal = pixelFormatToInternal(source.pixelFormat)
        let dataType  = pixelFormatToNativeType(source.pixelFormat)
        var previousTexture, previousBuffer, previousAlignment, previousRowLength, previousSkipRows, previousSkipPixels: GLint
        glGetIntegerv(GL_TEXTURE_BINDING_2D, ref previousTexture)
        glGetIntegerv(GL_PIXEL_UNPACK_BUFFER_BINDING, ref previousBuffer)
        glGetIntegerv(GL_UNPACK_ALIGNMENT, ref previousAlignment)
        glGetIntegerv(GL_UNPACK_ROW_LENGTH, ref previousRowLength)
        glGetIntegerv(GL_UNPACK_SKIP_ROWS, ref previousSkipRows)
        glGetIntegerv(GL_UNPACK_SKIP_PIXELS, ref previousSkipPixels)
        defer
        {
            glBindTexture(GL_TEXTURE_2D, cast(GLuint, previousTexture))
            glBindBuffer(GL_PIXEL_UNPACK_BUFFER, cast(GLuint, previousBuffer))
            glPixelStorei(GL_UNPACK_ALIGNMENT, previousAlignment)
            glPixelStorei(GL_UNPACK_ROW_LENGTH, previousRowLength)
            glPixelStorei(GL_UNPACK_SKIP_ROWS, previousSkipRows)
            glPixelStorei(GL_UNPACK_SKIP_PIXELS, previousSkipPixels)
        }

        var textureID: GLuint
        glGenTextures(1, ref textureID)
        let nameError = glGetError()
        if not textureID or nameError != GL_NO_ERROR
        {
            if textureID
            {
                glDeleteTextures(1, ref textureID)
            }

            return {}
        }

        glBindTexture(GL_TEXTURE_2D, textureID)
        glBindBuffer(GL_PIXEL_UNPACK_BUFFER, 0)
        glPixelStorei(GL_UNPACK_ALIGNMENT, 1)
        glPixelStorei(GL_UNPACK_ROW_LENGTH, 0)
        glPixelStorei(GL_UNPACK_SKIP_ROWS, 0)
        glPixelStorei(GL_UNPACK_SKIP_PIXELS, 0)
        glTexImage2D(GL_TEXTURE_2D, 0, tinternal, cast(s32, source.width), cast(s32, source.height), 0, fmt, dataType, cast([*] u8, source.pixels.storage()))
        if glGetError() != GL_NO_ERROR
        {
            glDeleteTextures(1, ref textureID)
            return {}
        }

        var result: #returntype
        result.attach(cast(TextureHandle, textureID), source.pixelFormat, source.width, source.height, .generation)
        return result
    }

    // Imports a Vulkan image and its binary semaphores into this GL share group.
    internal mtd importExternalImageImpl(image: ExternalImage)->Texture fail
    {
        var handles = image
        defer handles.close()
        if not .hasExtension("GL_EXT_memory_object") or not .hasExtension("GL_EXT_semaphore")
        {
            fail RenderResourceError{"this OpenGL device cannot import Vulkan images"}
        }

        #static if #os == Swag.TargetOs.Windows
        {
            if image.handleType != .Win32Opaque or
               not .hasExtension("GL_EXT_memory_object_win32") or
               not .hasExtension("GL_EXT_semaphore_win32")
            {
                fail RenderResourceError{"this OpenGL device cannot import this Vulkan image handle type"}
            }
        }

        #static if #os == Swag.TargetOs.Linux
        {
            if image.handleType != .OpaqueFileDescriptor or
               not .hasExtension("GL_EXT_memory_object_fd") or
               not .hasExtension("GL_EXT_semaphore_fd")
            {
                fail RenderResourceError{"this OpenGL device cannot import this Vulkan image handle type"}
            }
        }

        #static if #os != Swag.TargetOs.Windows and #os != Swag.TargetOs.Linux
        {
            fail RenderResourceError{"this platform cannot import Vulkan images into OpenGL"}
        }

        if not image.memoryHandle or
           not image.readyHandle or
           not image.reusableHandle or
           not image.memorySize or
           image.width <= 0 or
           image.height <= 0
        {
            fail RenderResourceError{"the Vulkan image export is incomplete"}
        }

        var driverUuid:  [16] u8
        var deviceCount: GLint
        glGetUnsignedBytevEXT(GL_DRIVER_UUID_EXT, ref driverUuid[0])
        glGetIntegerv(GL_NUM_DEVICE_UUIDS_EXT, ref deviceCount)
        var sameDevice = false
        for index in Math.max(deviceCount, 0)
        {
            var deviceUuid: [16] u8
            glGetUnsignedBytei_vEXT(GL_DEVICE_UUID_EXT, cast(GLuint, index), ref deviceUuid[0])
            sameDevice = sameDevice or Memory.compare(ref deviceUuid[0], ref image.deviceUuid[0], 16) == 0
        }

        if not sameDevice or Memory.compare(ref driverUuid[0], ref image.driverUuid[0], 16) != 0
        {
            fail RenderResourceError{"Vulkan and OpenGL use different graphics devices or drivers"}
        }

        var imported:  ImportedExternalImage
        var textureId: GLuint
        defer #fail
        {
            if textureId
            {
                glDeleteTextures(1, ref textureId)
            }

            if imported.memory or imported.ready or imported.reusable
            {
                if imported.ready or imported.reusable
                {
                    let semaphores: [2] GLuint = [imported.ready, imported.reusable]
                    glDeleteSemaphoresEXT(2, ref semaphores[0])
                }

                if imported.memory
                {
                    glDeleteMemoryObjectsEXT(1, ref imported.memory)
                }
            }
        }

        glCreateMemoryObjectsEXT(1, ref imported.memory)
        if not imported.memory
        {
            fail RenderResourceError{"OpenGL could not create a memory object for the Vulkan image"}
        }

        let dedicated = 1_s32
        glMemoryObjectParameterivEXT(imported.memory, GL_DEDICATED_MEMORY_OBJECT_EXT, ref dedicated)
        while glGetError() != GL_NO_ERROR {}
        #static if #os == Swag.TargetOs.Windows
        {
            glImportMemoryWin32HandleEXT(imported.memory, image.memorySize, GL_HANDLE_TYPE_OPAQUE_WIN32_EXT, image.memoryHandle)
            closeExternalHandle(image.handleType, image.memoryHandle)
            handles.memoryHandle = null
        }

        #static if #os == Swag.TargetOs.Linux
        {
            glImportMemoryFdEXT(imported.memory, image.memorySize, GL_HANDLE_TYPE_OPAQUE_FD_EXT, cast(s32, cast(u64, image.memoryHandle) - 1))
        }

        let memoryImportError = glGetError()
        #static if #os == Swag.TargetOs.Linux
        {
            if memoryImportError == GL_NO_ERROR
            {
                handles.memoryHandle = null
            }
        }

        if memoryImportError != GL_NO_ERROR
        {
            fail RenderResourceError{"OpenGL could not import the Vulkan image memory"}
        }

        glGenSemaphoresEXT(1, ref imported.ready)
        glGenSemaphoresEXT(1, ref imported.reusable)
        if not imported.ready or not imported.reusable
        {
            fail RenderResourceError{"OpenGL could not create Vulkan image semaphores"}
        }

        #static if #os == Swag.TargetOs.Windows
        {
            while glGetError() != GL_NO_ERROR {}
            glImportSemaphoreWin32HandleEXT(imported.ready, GL_HANDLE_TYPE_OPAQUE_WIN32_EXT, image.readyHandle)
            closeExternalHandle(image.handleType, image.readyHandle)
            handles.readyHandle = null
            if glGetError() != GL_NO_ERROR
            {
                fail RenderResourceError{"OpenGL could not import the Vulkan ready semaphore"}
            }

            while glGetError() != GL_NO_ERROR {}
            glImportSemaphoreWin32HandleEXT(imported.reusable, GL_HANDLE_TYPE_OPAQUE_WIN32_EXT, image.reusableHandle)
            closeExternalHandle(image.handleType, image.reusableHandle)
            handles.reusableHandle = null
            if glGetError() != GL_NO_ERROR
            {
                fail RenderResourceError{"OpenGL could not import the Vulkan reusable semaphore"}
            }
        }

        #static if #os == Swag.TargetOs.Linux
        {
            while glGetError() != GL_NO_ERROR {}
            glImportSemaphoreFdEXT(imported.ready, GL_HANDLE_TYPE_OPAQUE_FD_EXT, cast(s32, cast(u64, image.readyHandle) - 1))
            if glGetError() != GL_NO_ERROR
            {
                fail RenderResourceError{"OpenGL could not import the Vulkan ready semaphore"}
            }

            handles.readyHandle = null

            while glGetError() != GL_NO_ERROR {}
            glImportSemaphoreFdEXT(imported.reusable, GL_HANDLE_TYPE_OPAQUE_FD_EXT, cast(s32, cast(u64, image.reusableHandle) - 1))
            if glGetError() != GL_NO_ERROR
            {
                fail RenderResourceError{"OpenGL could not import the Vulkan reusable semaphore"}
            }

            handles.reusableHandle = null
        }

        var previousTexture: GLint
        glGetIntegerv(GL_TEXTURE_BINDING_2D, ref previousTexture)
        glGenTextures(1, ref textureId)
        glBindTexture(GL_TEXTURE_2D, textureId)
        glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MIN_FILTER, GL_LINEAR)
        glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MAG_FILTER, GL_LINEAR)
        glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_S, GL_CLAMP_TO_EDGE)
        glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_T, GL_CLAMP_TO_EDGE)
        glTexStorageMem2DEXT(GL_TEXTURE_2D, 1, GL_RGBA8, image.width, image.height, imported.memory, 0)
        glBindTexture(GL_TEXTURE_2D, cast(GLuint, previousTexture))
        if glGetError() != GL_NO_ERROR
        {
            fail RenderResourceError{"OpenGL could not create a texture over the Vulkan image"}
        }

        let key = cast(TextureHandle, textureId)
        .externalImages.add(key, imported)
        imported = {}
        var result: Texture
        result.attach(key, .RGBA8, image.width, image.height, .generation)
        textureId = 0
        return result
    }

    // Waits on Vulkan's ready semaphore and schedules the reuse signal at end of the GL frame.
    internal mtd acquireExternalImageImpl(texture: Texture, hold: bool) fail
        where ends .pendingExternalSignals
    {
        let imported = .externalImages.tryFind(texture.handle)
        if not texture.isValid() or not imported
        {
            fail RenderResourceError{"the external image texture is no longer available"}
        }

        if imported.value.held or .pendingExternalSignals.contains(texture.handle)
        {
            fail RenderResourceError{"the external image was already acquired for this frame"}
        }

        let textures: [1] GLuint = [cast(GLuint, texture.handle)]
        let layouts:  [1] GLenum = [GL_LAYOUT_GENERAL_EXT]
        while glGetError() != GL_NO_ERROR {}
        glWaitSemaphoreEXT(imported.value.ready, 0, null, 1, ref textures[0], ref layouts[0])
        if glGetError() != GL_NO_ERROR
        {
            fail RenderResourceError{"OpenGL could not wait for the Vulkan image"}
        }

        if hold
        {
            imported.value.held = true
        }
        else
        {
            .pendingExternalSignals.add(texture.handle)
        }
    }

    internal mtd releaseExternalImageImpl(texture: Texture) fail
    {
        let imported = .externalImages.tryFind(texture.handle)
        if not texture.isValid() or not imported or not imported.value.held
        {
            fail RenderResourceError{"the external image texture is not held"}
        }

        let textures: [1] GLuint = [cast(GLuint, texture.handle)]
        let layouts:  [1] GLenum = [GL_LAYOUT_GENERAL_EXT]
        while glGetError() != GL_NO_ERROR {}
        glSignalSemaphoreEXT(imported.value.reusable, 0, null, 1, ref textures[0], ref layouts[0])
        if glGetError() != GL_NO_ERROR
        {
            fail RenderResourceError{"OpenGL could not return the Vulkan image"}
        }

        // The producer may wait for the signal as soon as the image is returned, and Vulkan
        // must not wait for a binary semaphore whose signal is not submitted yet: a signal
        // left in the command buffer of OpenGL makes that submission fail.
        glFlush()
        imported.value.held = false
    }

    // Uploads supported BC1 through BC5 and BC7 sources directly, leaving unsupported color and alpha
    // policies to CompressedTextureSource.upload's decoded-image fallback. Top-down blocks go up
    // as they are, and the texture is drawn and read back with its rows reversed.
    internal mtd addCompressedImageImpl(source: *const CompressedTextureSource)->Texture
    {
        if source.isSrgb or
           source.alphaMode != .Straight or
           (source.format == .BC1 and not source.hasAlpha) or
           source.width <= 0 or
           source.height <= 0
        {
            return {}
        }

        let s3tc         = hasExtension("GL_EXT_texture_compression_s3tc")
        let rgtc         = hasExtension("GL_ARB_texture_compression_rgtc") or supportsCoreVersion(3, 0)
        let bptc         = hasExtension("GL_ARB_texture_compression_bptc") or supportsCoreVersion(4, 2)
        let swizzle      = hasExtension("GL_ARB_texture_swizzle") or supportsCoreVersion(3, 3)
        var internalFormat: GLenum
        var replicateRed = false
        switch #complete source.format
        {
        case .BC1:
            if not s3tc
            {
                return {}
            }

            internalFormat = 0x83F1

        case .BC2:
            if not s3tc
            {
                return {}
            }

            internalFormat = 0x83F2

        case .BC3:
            if not s3tc
            {
                return {}
            }

            internalFormat = 0x83F3

        case .BC4:
            if not rgtc or not swizzle
            {
                return {}
            }

            internalFormat = GL_COMPRESSED_RED_RGTC1
            replicateRed   = true

        case .BC5:
            if not rgtc
            {
                return {}
            }

            internalFormat = GL_COMPRESSED_RG_RGTC2

        case .BC7:
            if not bptc
            {
                return {}
            }

            internalFormat = GL_COMPRESSED_RGBA_BPTC_UNORM

        // BC6H holds linear light, which is encoded for display on the way to the texture. ASTC and
        // ETC2 have no upload path yet. The caller decodes them.
        case .BC6HUnsigned, .BC6HSigned, .ASTC4x4, .ETC2RGB, .ETC2RGBA:
            return {}
        }

        let blocks = source.data()
        if blocks.count > 0x7FFF_FFFF_u64
        {
            return {}
        }

        var previousTexture, previousBuffer: GLint
        glGetIntegerv(GL_TEXTURE_BINDING_2D, ref previousTexture)
        glGetIntegerv(GL_PIXEL_UNPACK_BUFFER_BINDING, ref previousBuffer)
        defer
        {
            glBindTexture(GL_TEXTURE_2D, cast(GLuint, previousTexture))
            glBindBuffer(GL_PIXEL_UNPACK_BUFFER, cast(GLuint, previousBuffer))
        }

        var textureID: GLuint
        glGenTextures(1, ref textureID)
        let nameError = glGetError()
        if not textureID or nameError != GL_NO_ERROR
        {
            if textureID
            {
                glDeleteTextures(1, ref textureID)
            }

            return {}
        }

        glBindTexture(GL_TEXTURE_2D, textureID)
        glBindBuffer(GL_PIXEL_UNPACK_BUFFER, 0)
        if replicateRed
        {
            const GraySwizzle: [4] GLint = [GL_RED, GL_RED, GL_RED, GL_ONE]
            glTexParameteriv(GL_TEXTURE_2D, GL_TEXTURE_SWIZZLE_RGBA, GraySwizzle)
        }

        glCompressedTexImage2D(GL_TEXTURE_2D, 0, internalFormat, cast(GLsizei, source.width), cast(GLsizei, source.height), 0, cast(GLsizei, blocks.count), blocks.buffer)
        if glGetError() != GL_NO_ERROR
        {
            glDeleteTextures(1, ref textureID)
            return {}
        }

        if source.sourceTopDown
        {
            .topDownTextures.add(cast(TextureHandle, textureID))
        }

        var result: #returntype
        result.attach(cast(TextureHandle, textureID), .RGBA8, source.width, source.height, .generation)
        return result
    }

    // Maps a Pixel byte layout to its OpenGL upload/readback format.
    internal func pixelFormatToNative(pixelFormat: PixelFormat)->GLenum
    {
        switch #complete pixelFormat
        {
        case .Yuv420, .Yuv422, .Yuv444:
            return GL_RED     // One plane at a time.

        case .Gray8, .Gray16, .GrayF16, .GrayF32:
            return GL_LUMINANCE

        case .GrayAlpha8, .GrayAlpha16, .GrayAlphaF16, .GrayAlphaF32:
            return GL_LUMINANCE_ALPHA

        case .BGR8:
            return GL_BGR

        case .BGRA8:
            return GL_BGRA

        case .RGB8, .RGB16, .RGBF16, .RGBF32:
            return GL_RGB

        case .RGBA8, .RGBA16, .RGBAF16, .RGBAF32:
            return GL_RGBA
        }
    }

    // Maps a Pixel sample representation to its OpenGL transfer type.
    internal func pixelFormatToNativeType(pixelFormat: PixelFormat)->GLenum
    {
        switch pixelFormat
        {
        case .Gray16, .GrayAlpha16, .RGB16, .RGBA16:     return GL_UNSIGNED_SHORT
        case .GrayF16, .GrayAlphaF16, .RGBF16, .RGBAF16: return GL_HALF_FLOAT
        case .GrayF32, .GrayAlphaF32, .RGBF32, .RGBAF32: return GL_FLOAT
        default: return GL_UNSIGNED_BYTE
        }
    }

    // Selects texture storage that retains the source sample precision.
    internal func pixelFormatToInternal(pixelFormat: PixelFormat)->GLenum
    {
        switch pixelFormat
        {
        case .Gray8:         return GL_LUMINANCE8
        case .GrayAlpha8:    return GL_LUMINANCE8_ALPHA8
        case .Gray16:        return GL_LUMINANCE16
        case .GrayAlpha16:   return GL_LUMINANCE16_ALPHA16
        case .GrayF16:       return GL_LUMINANCE16F_EXT
        case .GrayAlphaF16:  return GL_LUMINANCE_ALPHA16F_EXT
        case .GrayF32:       return GL_LUMINANCE32F_EXT
        case .GrayAlphaF32:  return GL_LUMINANCE_ALPHA32F_EXT
        case .RGB16:         return GL_RGB16
        case .RGBA16:        return GL_RGBA16
        case .RGBF16:        return GL_RGB16F
        case .RGBAF16:       return GL_RGBA16F
        case .RGBF32:        return GL_RGB32F
        case .RGBAF32:       return GL_RGBA32F
        case .BGRA8, .RGBA8: return GL_RGBA8
        default:             return GL_RGB8
        }
    }

    // Replaces all bytes of a texture owned by this renderer.
    internal mtd updateTextureImpl(texture: Texture, pixels: *const u8)->bool
    {
        if not texture.isValid()
        {
            return false
        }

        if not texture.pixelFormat.isPacked()
        {
            let planes = .chromaPlanes.tryFind(texture.handle)
            if not planes
            {
                return false
            }

            let chromaWidth  = texture.pixelFormat.chromaWidth(texture.width)
            let chromaHeight = texture.pixelFormat.chromaHeight(texture.height)
            let lumaSize     = cast(u64, texture.width) * cast(u64, texture.height)
            let chromaSize   = cast(u64, chromaWidth) * cast(u64, chromaHeight)
            let source       = Swag.makeSlice(cast([*] const u8, pixels), lumaSize + 2 * chromaSize)
            let view         = YuvPlanarView{
                luma: source,
                chromaB: source[lumaSize to],
                chromaR: source[lumaSize + chromaSize to],
                lumaStride: cast(u64, texture.width),
                chromaStride: cast(u64, chromaWidth),
                width: texture.width,
                height: texture.height,
                chromaShift: texture.pixelFormat == .Yuv444 ? 0 : 1,
                fullHeightChroma: texture.pixelFormat == .Yuv422}
            if not .uploadPlanarPlanes(cast(GLuint, texture.handle), ref planes.value, ref view)
            {
                return false
            }

            return true
        }

        let fmt       = pixelFormatToNative(texture.pixelFormat)
        let textureID = cast(GLuint, texture.handle)
        var previousTexture, previousBuffer, previousAlignment, previousRowLength, previousSkipRows, previousSkipPixels: GLint
        glGetIntegerv(GL_TEXTURE_BINDING_2D, ref previousTexture)
        glGetIntegerv(GL_PIXEL_UNPACK_BUFFER_BINDING, ref previousBuffer)
        glGetIntegerv(GL_UNPACK_ALIGNMENT, ref previousAlignment)
        glGetIntegerv(GL_UNPACK_ROW_LENGTH, ref previousRowLength)
        glGetIntegerv(GL_UNPACK_SKIP_ROWS, ref previousSkipRows)
        glGetIntegerv(GL_UNPACK_SKIP_PIXELS, ref previousSkipPixels)
        defer
        {
            glBindTexture(GL_TEXTURE_2D, cast(GLuint, previousTexture))
            glBindBuffer(GL_PIXEL_UNPACK_BUFFER, cast(GLuint, previousBuffer))
            glPixelStorei(GL_UNPACK_ALIGNMENT, previousAlignment)
            glPixelStorei(GL_UNPACK_ROW_LENGTH, previousRowLength)
            glPixelStorei(GL_UNPACK_SKIP_ROWS, previousSkipRows)
            glPixelStorei(GL_UNPACK_SKIP_PIXELS, previousSkipPixels)
        }

        glBindTexture(GL_TEXTURE_2D, textureID)
        glBindBuffer(GL_PIXEL_UNPACK_BUFFER, 0)
        glPixelStorei(GL_UNPACK_ALIGNMENT, 1)
        glPixelStorei(GL_UNPACK_ROW_LENGTH, 0)
        glPixelStorei(GL_UNPACK_SKIP_ROWS, 0)
        glPixelStorei(GL_UNPACK_SKIP_PIXELS, 0)
        glTexSubImage2D(GL_TEXTURE_2D, 0, 0, 0, cast(s32, texture.width), cast(s32, texture.height), fmt, pixelFormatToNativeType(texture.pixelFormat), pixels)
        return glGetError() == GL_NO_ERROR
    }

    // Reads a texture into owned CPU memory in `pixelFormat`.
    internal mtd readTexturePixelsImpl(texture: Texture, pixelFormat: PixelFormat)->Array!{u8}
    {
        var result: #returntype
        if not texture.isValid()
        {
            return result
        }

        Swag.assert(pixelFormat.isPacked(), "texture readback requires a packed format")
        if not texture.pixelFormat.isPacked()
        {
            return .readPlanarTexturePixelsImpl(texture, pixelFormat)
        }

        var previousTexture, previousBuffer, alignment, rowLength, skipRows, skipPixels: GLint
        glGetIntegerv(GL_TEXTURE_BINDING_2D, ref previousTexture)
        glGetIntegerv(GL_PIXEL_PACK_BUFFER_BINDING, ref previousBuffer)
        glGetIntegerv(GL_PACK_ALIGNMENT, ref alignment)
        glGetIntegerv(GL_PACK_ROW_LENGTH, ref rowLength)
        glGetIntegerv(GL_PACK_SKIP_ROWS, ref skipRows)
        glGetIntegerv(GL_PACK_SKIP_PIXELS, ref skipPixels)
        defer
        {
            glBindTexture(GL_TEXTURE_2D, cast(GLuint, previousTexture))
            glBindBuffer(GL_PIXEL_PACK_BUFFER, cast(GLuint, previousBuffer))
            glPixelStorei(GL_PACK_ALIGNMENT, alignment)
            glPixelStorei(GL_PACK_ROW_LENGTH, rowLength)
            glPixelStorei(GL_PACK_SKIP_ROWS, skipRows)
            glPixelStorei(GL_PACK_SKIP_PIXELS, skipPixels)
        }

        glBindTexture(GL_TEXTURE_2D, cast(GLuint, texture.handle))
        glBindBuffer(GL_PIXEL_PACK_BUFFER, 0)
        glPixelStorei(GL_PACK_ALIGNMENT, 1)
        glPixelStorei(GL_PACK_ROW_LENGTH, 0)
        glPixelStorei(GL_PACK_SKIP_ROWS, 0)
        glPixelStorei(GL_PACK_SKIP_PIXELS, 0)
        result.resize(cast(u64, texture.width) * cast(u64, texture.height) * pixelFormat.bitsPerPixel() / 8)
        let fmt = pixelFormatToNative(pixelFormat)
        glGetTexImage(GL_TEXTURE_2D, 0, fmt, pixelFormatToNativeType(pixelFormat), result.buffer)
        if glGetError() != GL_NO_ERROR
        {
            result.clear()
        }
        else if .topDownTextures.contains(texture.handle)
        {
            // Rows follow the Pixel convention, bottom row first, whatever the storage order.
            let pitch = cast(u64, texture.width) * pixelFormat.bitsPerPixel() / 8
            let rows  = cast(u64, texture.height)
            var swap: Array!{u8}
            swap.resize(pitch)
            let bytes = result.storage()
            for row in 0 until rows / 2
            {
                let top    = bytes + row * pitch
                let bottom = bytes + (rows - row - 1) * pitch
                Memory.copy(swap.storage(), top, pitch)
                Memory.copy(top, bottom, pitch)
                Memory.copy(bottom, swap.storage(), pitch)
            }
        }

        return result
    }

    // Reads and converts every plane of a planar texture into the requested packed format.
    internal mtd readPlanarTexturePixelsImpl(texture: Texture, pixelFormat: PixelFormat)->Array!{u8}
    {
        var result: #returntype
        let planes = .chromaPlanes.tryFind(texture.handle)
        if not planes
        {
            return result
        }

        var previousTexture, previousBuffer, alignment, rowLength, skipRows, skipPixels: GLint
        glGetIntegerv(GL_TEXTURE_BINDING_2D, ref previousTexture)
        glGetIntegerv(GL_PIXEL_PACK_BUFFER_BINDING, ref previousBuffer)
        glGetIntegerv(GL_PACK_ALIGNMENT, ref alignment)
        glGetIntegerv(GL_PACK_ROW_LENGTH, ref rowLength)
        glGetIntegerv(GL_PACK_SKIP_ROWS, ref skipRows)
        glGetIntegerv(GL_PACK_SKIP_PIXELS, ref skipPixels)
        defer
        {
            glBindTexture(GL_TEXTURE_2D, cast(GLuint, previousTexture))
            glBindBuffer(GL_PIXEL_PACK_BUFFER, cast(GLuint, previousBuffer))
            glPixelStorei(GL_PACK_ALIGNMENT, alignment)
            glPixelStorei(GL_PACK_ROW_LENGTH, rowLength)
            glPixelStorei(GL_PACK_SKIP_ROWS, skipRows)
            glPixelStorei(GL_PACK_SKIP_PIXELS, skipPixels)
        }

        glBindBuffer(GL_PIXEL_PACK_BUFFER, 0)
        glPixelStorei(GL_PACK_ALIGNMENT, 1)
        glPixelStorei(GL_PACK_ROW_LENGTH, 0)
        glPixelStorei(GL_PACK_SKIP_ROWS, 0)
        glPixelStorei(GL_PACK_SKIP_PIXELS, 0)

        func readPlane(handle: GLuint, width, height: s32)->Array!{u8}
        {
            var pixels: #returntype
            pixels.resize(cast(u64, width) * cast(u64, height))
            glBindTexture(GL_TEXTURE_2D, handle)
            glGetTexImage(GL_TEXTURE_2D, 0, GL_RED, GL_UNSIGNED_BYTE, pixels.buffer)
            return pixels
        }

        let chromaWidth  = texture.pixelFormat.chromaWidth(texture.width)
        let chromaHeight = texture.pixelFormat.chromaHeight(texture.height)
        let luma         = readPlane(cast(GLuint, texture.handle), texture.width, texture.height)
        let chromaB      = readPlane(planes.value.chromaB, chromaWidth, chromaHeight)
        let chromaR      = readPlane(planes.value.chromaR, chromaWidth, chromaHeight)
        var alpha: Array!{u8}
        if planes.value.hasAlpha
        {
            alpha = readPlane(planes.value.alpha, texture.width, texture.height)
        }

        if glGetError() != GL_NO_ERROR
        {
            return result
        }

        var view = YuvPlanarView{
            luma: luma.toSlice(),
            chromaB: chromaB.toSlice(),
            chromaR: chromaR.toSlice(),
            lumaStride: cast(u64, texture.width),
            chromaStride: cast(u64, chromaWidth),
            width: texture.width,
            height: texture.height,
            chromaShift: texture.pixelFormat == .Yuv444 ? 0 : 1,
            fullHeightChroma: texture.pixelFormat == .Yuv422,
            matrix: planes.value.matrix,
            studioRange: planes.value.studioRange}
        if planes.value.hasAlpha
        {
            view.alpha       = alpha.toSlice()
            view.alphaStride = cast(u64, texture.width)
        }

        var image: Image
        view.convertToImage(ref image)
        let converted = image.convertedTo(pixelFormat)
        result = converted.pixels
        return result
    }

    // Releases a texture created by `addImage` and invalidates its descriptor.
    internal mtd removeTextureImpl(texture: *Texture)
    {
        if not texture.isValid()
        {
            texture.clear()
            return
        }

        let planes = .chromaPlanes.tryFind(texture.handle)
        if planes
        {
            var chromaB = planes.value.chromaB
            var chromaR = planes.value.chromaR
            glDeleteTextures(1, ref chromaB)
            glDeleteTextures(1, ref chromaR)
            var alpha = planes.value.alpha
            if alpha
            {
                glDeleteTextures(1, ref alpha)
            }

            .chromaPlanes.remove(texture.handle)
        }

        let hdr = .hdrPlanes.tryFind(texture.handle)
        if hdr
        {
            // Zero names no texture and is ignored.
            var names = [hdr.value.luma, hdr.value.chromaB, hdr.value.chromaR, hdr.value.alpha]
            glDeleteTextures(4, ref names[0])
            .hdrPlanes.remove(texture.handle)
        }

        let external = .externalImages.tryFind(texture.handle)
        if external
        {
            let semaphores: [2] GLuint = [external.value.ready, external.value.reusable]
            glDeleteSemaphoresEXT(2, ref semaphores[0])
            glDeleteMemoryObjectsEXT(1, ref external.value.memory)
            .externalImages.remove(texture.handle)
            .pendingExternalSignals.remove(texture.handle)
        }

        .topDownTextures.remove(texture.handle)
        var id: GLuint = cast(GLuint, texture.handle)
        glDeleteTextures(1, ref id)
        texture.clear()
    }

    // Translates following painter submissions in surface pixels.
    internal mtd translateTransformImpl(x, y: f32)
    {
        let tr = Transform2.createTranslation(x, y)
        .worldTransform.multiply(tr)
    }

    // Rotates following painter submissions around the surface origin.
    internal mtd rotateTransformImpl(angle: Math.Angle)
    {
        let tr = Transform2.createRotation(angle.radians, 0, 0)
        .worldTransform.multiply(tr)
    }

    // Rotates following painter submissions around a surface-space center.
    internal mtd rotateTransformImpl(angle: Math.Angle, centerX, centerY: f32)
    {
        let tr = Transform2.createRotation(angle.radians, centerX, centerY)
        .worldTransform.multiply(tr)
    }

    // Scales following painter submissions independently on both axes.
    internal mtd scaleTransformImpl(x, y: f32)
    {
        let tr = Transform2.createScale(x, y, 0, 0)
        .worldTransform.multiply(tr)
    }

    // Scales following painter submissions uniformly.
    internal mtd scaleTransformImpl(x: f32)
    {
        let tr = Transform2.createScale(x, x, 0, 0)
        .worldTransform.multiply(tr)
    }

    // Restores the identity world transform.
    internal mtd resetTransformImpl()
    {
        .worldTransform.setIdentity()
        .modelMatrix.setIdentity()
    }

    // Uploads projection and model matrices for the current target.
    //
    // `mvp` and `mdl` are uniform locations in the active shader.
    internal mtd computeMatrices(mvp, mdl: ShaderParamHandle)
    {
        let {width, height} = .targetSizeImpl()

        // View, ortho projection
        .orthoMatrix = ortho(cast(f32, height), 0, 0, cast(f32, width), 0, 1.0)
        glUniformMatrix4fv(cast(GLint, mvp), 1, GL_FALSE, ref .orthoMatrix.m[0, 0])
        glViewport(0, 0, width, height)

        // Draw matrix
        .buildModelMatrix(Transform2.Identity)
        glUniformMatrix4fv(cast(GLint, mdl), 1, GL_FALSE, ref .modelMatrix.m[0, 0])
    }

    private mtd executeCommand(dc: *Painter, cmd: Pixel.Command, cmdIdx: u64) fail
    {
        switch cmd.op
        {
        case .SetBlendingMode:
            let params = ref cmd.blendingMode
            .setBlendingMode(params.mode)

        case .Clear:
            .zeroStrokeAlpha = {}
            let params       = ref cmd.clear
            let {a, r, g, b} = params.color.toArgbF32()
            if .clipMaskWriting and .clipMaskIndex >= 0
            {
                .markClipMaskDirty(.scissorOn ? .scissorBox : .targetRect())
            }

            .prepareFramebufferTouch()
            glClearColor(r, g, b, a)
            glClear(GL_COLOR_BUFFER_BIT | GL_STENCIL_BUFFER_BIT)

        case .ColorMask:
            .setColorMask(cmd.colorMask)

        case .Transform:
            let params = ref cmd.transform
            .buildModelMatrix(params.tr)
            let curShader = unwrap .curShader
            glUniformMatrix4fv(cast(GLint, curShader.mdl), 1, GL_FALSE, ref .modelMatrix.m[0, 0])

        case .StartClippingRegion:
            .zeroStrokeAlpha = {}

            // A region is coverage, so it is drawn into a mask the size of the target rather than
            // into the one-bit stencil, and it starts empty: what the previous start/end pair
            // wrote must not leak into it. The mask shares the target's projection and scissor,
            // so a fragment lands on the same device pixel in both. Clear the previous writes
            // even where they extend past the scissor of the next region.
            let {width, height} = .targetSizeImpl()
            .clipMaskIndex   = try .clipMaskFor(width, height)
            .clipMaskWriting = true
            .clipMaskOn      = false
            let mask = ref .clipMasks[cast(u64, .clipMaskIndex)]

            // The shader still declares the mask sampler while writing coverage. Leaving the
            // destination bound there creates a texture feedback loop, even when a uniform
            // branch skips the lookup. Only EndClippingRegion exposes the finished mask again.
            .setActiveTexture(GL_TEXTURE5)
            glBindTexture(GL_TEXTURE_2D, .whiteTexture)
            .setActiveTexture(GL_TEXTURE0)
            glBindFramebuffer(GL_FRAMEBUFFER, mask.framebuffer)
            glViewport(0, 0, width, height)
            glColorMask(GL_TRUE, GL_TRUE, GL_TRUE, GL_TRUE)
            if not mask.dirty.isEmpty()
            {
                let savedOn  = .scissorOn
                let savedBox = .scissorBox
                if mask.dirty == .targetRect()
                {
                    .clearScissor()
                }
                else
                {
                    .applyScissor(mask.dirty)
                }

                glClearColor(0, 0, 0, 0)
                glClear(GL_COLOR_BUFFER_BIT)
                mask.dirty = {}
                if savedOn
                {
                    .applyScissor(savedBox)
                }
                else
                {
                    .clearScissor()
                }
            }

            .applyClipMaskMode(cmd.clippingRegion.mode)
            .uploadClipMaskState()

        case .SetClippingRegionMode:
            .applyClipMaskMode(cmd.clippingRegion.mode)

        case .EndClippingRegion:
            .zeroStrokeAlpha = {}
            .clipMaskWriting = false
            .clipMaskOn      = true
            .rebindCurrentTarget()
            .setColorMask(.colorMask)
            .setBlendingMode(.blendingMode)
            let mask = .clipMasks[cast(u64, .clipMaskIndex)]
            .setActiveTexture(GL_TEXTURE5)
            glBindTexture(GL_TEXTURE_2D, mask.texture)
            .setActiveTexture(GL_TEXTURE0)
            .uploadClipMaskState()

        case .ResetClippingRegion:
            .clipMaskOn = false
            .uploadClipMaskState()

        case .SetClippingRect:
            let params = ref cmd.clippingRect

            // Painter clip rectangles are logical; the scissor works in framebuffer
            // pixels. Round the scaled edges so neighbouring clips stay watertight.
            //
            // The vertical flip reads the height of the target bound right now, not the one the
            // submission started on: a stream that binds a layer part-way through keeps clipping,
            // and a layer is almost always shorter than the surface, so a stale height puts the
            // scissor entirely outside the framebuffer and drops every fragment of the layer.
            let k  = .contentScale
            let x0 = Math.round(params.rect.x * k)
            let y0 = Math.round(params.rect.y * k)
            let x1 = Math.round(params.rect.right() * k)
            let y1 = Math.round(params.rect.bottom() * k)
            .applyScissor(Math.Rectangle{x0, y0, x1 - x0, y1 - y0})

        case .ResetClippingRect:
            .clearScissor()

        case .StartNoOverlap:
            .overlapMode = true

        case .StopNoOverlap:
            .overlapMode = false
            .setBlendingMode(.blendingMode)

        case .DrawScanFill, .DrawScanClip:
            fail RenderResourceError{"a CPU scan path must be submitted to its CPU renderer"}

        case .DrawTriangles:
            let params = ref cmd.drawTriangles
            if .clipMaskWriting and .clipMaskIndex >= 0
            {
                let clip = .scissorOn ? .scissorBox : .targetRect()
                .markClipMaskDirty(.clipMaskDrawBounds(params, clip))
            }

            var restoreAAShader   = false
            let canUseSimplePaint = params.fullCoverageRect or
                                    (params.fullCoverageTexture and .paintType0 == .Texture)
            if .curShader == ref .shaderAA and
               canUseSimplePaint and
               (.blendingMode == .Alpha or (.blendingMode == .Copy and params.fullCoverageRect)) and
               not .clipMaskOn and
               not .clipMaskWriting and
               not .overlapMode and
               not .alphaReplay
            {
                .selectProgram(ref .shaderSimple)
                .setSimplePaintUniforms()
                restoreAAShader = true
            }

            if not .overlapMode
            {
                if .colorMask.a or .alphaReplay
                {
                    .zeroStrokeAlpha = {}
                }

                // An advanced equation weighs the backdrop by the destination alpha. When the
                // painter is not writing alpha, that plane is scratch â€” the window's is never
                // written at all â€” and a backdrop read as transparent lets the source replace it:
                // a black shadow multiplied onto a page came out as an opaque black block. The
                // stored colour is the backdrop, opaque by definition, so its alpha is set to one
                // where this batch can reach before the equation reads it.
                if .blendingMode.usesAdvancedBlending() and not .colorMask.a and not .alphaReplay
                {
                    .makeBackdropOpaque(params.bbMin, params.bbMax)
                }

                if .advancedBarrierActive
                {
                    // A non-coherent pass may touch each sample only once, including through
                    // standard blending. Painter batches can contain overlapping geometry, so
                    // isolate every primitive rather than only every recorded draw command.
                    for var start = params.start; start < params.start + params.count; start += 3
                    {
                        .prepareFramebufferTouch()
                        glDrawArrays(GL_TRIANGLES, cast(GLint, start), 3)
                    }
                }
                else
                {
                    .prepareFramebufferTouch()
                    glDrawArrays(GL_TRIANGLES, cast(GLint, params.start), cast(GLsizei, params.count))
                }
            }
            else
            {
                .prepareFramebufferTouch()

                // Reset scratch alpha over the batch's bounds. The two passes of a solid stroke
                // leave alpha zero there, so subsequent strokes can reuse that cleared area.
                let savedOn   = .scissorOn
                let savedBox  = .scissorBox
                let unbounded = savedOn ? savedBox : .targetRect()
                let narrowed  = .narrowScissorToBatch(params.bbMin, params.bbMax)
                let bounded   = .scissorOn ? .scissorBox : unbounded
                let canReuse  = .curShader == ref .shaderAA and
                                .paintType0 == .SolidColor and
                                not .clipMaskWriting and
                                not .alphaReplay
                let needsClear = not canReuse or not .zeroStrokeAlpha.contains(bounded)

                .blendStateValid = false
                glColorMask(GL_FALSE, GL_FALSE, GL_FALSE, GL_TRUE)
                if needsClear
                {
                    glClearColor(0, 0, 0, 0)
                    glClear(GL_COLOR_BUFFER_BIT)
                }

                .countScratchClear(needsClear ? bounded : Math.Rectangle{}, unbounded)
                if not canReuse
                {
                    .zeroStrokeAlpha = {}
                }
                else if needsClear and bounded.area() > .zeroStrokeAlpha.area()
                {
                    .zeroStrokeAlpha = bounded
                }

                // First we mark the alpha buffer with the 'maximum' alpha to paint.
                // If a pixel is drawn twice because of overlapping, we will have the 'most opaque'.
                // The source factor is one: weighting the source alpha by itself would store the
                // coverage squared, and the draw pass below would then light every antialiased
                // fringe and every translucent stroke by its own opacity a second time.
                glEnable(GL_BLEND)
                glBlendFunc(GL_ONE, GL_ZERO)
                glBlendEquation(GL_MAX)
                glDrawArrays(GL_TRIANGLES, cast(GLint, params.start), cast(GLsizei, params.count))

                // Then we use the stored alpha as the blend factor.
                // When a pixel is drawn once, the alpha value will be reset to 0, so this means that
                // the second overlapping pixel (if there's one) will not be written.
                glBlendFuncSeparate(GL_DST_ALPHA, GL_ONE_MINUS_DST_ALPHA, GL_ZERO, GL_ZERO)
                glBlendEquation(GL_FUNC_ADD)
                glColorMask(GL_TRUE, GL_TRUE, GL_TRUE, GL_TRUE)
                glDrawArrays(GL_TRIANGLES, cast(GLint, params.start), cast(GLsizei, params.count))
                .setColorMask(.colorMask)

                if narrowed
                {
                    if savedOn
                    {
                        .applyScissor(savedBox, alreadyEnabled: true)
                    }
                    else
                    {
                        .clearScissor()
                    }
                }
            }

            if restoreAAShader
            {
                .selectProgram(ref .shaderAA)
            }

        case .StartFont:
            .selectProgram(ref .shaderFont)

        case .StartMsdfFont:
            .selectProgram(ref .shaderFontMsdf)

        case .EndFont:
            .selectProgram(ref .shaderAA)

        case .BindTextureFont:
            let params = ref cmd.textureFont
            let cache  = params.font.cache

            let isDF = cache.renderMode.isDistanceField()
            .setActiveTexture(GL_TEXTURE1)
            let texture = cache.atlases[params.atlasIndex].texture.handle
            glBindTexture(GL_TEXTURE_2D, cast(GLuint, texture))
            let sampler = .textureSamplers[isDF ? 5 : 4]
            if not .boundSampler1Valid or .boundSampler1 != sampler
            {
                glBindSampler(1, sampler)
                .boundSampler1      = sampler
                .boundSampler1Valid = true
            }

        case .ResetTextureFont:
            .setActiveTexture(GL_TEXTURE1)
            glBindTexture(GL_TEXTURE_2D, .whiteTexture)

        case .UpdateFont:
            let cache = cmd.font.fontRef.cache

            let isDF = cache.renderMode.isDistanceField()
            let magF = isDF ? GL_LINEAR : GL_NEAREST
            let minF = isDF ? GL_LINEAR : GL_NEAREST
            .setActiveTexture(GL_TEXTURE1)
            let bpp = cache.renderMode.bytesPerPixel()
            let fmt = bpp == 1 ? GL_RED : (bpp == 4 ? GL_RGBA : GL_RGB)
            for ref atlas in cache.atlases
            {
                if not atlas.dirty
                {
                    continue
                }

                defer #fail .removeTextureImpl(ref atlas.texture)

                let isNew = atlas.texture.handle == InvalidTextureHandle

                var textureID: GLuint
                if isNew
                {
                    glGenTextures(1, ref textureID)
                }
                else
                {
                    textureID = cast(GLuint, atlas.texture.handle)
                }

                let textureNameError = glGetError()
                if not textureID or textureNameError != GL_NO_ERROR
                {
                    fail RenderResourceError{"OpenGL cannot allocate a glyph atlas"}
                }

                atlas.texture.attach(cast(TextureHandle, textureID), atlas.bytesPerPixel == 3 ? .RGB8 : .RGBA8, atlas.width / atlas.bytesPerPixel, atlas.height, .generation)

                // An atlas keeps fixed dimensions for its whole life, so allocate the
                // texture storage once and stream new glyphs in with glTexSubImage2D.
                // Re-uploading with glTexImage2D every time a glyph is appended forces
                // the driver to reallocate and synchronize, which stalls the frame and
                // is felt as a series of hitches while a font warms up its glyphs.
                glBindTexture(GL_TEXTURE_2D, textureID)
                glPixelStorei(GL_UNPACK_ALIGNMENT, 1)

                if isNew
                {
                    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_S, GL_CLAMP_TO_EDGE)
                    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_T, GL_CLAMP_TO_EDGE)
                    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MAG_FILTER, magF)
                    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MIN_FILTER, minF)
                    glTexImage2D(GL_TEXTURE_2D, 0, fmt, cast(GLsizei, atlas.texture.width), cast(GLsizei, atlas.texture.height), 0, fmt, GL_UNSIGNED_BYTE, atlas.data.buffer)
                    if glGetError() != GL_NO_ERROR
                    {
                        fail RenderResourceError{"OpenGL cannot initialize a glyph atlas"}
                    }
                }
                else
                {
                    // New glyphs occupy only a small part of an existing page. Keep the atlas
                    // row stride while uploading its changed rectangle, then restore unpack
                    // state so ordinary image uploads still read tightly packed rows.
                    let pixels = atlas.data.buffer + cast(u64, atlas.dirtyMinY) * atlas.width + atlas.dirtyMinX * bpp
                    glPixelStorei(GL_UNPACK_ROW_LENGTH, cast(GLint, atlas.texture.width))
                    glTexSubImage2D(GL_TEXTURE_2D, 0, cast(GLint, atlas.dirtyMinX), cast(GLint, atlas.dirtyMinY), cast(GLsizei, (atlas.dirtyMaxX - atlas.dirtyMinX)), cast(GLsizei, (atlas.dirtyMaxY - atlas.dirtyMinY)), fmt, GL_UNSIGNED_BYTE, pixels)
                    if glGetError() != GL_NO_ERROR
                    {
                        fail RenderResourceError{"OpenGL cannot update a glyph atlas"}
                    }

                    glPixelStorei(GL_UNPACK_ROW_LENGTH, 0)
                }

                if glGetError() != GL_NO_ERROR
                {
                    fail RenderResourceError{"OpenGL cannot update a glyph atlas"}
                }

                atlas.dirty = false
            }

            cache.dirty = false

        case .ResetTexture0:
            .paintType0         = .SolidColor
            .paintUVMode        = .Fill
            .paintInterpolation = .Pixel
            .paintTextureW      = 0
            .paintTextureH      = 0
            .paintTextureFlipY  = 0
            if .planarPrevShader
            {
                .setShader(.planarPrevShader)
                .planarPrevShader = null
            }

            let curShader = unwrap .curShader
            glUniform1f(cast(GLint, curShader.paintType), cast(GLfloat, cast(u32, BrushType.SolidColor)))
            glUniform1f(cast(GLint, curShader.uvMode), cast(GLfloat, cast(u32, UVMode.Fill)))
            glUniform1f(cast(GLint, curShader.interpolationMode), cast(GLfloat, cast(u32, InterpolationMode.Pixel)))
            glUniform1i(cast(GLint, curShader.gradientCount), 0)
            .setActiveTexture(GL_TEXTURE0)
            glBindTexture(GL_TEXTURE_2D, .whiteTexture)

        case .BindTexture0:
            let params = ref cmd.texture0
            .paintType0              = params.type
            .paintBoundRect          = params.boundRect
            .paintTextureRect        = params.textureRect
            .paintTexturePixelBounds = params.texturePixelBounds
            .paintUVMode             = params.uvMode
            .paintInterpolation      = params.interpolationMode
            .paintTextureW           = cast(f32, params.texture.width)
            .paintTextureH           = cast(f32, params.texture.height)
            let textureCurrent = params.type == .Texture and params.texture.isValid()

            // A planar picture is several textures and its own program. Selecting it here, from the
            // format the texture carries, is what lets it travel through the ordinary texture
            // path: nothing above this line knows the difference. Check the device generation
            // before looking up auxiliary planes: a stale handle may match an old or reused name.
            let planarPlanes = textureCurrent and not params.texture.pixelFormat.isPacked() ? .chromaPlanes.tryFind(params.texture.handle) : null
            if planarPlanes
            {
                if not .planarPrevShader
                {
                    .planarPrevShader = .curShader
                }

                .setActiveTexture(GL_TEXTURE3)
                glBindTexture(GL_TEXTURE_2D, planarPlanes.value.chromaB)
                .setActiveTexture(GL_TEXTURE4)
                glBindTexture(GL_TEXTURE_2D, planarPlanes.value.chromaR)
                .setActiveTexture(GL_TEXTURE6)
                glBindTexture(GL_TEXTURE_2D, planarPlanes.value.hasAlpha ? planarPlanes.value.alpha : .whiteTexture)
                .setShader(ref .shaderYuv)
                let factors = ref planarPlanes.value.factors
                glUniform4f(cast(GLint, .shaderYuv.lumaRed),
                            cast(GLfloat, factors.lumaOffset),
                            cast(GLfloat, factors.lumaScale),
                            cast(GLfloat, factors.redCr),
                            cast(GLfloat, factors.blueCb))
                glUniform4f(cast(GLint, .shaderYuv.green),
                            cast(GLfloat, factors.greenCb),
                            cast(GLfloat, factors.greenCr),
                            cast(GLfloat, factors.sideLuma),
                            cast(GLfloat, factors.sideBias))
            }
            else if .planarPrevShader
            {
                .setShader(.planarPrevShader)
                .planarPrevShader = null
            }

            let curShader = unwrap .curShader
            glUniform4fv(cast(GLint, curShader.boundRect), 1, ref params.boundRect.x)
            glUniform4fv(cast(GLint, curShader.textureRect), 1, ref params.textureRect.x)
            glUniform4fv(cast(GLint, curShader.texturePixelBounds), 1, ref params.texturePixelBounds.x)
            glUniform1f(cast(GLint, curShader.uvMode), cast(GLfloat, params.uvMode))

            // At a fractional content scale, pixel sampling switches to the sharp
            // bilinear shader path (uniform value 2): texel edges keep one device
            // pixel of smoothing instead of dropping texels or smearing borders.
            var interpol = cast(GLfloat, params.interpolationMode)
            if params.interpolationMode == .Pixel and .contentScale != 1
            {
                interpol = 2.0
            }

            glUniform1f(cast(GLint, curShader.interpolationMode), interpol)
            glUniform1f(cast(GLint, curShader.paintType), cast(GLfloat, cast(u32, params.type)))
            .paintTextureFlipY = textureCurrent and .topDownTextures.contains(params.texture.handle) ? 1 : 0
            glUniform1f(cast(GLint, curShader.textureFlipY), .paintTextureFlipY)
            .setActiveTexture(GL_TEXTURE0)

            switch #complete params.type
            {
            case .SolidColor:
                glBindTexture(GL_TEXTURE_2D, .whiteTexture)
                glUniform1i(cast(GLint, curShader.gradientCount), 0)

            case .Texture:

                // A texture of a lost device names nothing in this context, or someone else's
                // storage once the name is reused: draw nothing rather than the wrong picture.
                let lost = params.texture.handle != InvalidTextureHandle and not textureCurrent
                glBindTexture(GL_TEXTURE_2D, lost ? .clearTexture : cast(GLuint, params.texture.handle))
                glUniform1f(cast(GLint, curShader.textureW), cast(GLfloat, params.texture.width))
                glUniform1f(cast(GLint, curShader.textureH), cast(GLfloat, params.texture.height))
                glUniform1i(cast(GLint, curShader.gradientCount), 0)

            case .Hatch:
                glBindTexture(GL_TEXTURE_2D, .hatchTextures[params.hatch])
                glUniform1i(cast(GLint, curShader.gradientCount), 0)

            case .LinearGradient, .RadialGradient, .SweepGradient:
                glBindTexture(GL_TEXTURE_2D, .whiteTexture)
                glUniform1f(cast(GLint, curShader.gradientSpread), cast(GLfloat, cast(u32, params.gradientSpread)))
                glUniform2f(cast(GLint, curShader.gradientStart), cast(GLfloat, params.gradientStart.x), cast(GLfloat, params.gradientStart.y))
                glUniform2f(cast(GLint, curShader.gradientEnd), cast(GLfloat, params.gradientEnd.x), cast(GLfloat, params.gradientEnd.y))
                let radial = params.radialTransform
                glUniform4f(cast(GLint, curShader.radialTransform), cast(GLfloat, radial.x), cast(GLfloat, radial.y), cast(GLfloat, radial.z), cast(GLfloat, radial.w))
                let focus = params.radialFocus
                glUniform3f(cast(GLint, curShader.radialFocus), cast(GLfloat, focus.x), cast(GLfloat, focus.y), cast(GLfloat, focus.z))
                glUniform2f(cast(GLint, curShader.gradientRadius), cast(GLfloat, params.gradientRadius0), cast(GLfloat, params.gradientRadius1))
                glUniform2f(cast(GLint, curShader.gradientAngles), cast(GLfloat, params.gradientAngle0), cast(GLfloat, params.gradientAngle1))
                glUniform1i(cast(GLint, curShader.gradientCount), cast(GLint, params.gradientStopCount))

                let stops = Swag.makeSlice(dc.gradientStops.buffer + params.gradientStopStart, params.gradientStopCount)
                if params.gradientStopCount <= 8
                {
                    glUniform1i(cast(GLint, curShader.gradientTextureEnabled), 0)
                    var offsets: [8] f32
                    var colors:  [8] Vector4
                    for i in params.gradientStopCount
                    {
                        offsets[i] = stops[i].offset
                        colors[i]  = stops[i].color.toVector4()
                    }

                    if params.gradientStopCount
                    {
                        glUniform1fv(cast(GLint, curShader.gradientOffsets), cast(GLsizei, params.gradientStopCount), ref offsets[0])
                        glUniform4fv(cast(GLint, curShader.gradientColors), cast(GLsizei, params.gradientStopCount), ref colors[0].x)
                    }
                }
                else
                {
                    glUniform1i(cast(GLint, curShader.gradientTextureEnabled), 1)
                    glUniform1i(cast(GLint, curShader.gradientTexture), 2)

                    if .gradientTextureCapacity < params.gradientStopCount
                    {
                        let newCapacity = Math.max(.gradientTextureCapacity * 2, params.gradientStopCount)
                        .gradientUploadValid = false
                        .setActiveTexture(GL_TEXTURE2)
                        glBindTexture(GL_TEXTURE_2D, .gradientTexture)
                        glTexImage2D(GL_TEXTURE_2D, 0, GL_RGBA32F, cast(GLsizei, newCapacity), 2, 0, GL_RGBA, GL_FLOAT, null)
                        if glGetError() != GL_NO_ERROR
                        {
                            fail RenderResourceError{"OpenGL cannot allocate gradient stops"}
                        }

                        .gradientTextureCapacity = newCapacity
                    }
                    else
                    {
                        .setActiveTexture(GL_TEXTURE2)
                        glBindTexture(GL_TEXTURE_2D, .gradientTexture)
                    }

                    var uploadStops = true
                    if .gradientUploadValid and
                       .gradientOffsetUpload.count == params.gradientStopCount and
                       .gradientColorUpload.count == params.gradientStopCount
                    {
                        uploadStops = false
                        for i in params.gradientStopCount
                        {
                            let uploaded = .gradientColorUpload[i]
                            let current  = stops[i].color.toVector4()
                            if .gradientOffsetUpload[i].x != stops[i].offset or
                               uploaded.x != current.x or
                               uploaded.y != current.y or
                               uploaded.z != current.z or
                               uploaded.w != current.w
                            {
                                uploadStops = true
                                break
                            }
                        }
                    }

                    if uploadStops
                    {
                        .gradientUploadValid = false
                        .gradientOffsetUpload.resize(params.gradientStopCount)
                        .gradientColorUpload.resize(params.gradientStopCount)
                        for i in params.gradientStopCount
                        {
                            .gradientOffsetUpload[i] = Vector4{stops[i].offset, 0, 0, 0}
                            .gradientColorUpload[i]  = stops[i].color.toVector4()
                        }

                        glTexSubImage2D(GL_TEXTURE_2D, 0, 0, 0, cast(GLsizei, params.gradientStopCount), 1, GL_RGBA, GL_FLOAT, .gradientOffsetUpload.buffer)
                        glTexSubImage2D(GL_TEXTURE_2D, 0, 0, 1, cast(GLsizei, params.gradientStopCount), 1, GL_RGBA, GL_FLOAT, .gradientColorUpload.buffer)
                    }

                    if glGetError() != GL_NO_ERROR
                    {
                        fail RenderResourceError{"OpenGL cannot upload gradient stops"}
                    }

                    if uploadStops
                    {
                        // Keep the cache valid only after both table rows reached the texture.
                        .gradientUploadValid = true
                    }

                    .setActiveTexture(GL_TEXTURE0)
                }
            }

            let wrapMode   = params.uvMode == .Tile ? 1_u64 : 0_u64
            let filterMode = params.interpolationMode == .Linear ? 1_u64 : 0_u64
            let sampler    = .textureSamplers[wrapMode * 2 + filterMode]
            if not .boundSampler0Valid or .boundSampler0 != sampler
            {
                glBindSampler(0, sampler)
                .boundSampler0      = sampler
                .boundSampler0Valid = true
            }

        case .ReleaseTexture:
            var texture = cmd.texture0.texture
            me.removeTextureImpl(ref texture)

        case .BindRenderTarget:
            .zeroStrokeAlpha = {}
            if not cmd.renderTgt.tgt.colorBuffer.isValid()
            {
                fail RenderResourceError{"OpenGL cannot allocate a painter render target"}
            }

            .bindRenderTargetImpl(cmd.renderTgt.tgt)
            let curRT = unwrap .curRT
            curRT.paintAlpha    = cmd.renderTgt.paintAlpha
            curRT.paintAlphaIdx = cmdIdx
            let curShader = unwrap .curShader
            .computeMatrices(curShader.mvp, curShader.mdl)

            // A layer has a space of its own: the region in force around it cuts the layer when
            // it is drawn, not the marks inside it.
            .stackClipMaskOn.add({index: .clipMaskIndex, on: .clipMaskOn})
            .clipMaskOn    = false
            .clipMaskIndex = -1
            .uploadClipMaskState()

        case .UnbindRenderTarget:
            .zeroStrokeAlpha = {}
            Swag.assert(.curRT != null)

            let curRT = .curRT
            if curRT.paintAlpha
            {
                // The clipping rectangles are replayed with the geometry: a mark the color pass
                // clipped would otherwise leave coverage with no color under it, a dark rim
                // wherever a clip cut a fractional edge. The layer starts without
                // one, and the clear has to reach the whole target.
                .clearScissor()
                .blendStateValid = false
                glEnable(GL_BLEND)
                glColorMask(GL_FALSE, GL_FALSE, GL_FALSE, GL_TRUE)
                glClearColor(0, 0, 0, 0)
                .prepareFramebufferTouch()
                glClear(GL_COLOR_BUFFER_BIT)
                glBlendFunc(GL_SRC_ALPHA, GL_ZERO)
                glBlendEquation(GL_MAX)

                .alphaReplay = true
                for var i = curRT.paintAlphaIdx; i < cmdIdx; i += 1
                {
                    let cmd1 = dc.commandBuffer[i]
                    switch cmd1.op
                    {
                    case .Transform, .StartFont, .StartMsdfFont, .EndFont, .ResetTexture0,
                         .BindTexture0, .ResetTextureFont, .BindTextureFont, .SetFontEffect,
                         .DrawTriangles, .SetClippingRect, .ResetClippingRect:
                        try .executeCommand(dc, cmd1, cast(u64, i))

                    default: break
                    }
                }

                .alphaReplay     = false
                .blendStateValid = false
                .setColorMask(.colorMask)
            }

            .unbindRenderTargetImpl()
            let curShader = unwrap .curShader
            .computeMatrices(curShader.mvp, curShader.mdl)
            if .stackClipMaskOn.count
            {
                let saved = .stackClipMaskOn.popBack()
                .clipMaskIndex = saved.index
                .clipMaskOn    = saved.on
                if saved.index >= 0
                {
                    let mask = .clipMasks[cast(u64, saved.index)]
                    .setActiveTexture(GL_TEXTURE5)
                    glBindTexture(GL_TEXTURE_2D, mask.texture)
                    .setActiveTexture(GL_TEXTURE0)
                }

                .uploadClipMaskState()
            }

        case .ReleaseRenderTarget:
            .releaseRenderTargetImpl(cmd.renderTgt.tgt)

        case .CaptureBackdrop:
            .zeroStrokeAlpha = {}
            let capture = ref cmd.backdropCapture
            if not capture.tgt.colorBuffer.isValid()
            {
                fail RenderResourceError{"OpenGL cannot allocate a backdrop render target"}
            }

            let size = .targetSizeImpl()
            let rect = capture.rect
            .prepareFramebufferTouch()
            glDisable(GL_SCISSOR_TEST)
            glBindFramebuffer(GL_DRAW_FRAMEBUFFER, cast(GLuint, capture.tgt.handle))
            glBlitFramebuffer(cast(GLint, rect.x), cast(GLint, (size.height - rect.bottom())), cast(GLint, rect.right()), cast(GLint, (size.height - rect.y)), 0, capture.tgt.colorBuffer.height - cast(GLint, rect.height), cast(GLint, rect.width), capture.tgt.colorBuffer.height, GL_COLOR_BUFFER_BIT, GL_NEAREST)
            .rebindCurrentTarget()
            if .scissorOn
            {
                var scissor = .scissorBox
                .applyScissor(scissor)
            }

        case .SetBackdropShader:
            let params = ref cmd.backdropPass
            .selectProgram(ref .shaderBackdrop)
            glUniform1i(cast(GLint, .shaderBackdrop.mode), params.mode)
            glUniform1f(cast(GLint, .shaderBackdrop.radius), params.radius)
            glUniform1f(cast(GLint, .shaderBackdrop.saturation), params.saturation)
            glUniform2f(cast(GLint, .shaderBackdrop.sourceSize), params.width, params.height)
            let tint = params.tint.toVector4()
            glUniform4f(cast(GLint, .shaderBackdrop.tint), tint.x, tint.y, tint.z, tint.w)

        case .SetDefaultShader:
            let params = ref cmd.defaultShader
            switch #complete params.id
            {
            case .Default:
                .selectProgram(ref .shaderAA)

            case .Simple:
                .selectProgram(ref .shaderSimple)

            case .Blur:
                .selectProgram(ref .shaderBlur)
                glUniform1i(cast(GLint, .shaderBlur.axis), params.axis)

                // The blur samples target texels; a logical radius must cover the
                // same on-screen extent whatever the content scale.
                glUniform1f(cast(GLint, .shaderBlur.radius), params.radius * .contentScale)

            case .Resolve:
                .selectProgram(ref .shaderResolve)
                glUniform1i(cast(GLint, .shaderResolve.factor), params.factor)
            }

        case .SetShader:
            let params = ref cmd.shader
            .selectProgram(params.shader)

        case .SetShaderParam:

            // Public handles may target a base uniform that `setShader` normally restores.
            .shaderUniformsValid = false
            let params = ref cmd.shaderParam
            switch params.type
            {
            case s32: glUniform1i(cast(GLint, params.param), params._s32)
            case f32: glUniform1f(cast(GLint, params.param), params._f32)
            default:  Swag.assert(false)
            }

        case .SetFontEffect:

            // Always emitted right after StartMsdfFont, so the MSDF font program is
            // the active one and these uniforms land on it.
            let p  = ref cmd.fontEffect
            let s  = ref .shaderFontMsdf
            let oc = p.outlineColor.toVector4()
            let gc = p.glowColor.toVector4()
            glUniform1f(cast(GLint, s.fxEnabled), p.enabled)
            glUniform1f(cast(GLint, s.fxFaceDilate), p.faceDilate)
            glUniform1f(cast(GLint, s.fxFaceSoftness), p.faceSoftness)
            glUniform1f(cast(GLint, s.fxOutlineWidth), p.outlineWidth)
            glUniform4fv(cast(GLint, s.fxOutlineColor), 1, ref oc.x)
            glUniform4fv(cast(GLint, s.fxGlowColor), 1, ref gc.x)
            glUniform1f(cast(GLint, s.fxGlowOffset), p.glowOffset)
            glUniform1f(cast(GLint, s.fxGlowInner), p.glowInner)
            glUniform1f(cast(GLint, s.fxGlowOuter), p.glowOuter)
            glUniform1f(cast(GLint, s.fxGlowPower), p.glowPower)
            glUniform1f(cast(GLint, s.fxBevel), p.bevel)
        }
    }

    // Executes a completed painter command stream.
    #[Swag.Trusted("What the commands release ended for its users when the painter recorded it")]
    internal mtd drawImpl(dc: *Painter) fail
        where ends me
    {
        // The GL context is public to callers between submissions. Forget this mirror at
        // the boundary, then elide redundant binds only while this command stream executes.
        .activeTextureValid   = false
        .activeTextureCaching = true
        defer
        {
            .activeTextureCaching = false
            .activeTextureValid   = false
        }

        .blendStateValid     = false
        .boundSampler0       = 0
        .boundSampler0Valid  = false
        .boundSampler1       = 0
        .boundSampler1Valid  = false
        .boundProgramValid   = false
        .shaderUniformsValid = false
        .zeroStrokeAlpha     = {}
        let previousTarget = .curRT
        let targetDepth    = .stackRT.count
        var nextCommand: u64
        defer #fail
        {
            // A failed stream still owns releases after the command that failed. Restore the
            // caller's target even when a nested layer or coverage-mask pass was interrupted.
            for cmd in dc.commandBuffer.toSlice()[nextCommand until dc.commandBuffer.count]
            {
                if Swag.kindOf(cmd.op) == .ReleaseRenderTarget
                {
                    .releaseRenderTargetImpl(cmd.renderTgt.tgt)
                }
                else if Swag.kindOf(cmd.op) == .ReleaseTexture
                {
                    var texture = cmd.texture0.texture
                    .removeTextureImpl(ref texture)
                }
            }

            .stackRT.resize(targetDepth)
            .curRT               = previousTarget
            .clipMaskOn          = false
            .clipMaskWriting     = false
            .alphaReplay         = false
            .overlapMode         = false
            .boundProgramValid   = false
            .shaderUniformsValid = false
            .stackClipMaskOn.clear()
            .rebindCurrentTarget()
            .clearScissor()
            while glGetError() != GL_NO_ERROR {}

            // The executed prefix and the releases in the unexecuted suffix have both been
            // handled. A later Painter.begin must not replay those releases.
            dc.markSubmitted()
        }

        // Attribute an earlier native error to the submission boundary, never to the next
        // allocation. It is reported to the caller, who must repaint before presenting.
        if glGetError() != GL_NO_ERROR
        {
            fail RenderResourceError{"OpenGL has an error before painter submission"}
        }

        if .curRT and not .curRT.colorBuffer.isValid()
        {
            fail RenderResourceError{"OpenGL cannot allocate the submission render target"}
        }

        var unpackBuffer, alignment, rowLength, skipRows, skipPixels: GLint
        glGetIntegerv(GL_PIXEL_UNPACK_BUFFER_BINDING, ref unpackBuffer)
        glGetIntegerv(GL_UNPACK_ALIGNMENT, ref alignment)
        glGetIntegerv(GL_UNPACK_ROW_LENGTH, ref rowLength)
        glGetIntegerv(GL_UNPACK_SKIP_ROWS, ref skipRows)
        glGetIntegerv(GL_UNPACK_SKIP_PIXELS, ref skipPixels)
        defer
        {
            glBindBuffer(GL_PIXEL_UNPACK_BUFFER, cast(GLuint, unpackBuffer))
            glPixelStorei(GL_UNPACK_ALIGNMENT, alignment)
            glPixelStorei(GL_UNPACK_ROW_LENGTH, rowLength)
            glPixelStorei(GL_UNPACK_SKIP_ROWS, skipRows)
            glPixelStorei(GL_UNPACK_SKIP_PIXELS, skipPixels)
        }

        glBindBuffer(GL_PIXEL_UNPACK_BUFFER, 0)
        glPixelStorei(GL_UNPACK_ALIGNMENT, 1)
        glPixelStorei(GL_UNPACK_ROW_LENGTH, 0)
        glPixelStorei(GL_UNPACK_SKIP_ROWS, 0)
        glPixelStorei(GL_UNPACK_SKIP_PIXELS, 0)
        let {width, height} = .targetSizeImpl()
        if width <= 0 or height <= 0
        {
            // A minimized drawable cannot consume drawing commands, but the stream still owns
            // resources queued for release. Process those before the interface marks it handled.
            for cmd in dc.commandBuffer
            {
                if cmd.op is .ReleaseRenderTarget
                {
                    .releaseRenderTargetImpl(cmd.renderTgt.tgt)
                }
                else if cmd.op is .ReleaseTexture
                {
                    var texture = cmd.texture0.texture
                    .removeTextureImpl(ref texture)
                }
            }

            return
        }

        // The stream's logical-to-device factor drives the model matrix, the
        // scissor, and blur radii for the whole submission.
        .contentScale = dc.contentScale()

        glBindBuffer(GL_ARRAY_BUFFER, .vertexbuffer)

        // The vertex stream is rebuilt for every frame. Allocate and upload it in one call;
        // GL_STREAM_DRAW describes its one-upload, one-draw lifetime.
        let byteSize = dc.vertexBuffer.count * #sizeof(VertexLayout)
        glBufferData(GL_ARRAY_BUFFER, byteSize, dc.vertexBuffer.buffer, GL_STREAM_DRAW)
        if glGetError() != GL_NO_ERROR
        {
            fail RenderResourceError{"OpenGL cannot upload the vertex stream"}
        }

        // Default shader; a planar picture drawn last in the previous submission no longer
        // holds a program to restore.
        .selectProgram(ref .shaderAA)
        let curShader = unwrap .curShader
        .computeMatrices(curShader.mvp, curShader.mdl)

        // Default state
        .clearScissor()
        .clipMaskOn      = false
        .clipMaskWriting = false
        .stackClipMaskOn.clear()
        .uploadClipMaskState()
        glDisable(GL_STENCIL_TEST)
        glDisable(GL_DEPTH_TEST)
        glClearStencil(0)
        glStencilMask(0xFF)
        glDepthMask(GL_FALSE)

        .setActiveTexture(GL_TEXTURE0)
        glBindTexture(GL_TEXTURE_2D, .whiteTexture)
        .setActiveTexture(GL_TEXTURE1)
        glBindTexture(GL_TEXTURE_2D, .whiteTexture)
        .setBlendingMode(BlendingMode.Alpha)
        .setColorMask({true, true, true, false})

        for cmd, cmdIdx in dc.commandBuffer
        {
            if not (cmd.op is .EndFont and .fontProgramContinues(dc.commandBuffer.toSlice(), cmdIdx + 1))
            {
                try .executeCommand(dc, cmd, cmdIdx)
            }

            nextCommand = cmdIdx + 1
        }

        if glGetError() != GL_NO_ERROR
        {
            fail RenderResourceError{"OpenGL cannot complete the painter commands"}
        }

        .finishAdvancedBlendPass()
        .boundProgramValid   = false
        .shaderUniformsValid = false
    }

    // Consecutive runs can retain their font program across positioning and scissor changes.
    // None of those commands draws, and the next run sees the same model matrix and clip.
    private mtd fontProgramContinues(commands: [..] const Command, start: u64)->bool
    {
        if .planarPrevShader or (.curShader != ref .shaderFont and .curShader != ref .shaderFontMsdf)
        {
            return false
        }

        for index in start until commands.count
        {
            switch commands[index].op
            {
            case .Transform, .SetClippingRect, .ResetClippingRect, .ColorMask: continue
            case .StartFont:     return .curShader == ref .shaderFont
            case .StartMsdfFont: return .curShader == ref .shaderFontMsdf
            default:             return false
            }
        }

        return false
    }

    // Mirrors the active texture-0 paint on the simple program after a temporary shader switch.
    private mtd setSimplePaintUniforms()
    {
        let shader = ref .shaderSimple
        glUniform4fv(cast(GLint, shader.boundRect), 1, ref .paintBoundRect.x)
        glUniform4fv(cast(GLint, shader.textureRect), 1, ref .paintTextureRect.x)
        glUniform4fv(cast(GLint, shader.texturePixelBounds), 1, ref .paintTexturePixelBounds.x)
        glUniform1f(cast(GLint, shader.uvMode), cast(GLfloat, cast(u32, .paintUVMode)))

        var interpolation = cast(GLfloat, cast(u32, .paintInterpolation))
        if .paintInterpolation == .Pixel and .contentScale != 1
        {
            interpolation = 2.0
        }

        glUniform1f(cast(GLint, shader.interpolationMode), interpolation)
        glUniform1f(cast(GLint, shader.paintType), cast(GLfloat, cast(u32, .paintType0)))
        glUniform1f(cast(GLint, shader.textureFlipY), .paintTextureFlipY)
        glUniform1i(cast(GLint, shader.gradientCount), 0)
        if .paintType0 == .Texture
        {
            glUniform1f(cast(GLint, shader.textureW), .paintTextureW)
            glUniform1f(cast(GLint, shader.textureH), .paintTextureH)
        }
    }

    // Makes `shader` the program of the commands that follow, as a painter command asks.
    //
    // A planar texture swaps in its own program and restores the displaced one when the next
    // texture is bound; a program chosen after it supersedes that restore. Otherwise the reset
    // that follows a font program's start would bring back the program the picture displaced,
    // and the glyphs would be drawn by it: text right after a video frame came out as raw,
    // blurred distance fields.
    mtd selectProgram(shader: maybe *ShaderBase)
        where .curShader keeps shader
    {
        .planarPrevShader = null
        .setShader(shader)
    }

    // Makes `shader` the current OpenGL program, or the built-in antialiased program when `null`.
    //
    // The matrices, blending, and clipping uniforms of the program are refreshed.
    mtd setShader(shader: maybe *ShaderBase = null)
        where .curShader keeps shader
    {
        let targetShader    = shader orelse ref .shaderAA
        let program         = cast(GLuint, targetShader.handle)
        let uniformsCurrent = .boundProgramValid and
                              .boundProgram == program and
                              .shaderUniformsValid and
                              .curShader == targetShader
        .curShader = targetShader
        .bindProgram(program)
        if uniformsCurrent
        {
            return
        }

        glUniformMatrix4fv(cast(GLint, .curShader.mvp), 1, GL_FALSE, ref .orthoMatrix.m[0, 0])
        glUniformMatrix4fv(cast(GLint, .curShader.mdl), 1, GL_FALSE, ref .modelMatrix.m[0, 0])

        // Uniforms are per program: the incoming program's copyMode may be stale from an
        // earlier frame, so realign it with the current blending mode; see setBlendingMode.
        glUniform1i(cast(GLint, .curShader.copyMode), cast(GLint, (.blendingMode == .Copy)))
        glUniform1i(cast(GLint, .curShader.premultiplyBlendSource), cast(GLint, (.usesKhrAdvancedBlending() and .blendingMode.usesAdvancedBlending())))
        .uploadClipMaskState()
        .shaderUniformsValid = true
    }

    // The caller can change OpenGL state between painter submissions, so the active program is
    // unknown at each stream boundary. Within a stream, consecutive shader selections often use
    // the same program while refreshing uniforms; avoid rebinding that program without skipping
    // the uniform updates performed by `setShader`.
    private mtd bindProgram(program: GLuint)
    {
        if not .boundProgramValid or .boundProgram != program
        {
            glUseProgram(program)
            .boundProgram      = program
            .boundProgramValid = true
        }
    }

    // Returns the clipping mask matching a target size, creating it the first time.
    //
    // A mask is one coverage channel per device pixel, drawn under the target's own projection,
    // so it has to be exactly the target's size; a window and the layers inside it each get one.
    // Only a handful are alive at once â€” the surface and the layers open over it â€” while a border
    // drag walks a whole path of target sizes, so the cache is bounded and gives its least
    // recently used entry back rather than keeping a full-target texture for every size the
    // window ever passed through. The mask in force is never the one reused: the region being
    // drawn still samples it.
    private mtd clipMaskFor(width, height: s32)->s32 fail
    {
        .clipMaskClock += 1

        for ref mask, index in .clipMasks where mask.width == width and
                                                mask.height == height and
                                                not .clipMaskIndexIsSuspended(cast(s32, index))
        {
            mask.lastUse = .clipMaskClock
            return cast(s32, index)
        }

        var reuse = -1_s32
        if .clipMasks.count >= MaxClipMasks
        {
            var oldest = Swag.U64.Max
            for mask, index in .clipMasks where cast(s32, index) != .clipMaskIndex and
                                                not .clipMaskIndexIsSuspended(cast(s32, index)) and
                                                mask.lastUse < oldest
            {
                oldest = mask.lastUse
                reuse  = cast(s32, index)
            }

            if reuse < 0
            {
                fail RenderResourceError{"OpenGL cannot allocate a clipping mask while all cached masks are in use"}
            }
        }

        // The texture is created on the mask's own unit, so the paint texture bound on unit zero
        // stays what the next batch expects to sample.
        var mask: ClipMask
        mask.width   = width
        mask.height  = height
        mask.lastUse = .clipMaskClock
        mask.dirty   = {0, 0, cast(f32, width), cast(f32, height)}
        .setActiveTexture(GL_TEXTURE5)
        mask.texture = .createPlaneTexture(width, height)
        .setActiveTexture(GL_TEXTURE0)
        if not mask.texture
        {
            fail RenderResourceError{"OpenGL cannot allocate a clipping mask"}
        }

        glGenFramebuffers(1, ref mask.framebuffer)
        let framebufferNameError = glGetError()
        if not mask.framebuffer or framebufferNameError != GL_NO_ERROR
        {
            .releaseClipMask(ref mask)
            fail RenderResourceError{"OpenGL cannot allocate a clipping framebuffer"}
        }

        glBindFramebuffer(GL_FRAMEBUFFER, mask.framebuffer)
        glFramebufferTexture2D(GL_FRAMEBUFFER, GL_COLOR_ATTACHMENT0, GL_TEXTURE_2D, mask.texture, 0)
        let status = glCheckFramebufferStatus(GL_FRAMEBUFFER)
        let attachmentError = glGetError()
        if status != GL_FRAMEBUFFER_COMPLETE or attachmentError != GL_NO_ERROR
        {
            .releaseClipMask(ref mask)
            fail RenderResourceError{"OpenGL cannot complete a clipping framebuffer"}
        }

        if reuse >= 0
        {
            .releaseClipMask(ref .clipMasks[cast(u64, reuse)])
            .clipMasks[cast(u64, reuse)] = mask
            return reuse
        }

        .clipMasks.add(mask)
        return cast(s32, (.clipMasks.count - 1))
    }

    private mtd clipMaskIndexIsSuspended(index: s32)->bool
    {
        for saved in .stackClipMaskOn where saved.index == index
        {
            return true
        }

        return false
    }

    // Hands every coverage mask back to the graphics context.
    //
    // Their framebuffers are named by an extension entry point, so this belongs where the context
    // is still current â€” beside the glyph atlases, on the way out of the last context â€” and not in
    // the drop of a renderer that no longer has one.
    internal mtd releaseClipMasks()
    {
        for ref mask in .clipMasks
        {
            .releaseClipMask(mask)
        }

        .clipMasks.clear()
        .clipMaskIndex = -1
    }

    // Hands one mask's framebuffer and texture back to the graphics context.
    private mtd releaseClipMask(mask: *ClipMask)
    {
        if mask.framebuffer
        {
            glDeleteFramebuffers(1, ref mask.framebuffer)
        }

        if mask.texture
        {
            glDeleteTextures(1, ref mask.texture)
        }

        deref mask = {}
    }

    // Binds the framebuffer of the target in force again, after a detour through a mask.
    private mtd rebindCurrentTarget()
    {
        if .curRT
        {
            let curRT = .curRT
            glBindFramebuffer(GL_FRAMEBUFFER, cast(GLuint, curRT.handle))
            glViewport(0, 0, curRT.colorBuffer.width, curRT.colorBuffer.height)
            return
        }

        glBindFramebuffer(GL_FRAMEBUFFER, 0)
        glViewport(0, 0, .curRC.width, .curRC.height)
    }

    // Sets the blend that folds newly drawn coverage into the mask under `mode`.
    //
    // The fragment program writes its coverage in every channel while a region is being written,
    // so adding keeps the most covered of overlapping shapes and clearing keeps what they leave.
    private mtd applyClipMaskMode(mode: ClippingMode)
    {
        .blendStateValid = false
        glEnable(GL_BLEND)
        switch #complete mode
        {
        case .Set:
            glBlendFunc(GL_ONE, GL_ONE)
            glBlendEquation(GL_MAX)

        case .Clear:
            glBlendFunc(GL_ZERO, GL_ONE_MINUS_SRC_COLOR)
            glBlendEquation(GL_FUNC_ADD)
        }
    }

    // Uploads the region state to the active program, which holds it per program.
    private mtd uploadClipMaskState()
    {
        if not .curShader
        {
            return
        }

        let curShader = .curShader

        var mode = 0
        if .clipMaskWriting
        {
            mode = 2
        }
        else if .clipMaskOn
        {
            mode = 1
        }

        glUniform1i(cast(GLint, curShader.clipMaskMode), cast(GLint, mode))
        if .clipMaskIndex >= 0
        {
            let mask = .clipMasks[cast(u64, .clipMaskIndex)]
            glUniform2f(cast(GLint, curShader.clipMaskSize), cast(GLfloat, mask.width), cast(GLfloat, mask.height))
        }
    }

    // Acquires a pooled render target at least as large as the requested size.
    //
    // Return it with [[Pixel.RenderOgl.releaseRenderTarget]].
    internal mtd acquireRenderTargetImpl(width, height: s32)->*RenderTarget
    {
        Swag.assert(width > 0 and height > 0)

        // Small buckets absorb resize jitter without doubling each full-window dimension.
        let bucketWidth  = RenderTarget.pooledExtent(width)
        let bucketHeight = RenderTarget.pooledExtent(height)
        if not bucketWidth or not bucketHeight
        {
            let result = Memory.new!{RenderTarget}()
            result.clear()
            return result
        }

        for rt, i in .stackReleasedRT
        {
            let r = unwrap rt
            if r.colorBuffer.width == bucketWidth and r.colorBuffer.height == bucketHeight
            {
                .stackReleasedRT.removeAt(i)
                return r
            }
        }

        var rt = Memory.new!{RenderTarget}()
        deref rt = .createRenderTargetImpl(cast(s32, bucketWidth), cast(s32, bucketHeight))
        return rt
    }

    // Returns a pooled target to this renderer; `null` is ignored.
    internal mtd releaseRenderTargetImpl(tgt: maybe *RenderTarget)
        where .stackReleasedRT keeps tgt
        where ends .stackReleasedRT
        where ends tgt
    {
        if not tgt
        {
            return
        }

        if not tgt.colorBuffer.isValid()
        {
            Memory.delete(tgt)
            return
        }

        tgt.poolUsed = true
        .stackReleasedRT.add(tgt)
    }

    // Compiles a fragment stage and links it with the shared vertex stage into `base`.
    internal mtd createShader(base: *ShaderBase, vertexShaderID: GLuint, pixel: [..] const u8, baseSource: string) fail
    {
        var buf: String = shaderSource(pixel)
        buf.replace("#include base", baseSource)

        let fragmentShaderID = glCreateShader(GL_FRAGMENT_SHADER)
        defer glDeleteShader(fragmentShaderID)
        var pixelSourcePointer: maybe *const u8 = buf.buffer
        var pixelSourceLength = cast(GLint, buf.length)
        glShaderSource(fragmentShaderID, 1, ref pixelSourcePointer, ref pixelSourceLength)
        glCompileShader(fragmentShaderID)
        try checkShaderCompiled(fragmentShaderID)

        let progID = glCreateProgram()
        defer #fail glDeleteProgram(progID)
        glAttachShader(progID, vertexShaderID)
        glAttachShader(progID, fragmentShaderID)
        glLinkProgram(progID)
        glDetachShader(progID, vertexShaderID)
        glDetachShader(progID, fragmentShaderID)
        try checkProgramLinked(progID)

        base.handle = cast(ShaderHandle, progID)

        base.mvp                    = cast(ShaderParamHandle, glGetUniformLocation(progID, ("mvp").buffer))
        base.mdl                    = cast(ShaderParamHandle, glGetUniformLocation(progID, ("mdl").buffer))
        base.boundRect              = cast(ShaderParamHandle, glGetUniformLocation(progID, ("boundRect").buffer))
        base.textureRect            = cast(ShaderParamHandle, glGetUniformLocation(progID, ("textureRect").buffer))
        base.texturePixelBounds     = cast(ShaderParamHandle, glGetUniformLocation(progID, ("texturePixelBounds").buffer))
        base.textureFlipY           = cast(ShaderParamHandle, glGetUniformLocation(progID, ("textureFlipY").buffer))
        base.uvMode                 = cast(ShaderParamHandle, glGetUniformLocation(progID, ("uvMode").buffer))
        base.interpolationMode      = cast(ShaderParamHandle, glGetUniformLocation(progID, ("interpolationMode").buffer))
        base.copyMode               = cast(ShaderParamHandle, glGetUniformLocation(progID, ("copyMode").buffer))
        base.textureW               = cast(ShaderParamHandle, glGetUniformLocation(progID, ("textureW").buffer))
        base.textureH               = cast(ShaderParamHandle, glGetUniformLocation(progID, ("textureH").buffer))
        base.paintType              = cast(ShaderParamHandle, glGetUniformLocation(progID, ("paintType").buffer))
        base.gradientSpread         = cast(ShaderParamHandle, glGetUniformLocation(progID, ("gradientSpread").buffer))
        base.gradientStart          = cast(ShaderParamHandle, glGetUniformLocation(progID, ("gradientStart").buffer))
        base.gradientEnd            = cast(ShaderParamHandle, glGetUniformLocation(progID, ("gradientEnd").buffer))
        base.radialTransform        = cast(ShaderParamHandle, glGetUniformLocation(progID, ("radialTransform").buffer))
        base.radialFocus            = cast(ShaderParamHandle, glGetUniformLocation(progID, ("radialFocus").buffer))
        base.gradientRadius         = cast(ShaderParamHandle, glGetUniformLocation(progID, ("gradientRadius").buffer))
        base.gradientAngles         = cast(ShaderParamHandle, glGetUniformLocation(progID, ("gradientAngles").buffer))
        base.gradientCount          = cast(ShaderParamHandle, glGetUniformLocation(progID, ("gradientCount").buffer))
        base.gradientOffsets        = cast(ShaderParamHandle, glGetUniformLocation(progID, ("gradientOffsets[0]").buffer))
        base.gradientColors         = cast(ShaderParamHandle, glGetUniformLocation(progID, ("gradientColors[0]").buffer))
        base.gradientTexture        = cast(ShaderParamHandle, glGetUniformLocation(progID, ("gradientTexture").buffer))
        base.gradientTextureEnabled = cast(ShaderParamHandle, glGetUniformLocation(progID, ("gradientTextureEnabled").buffer))
        base.premultiplyBlendSource = cast(ShaderParamHandle, glGetUniformLocation(progID, ("premultiplyBlendSource").buffer))
        base.clipMaskMode           = cast(ShaderParamHandle, glGetUniformLocation(progID, ("clipMaskMode").buffer))
        base.clipMaskSize           = cast(ShaderParamHandle, glGetUniformLocation(progID, ("clipMaskSize").buffer))

        // The clipping mask has a texture unit of its own, above the paint, font, gradient and
        // chroma units, so binding it never displaces what a program is sampling.
        let clipMask = glGetUniformLocation(progID, ("clipMask").buffer)
        glUseProgram(progID)
        glUniform1i(clipMask, 5)
    }
}
