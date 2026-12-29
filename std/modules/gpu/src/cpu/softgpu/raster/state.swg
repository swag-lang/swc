#global #[Swag.StrictSafety]
#global public
#global namespace SoftGpu

using Core

namespace Raster
{
    // Number of fractional bits of a rasterized window position: vertices are snapped to
    // 1/256 of a pixel, so edge functions are exact in 64-bit integers.
    const SubpixelBits = 8

    // Number of varying locations a vertex carries, each a four component vector.
    const MaxVaryings = 16

    // Number of color outputs of a fragment shader.
    const MaxColorOutputs = 4

    const MaskR   = 1_u32      // Red channel bit of a color write mask.
    const MaskG   = 2_u32      // Green channel bit of a color write mask.
    const MaskB   = 4_u32      // Blue channel bit of a color write mask.
    const MaskA   = 8_u32      // Alpha channel bit of a color write mask.
    const MaskAll = 15_u32     // Every channel of a color write mask.

    // Index value that restarts a strip or fan when [[Gpu.SoftGpu.RasterState.primitiveRestart]] is set.
    const RestartIndex = 0xFFFFFFFF_u32

    // How vertices assemble into primitives.
    enum Topology
    {
        TriangleList      // Three vertices per triangle.
        TriangleStrip     // Each vertex after the second makes a triangle with the two before it, alternating winding.
        TriangleFan       // Each vertex after the second makes a triangle with the first and the one before it.
        LineList          // Two vertices per line.
        LineStrip         // Each vertex after the first makes a line with the one before it.
        PointList         // One vertex per point.
    }

    // Faces a draw discards.
    enum CullMode
    {
        None             // No face is discarded.
        Front            // Front faces are discarded.
        Back             // Back faces are discarded.
        FrontAndBack     // Every triangle is discarded; lines and points remain.
    }

    // Winding that makes a triangle front facing, as the Vulkan specification defines it.
    //
    // The signed area of Vulkan is computed with window coordinates whose y axis points down the
    // image. `CounterClockwise` makes triangles that go counter-clockwise as the image is displayed
    // (y down) front facing. A projection that flips y on its way to the window reverses that
    // winding, so a caller using y-up clip coordinates passes the opposite value.
    enum FrontFace
    {
        CounterClockwise     // A positive Vulkan signed area is front facing.
        Clockwise            // A negative Vulkan signed area is front facing.
    }

    // Range of clip space depth.
    enum ClipDepth
    {
        ZeroToOne            // Clip space depth runs from 0 at the near plane to `w` at the far plane.
        NegativeOneToOne     // Clip space depth runs from `-w` at the near plane to `w` at the far plane.
    }

    // Comparison of a fragment value with the stored one; the fragment value is on the left.
    enum CompareOp
    {
        Never
        Less
        Equal
        LessEqual
        Greater
        NotEqual
        GreaterEqual
        Always
    }

    // Update of a stencil value.
    enum StencilOp
    {
        Keep               // Leaves the value.
        Zero               // Sets the value to zero.
        Replace            // Sets the value to the reference.
        IncrementClamp     // Adds one, saturating at 255.
        DecrementClamp     // Subtracts one, saturating at 0.
        Invert             // Complements every bit.
        IncrementWrap      // Adds one, wrapping to 0 after 255.
        DecrementWrap      // Subtracts one, wrapping to 255 below 0.
    }

    // Weight of the source or the destination color in a blend equation.
    enum BlendFactor
    {
        Zero
        One
        SrcColor
        OneMinusSrcColor
        DstColor
        OneMinusDstColor
        SrcAlpha
        OneMinusSrcAlpha
        DstAlpha
        OneMinusDstAlpha
        ConstantColor
        OneMinusConstantColor
        ConstantAlpha
        OneMinusConstantAlpha
        SrcAlphaSaturate
    }

    // Operation that combines the weighted source and destination of a blend.
    enum BlendOp
    {
        Add                 // `src * srcFactor + dst * dstFactor`.
        Subtract            // `src * srcFactor - dst * dstFactor`.
        ReverseSubtract     // `dst * dstFactor - src * srcFactor`.
        Min                 // Component minimum of `src` and `dst`; the factors are ignored.
        Max                 // Component maximum of `src` and `dst`; the factors are ignored.
    }

    // Blend equation of one color attachment.
    //
    // Colors and alpha blend separately. The equation is evaluated per component in float, in
    // the order `source term`, `destination term`, then the operation. An attachment of
    // class [[Gpu.SoftGpu.AttachmentFormat.Uint32]] is never blended.
    struct BlendState
    {
        public
        {
            enable:    bool     // Whether blending applies; when off the source color is written.
            srcColor:  BlendFactor = .One        // Factor of the source color.
            dstColor:  BlendFactor = .Zero       // Factor of the destination color.
            colorOp:   BlendOp     = .Add        // Operation on the color terms.
            srcAlpha:  BlendFactor = .One        // Factor of the source alpha.
            dstAlpha:  BlendFactor = .Zero       // Factor of the destination alpha.
            alphaOp:   BlendOp     = .Add        // Operation on the alpha terms.
            writeMask: u32         = MaskAll     // Channels written, from the `Mask` constants.
        }
    }

