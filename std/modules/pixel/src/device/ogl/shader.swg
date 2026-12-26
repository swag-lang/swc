#global #[Swag.StrictSafety]
#global public

using Core, Ogl, Core.Math

#[Swag.Strict]
alias ShaderHandle = u64     // Opaque OpenGL program handle owned by [[Pixel.RenderOgl]].
const InvalidShaderHandle: ShaderHandle = cast(ShaderHandle, 0)     // Sentinel that identifies no shader program.

#[Swag.Strict]
alias ShaderParamHandle = s64     // Opaque shader-uniform location.
const InvalidShaderParamHandle: ShaderParamHandle = cast(ShaderParamHandle, -1)     // Sentinel for an unavailable uniform.

// Stores a shader program and the uniform locations shared by Pixel shaders.
//
// Handles are initialized by [[Pixel.IRenderer.init]] and remain owned by that renderer.
struct ShaderBase
{
    public
    {
        handle:            ShaderHandle          // OpenGL program handle.
        mvp:               ShaderParamHandle     // Model-view-projection matrix uniform.
        mdl:               ShaderParamHandle     // Model matrix uniform.
        boundRect:         ShaderParamHandle     // Destination bounds uniform.
        textureRect:       ShaderParamHandle     // Source texture rectangle uniform.
        uvMode:            ShaderParamHandle     // Texture-coordinate mode uniform.
        interpolationMode: ShaderParamHandle     // Texture interpolation uniform.
        copyMode:          ShaderParamHandle     // Direct-copy mode uniform.
        textureW:          ShaderParamHandle     // Texture width uniform.
        textureH:          ShaderParamHandle     // Texture height uniform.
        paintType:         ShaderParamHandle     // Brush type uniform.
        gradientSpread:    ShaderParamHandle     // Gradient spread uniform.
        gradientStart:     ShaderParamHandle     // Gradient start/center uniform.
        gradientEnd:       ShaderParamHandle     // Gradient end/secondary-center uniform.
        radialTransform:   ShaderParamHandle     // Inverse linear transform of a radial gradient.
        gradientRadius:    ShaderParamHandle     // Radial radii uniform.
        gradientAngles:    ShaderParamHandle     // Sweep angle interval uniform.
        gradientCount:     ShaderParamHandle     // Active gradient-stop count uniform.
        gradientOffsets:   ShaderParamHandle     // Gradient-stop offsets uniform.
        gradientColors:    ShaderParamHandle     // Gradient-stop colors uniform.
    }

    gradientTexture:        ShaderParamHandle = InvalidShaderParamHandle
    gradientTextureEnabled: ShaderParamHandle = InvalidShaderParamHandle
    premultiplyBlendSource: ShaderParamHandle = InvalidShaderParamHandle
    clipMaskMode:           ShaderParamHandle = InvalidShaderParamHandle
    clipMaskSize:           ShaderParamHandle = InvalidShaderParamHandle
    texturePixelBounds:     ShaderParamHandle = InvalidShaderParamHandle
    textureFlipY:           ShaderParamHandle = InvalidShaderParamHandle
    internal radialFocus:   ShaderParamHandle = InvalidShaderParamHandle
}

// Describes the standard program without antialiasing coverage.
struct ShaderSimple
{
    public using base: ShaderBase     // Shared program and uniform handles.
}

// Describes the standard program with per-vertex antialiasing coverage.
struct ShaderAA
{
    public using base: ShaderBase     // Shared program and uniform handles.
}

// Extends the standard shader with bitmap/MSDF text-effect uniforms.
struct ShaderFont
{
    public
    {
        using base: ShaderBase     // Shared program and uniform handles.

        fxEnabled:      ShaderParamHandle     // Effect-enable uniform.
        fxFaceDilate:   ShaderParamHandle     // Face dilation uniform.
        fxFaceSoftness: ShaderParamHandle     // Face softness uniform.
        fxOutlineWidth: ShaderParamHandle     // Outline width uniform.
        fxOutlineColor: ShaderParamHandle     // Outline color uniform.
        fxGlowColor:    ShaderParamHandle     // Glow color uniform.
        fxGlowOffset:   ShaderParamHandle     // Glow offset uniform.
        fxGlowInner:    ShaderParamHandle     // Inner glow boundary uniform.
        fxGlowOuter:    ShaderParamHandle     // Outer glow boundary uniform.
        fxGlowPower:    ShaderParamHandle     // Glow falloff uniform.
        fxBevel:        ShaderParamHandle     // Bevel intensity uniform.
    }
}

// Describes the standard program sampling the three planes of a planar 4:2:0 picture.
struct ShaderYuv
{
    public using base: ShaderBase     // Shared program and uniform handles.

    internal
    {
        lumaRed: ShaderParamHandle
        green:   ShaderParamHandle
    }
}

// The program that converts high dynamic range pictures to sRGB textures.
internal struct ShaderHdr
{
    using base: ShaderBase
    levels, opacityScale, halved, toCoded, toSrgb, luminance, systemGamma: GLint
}

// Extends the simple shader with separable-blur controls.
struct ShaderBlur
{
    public
    {
        using base: ShaderBase            // Shared program and uniform handles.
        radius:     ShaderParamHandle     // Blur radius uniform.
        axis:       ShaderParamHandle     // Blur axis uniform: `0` horizontal, `1` vertical.
    }
}

// Extends the simple shader with supersampling resolve controls.
struct ShaderResolve
{
    public
    {
        using base: ShaderBase            // Shared program and uniform handles.
        factor:     ShaderParamHandle     // Integer supersampling factor uniform.
    }
}

internal struct ShaderBackdrop
{
    using base: ShaderBase
    mode, radius, saturation, tint, sourceSize: ShaderParamHandle
}