    // Stencil test and update of one face orientation.
    struct StencilState
    {
        public
        {
            compare:     CompareOp = .Always     // Test of `reference & compareMask` against `stored & compareMask`.
            failOp:      StencilOp = .Keep       // Update when the stencil test fails.
            depthFailOp: StencilOp = .Keep       // Update when the stencil test passes and the depth test fails.
            passOp:      StencilOp = .Keep       // Update when both tests pass.
            compareMask: u32       = 255         // Bits compared.
            writeMask:   u32       = 255         // Bits updated.
            reference:   u32       = 0           // Reference value.
        }
    }

    // The part of the window a draw maps clip space to.
    //
    // A zero `width` or `height` stands for the whole attachment, with the depth range 0 to 1.
    struct Viewport
    {
        public
        {
            x:        f32         // Left edge in pixels.
            y:        f32         // Top edge in pixels.
            width:    f32         // Width in pixels.
            height:   f32         // Height in pixels.
            minDepth: f32         // Window depth of the near plane.
            maxDepth: f32 = 1     // Window depth of the far plane.
        }
    }

    // A rectangle of pixels from the top left.
    struct Rect
    {
        public
        {
            x:      s32     // First column.
            y:      s32     // First row.
            width:  u32     // Number of columns.
            height: u32     // Number of rows.
        }
    }
}

// Everything a draw needs besides its vertices and attachments.
//
// A default state draws a triangle list with no culling, no depth test, no blending, one sample,
// and a viewport over the whole attachment. The fields that start with `shader` and the
// `varying` masks describe the fragment shader the runner executes: the caller reads them from
// the shader module.
struct RasterState
{
    public
    {
        topology:         Raster.Topology  = .TriangleList         // Assembly of vertices into primitives.
        primitiveRestart: bool                                     // Whether [[Gpu.SoftGpu.Raster.RestartIndex]] ends a strip or fan in indexed draws.
        cullMode:         Raster.CullMode  = .None                 // Faces discarded.
        frontFace:        Raster.FrontFace = .CounterClockwise     // Winding of front faces.
        clipDepth:        Raster.ClipDepth = .ZeroToOne            // Range of clip space depth.
        depthClamp:       bool                                     // Whether the near and far planes clamp instead of clip.
        viewport:         Raster.Viewport                          // Clip space to window mapping.
        scissorEnable:    bool                                     // Whether `scissor` restricts the draw.
        scissor:          Raster.Rect                              // Pixels that can be written, when `scissorEnable` is set.
        lineWidth:        f32              = 1                     // Width in pixels of line primitives.
        samples:          u32              = 1                     // Samples per pixel: 1, 2, 4 or 8; must match the attachments.
        sampleShading:    bool                                     // Whether the shader runs once per sample instead of once per pixel.
        alphaToCoverage:  bool                                     // Whether the alpha of color output zero selects covered samples.

        depthTest:      bool     // Whether fragments are tested against the depth attachment.
        depthWrite:     bool     // Whether fragments that pass the tests write their depth.
        depthCompare:   Raster.CompareOp = .Less     // Depth test, fragment depth on the left.
        depthBias:      f32      // Constant bias, in units of the smallest depth step of the primitive.
        depthBiasSlope: f32      // Factor of the largest screen space depth slope added to the bias.
        depthBiasClamp: f32      // Largest absolute bias when not zero.

        stencilTest:  bool     // Whether the stencil test and update apply.
        stencilFront: Raster.StencilState     // Stencil state of front faces, lines and points.
        stencilBack:  Raster.StencilState     // Stencil state of back faces.

        blend: [4] Raster.BlendState     // Blend equation and write mask of each color attachment.
        blendConstants: Math.Vector4     // Constant color of the constant blend factors.

        varyingCount:       u32      // Number of varying locations the fragment shader reads, up to [[Gpu.SoftGpu.Raster.MaxVaryings]].
        flatMask:           u32      // Bit per location: `flat`, taken unchanged from the provoking (first) vertex.
        noPerspectiveMask:  u32      // Bit per location: `noperspective`, interpolated linearly in screen space.
        centroidMask:       u32      // Bit per location: `centroid`, evaluated inside the primitive when the pixel is partly covered.
        shaderWritesDepth:  bool     // Whether the shader writes the fragment depth.
        shaderMayDiscard:   bool     // Whether the shader can discard or write a sample mask.
        earlyFragmentTests: bool     // Whether the shader forces tests and depth writes before it runs (`early_fragment_tests`).
    }
}

// The output of the vertex stage for one vertex.
//
// `position` is the clip space position, `gl_Position`. `varyings` holds the interpolated outputs
// by location, four components each; integer outputs travel as the bit pattern of the float
// component and are only legal with a `flat` qualifier. Unused locations are ignored.
struct VertexOutput
{
    public
    {
        position:      Math.Vector4     // Clip space position.
        pointSize:     f32 = 1          // Side of a point primitive in pixels.
        varyings:      [Raster.MaxVaryings] Math.Vector4     // Outputs by location.
        layer:         u32              // `gl_Layer`, which the fragments of the primitive read from its provoking vertex.
        viewportIndex: u32              // `gl_ViewportIndex`, read the same way.
    }
}
