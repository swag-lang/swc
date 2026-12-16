#global public

using Core

// TEMP stub: removed at integration.
//
// This file stands in for the foreign layers of SoftGpu (Image, Spirv, Raster) so that
// Prism.CpuDevice builds and tests on its own. Every type below follows the names and shapes of
// docs/design/softgpu/README.md as far as the contract states them. The integrator deletes the
// file and edits only the Prism files cpu/textures.swg, cpu/shaders.swg, cpu/execute.swg and
// cpu/bindings.swg, which are the only ones that name these types.

// TEMP stub: removed at integration. One member per Prism.TextureFormat.
enum Format
{
    Rgba8
    Rgba8Srgb
    Rgba16Float
    Rgba32Float
    Rg16Float
    Depth32Float
    R8
    R16Float
    R32Float
    Rg32Float
    R32Uint
    Rg32Uint
    Rg11B10Float
    Rgb10A2
    Bc1
    Bc1Srgb
    Bc2
    Bc2Srgb
    Bc3
    Bc3Srgb
    Bc4
    Bc5
    Bc6hUfloat
    Bc6hSfloat
    Bc7
    Bc7Srgb
    Astc4x4
    Astc4x4Srgb
    Etc2Rgb
    Etc2RgbSrgb
    Etc2Rgba
    Etc2RgbaSrgb
}

// TEMP stub: removed at integration.
enum Dimension
{
    Texture2D
    Cube
    Texture3D
    Array2D
}

// TEMP stub: removed at integration. Describes a texture for `Texture.create`.
struct TextureDesc
{
    public
    {
        format:    Format
        dimension: Dimension = .Texture2D
        width:     u32
        height:    u32
        depth:     u32 = 1
        layers:    u32 = 1     // Array layers, six for a cube.
        levels:    u32 = 1
        samples:   u32 = 1
    }
}

// TEMP stub: removed at integration.
//
// A zero-filled byte store: `upload` and `readBytes` address one image of one level, an image
// being a layer of a cube or an array, or a slice of a 3D level. A multisampled texture stores
// every sample of an image one after the other; `upload` writes the bytes to all of them.
// Everything else is a placeholder.
#[Swag.NoCopy]
struct Texture
{
    public
    {
        format:    Format
        dimension: Dimension
        width:     u32
        height:    u32
        depth:     u32
        layers:    u32
        levels:    u32
        samples:   u32
    }

    data:         Array!{u8}
    levelOffsets: Array!{u64}
    imageBytes:   Array!{u64}     // Bytes of one sample of one image, by level.
}

impl Texture
{
    // Creates a texture whose texels are all zero bytes.
    func create(desc: TextureDesc)->Texture fail
    {
        var result: #returntype
        result.format    = desc.format
        result.dimension = desc.dimension
        result.width     = desc.width
        result.height    = desc.height
        result.depth     = Math.max(desc.depth, 1)
        result.layers    = Math.max(desc.layers, 1)
        result.levels    = Math.max(desc.levels, 1)
        result.samples   = Math.max(desc.samples, 1)

        var total = 0_u64
        for level in result.levels
        {
            let width  = Math.max(desc.width >> level, 1)
            let height = Math.max(desc.height >> level, 1)
            let bytes  = result.levelBytes(width, height)
            result.levelOffsets.add(total)
            result.imageBytes.add(bytes)
            total += bytes * result.samples * result.imageCount(level)
        }

        result.data.resize(total)
        return result
    }

    // Returns the images of a level: its layers, or the slices of a 3D level.
    mtd const imageCount(level: u32)->u32
    {
        if .dimension == .Texture3D
        {
            return Math.max(.depth >> level, 1)
        }

        return .layers
    }

    // Returns the bytes of one sample of one image of `width` by `height` texels.
    mtd const levelBytes(width, height: u32)->u64
    {
        var texel = 4_u64
        var block = 0_u64
        switch .format
        {
        case .R8:                                       texel = 1
        case .R16Float:                                 texel = 2
        case .Rgba16Float, .Rg32Float, .Rg32Uint:       texel = 8
        case .Rgba32Float:                              texel = 16
        case .Bc1, .Bc1Srgb, .Bc4, .Etc2Rgb, .Etc2RgbSrgb: block = 8
        case .Bc2, .Bc2Srgb, .Bc3, .Bc3Srgb, .Bc5, .Bc6hUfloat, .Bc6hSfloat,
             .Bc7, .Bc7Srgb, .Astc4x4, .Astc4x4Srgb, .Etc2Rgba, .Etc2RgbaSrgb: block = 16
        default: texel = 4
        }

        if block
        {
            return ((cast(u64, width) + 3) / 4) * ((cast(u64, height) + 3) / 4) * block
        }

        return cast(u64, width) * height * texel
    }

    // Writes the bytes of one image of a level, to every sample.
    mtd upload(level, layer: u32, bytes: [..] const u8) fail
    {
        if level >= .levels or layer >= .imageCount(level) or bytes.count != .imageBytes[level]
        {
            fail Errors.BadParameterError{"the texture upload does not match the image"}
        }

        for sample in .samples
        {
            Memory.copy(.data.storage() + .offset(level, layer, sample), bytes.buffer, bytes.count)
        }
    }

    // Returns the bytes of sample zero of one image of a level.
    mtd readBytes(level, layer: u32)->[..] const u8
    {
        return Swag.makeSlice(cast([*] const u8, .data.storage() + .offset(level, layer, 0)), .imageBytes[level])
    }

    // Returns the first byte of one sample of one image of a level.
    mtd const offset(level, layer, sample: u32)->u64
    {
        return .levelOffsets[level] + (cast(u64, layer) * .samples + sample) * .imageBytes[level]
    }

    // Placeholder of the resolve: copies sample zero of every image into `destination`, which has
    // one sample and the same shape.
    mtd resolve(destination: *Texture) fail
    {
        for level in .levels
        {
            for layer in .imageCount(level)
            {
                try destination.upload(level, layer, .readBytes(level, layer))
            }
        }
    }
}

// TEMP stub: removed at integration.
enum SamplerAddress
{
    Repeat
    MirroredRepeat
    ClampToEdge
}

// TEMP stub: removed at integration.
enum SamplerFilter
{
    Nearest
    Linear
}

// TEMP stub: removed at integration.
enum SamplerMipFilter
{
    None
    Nearest
    Linear
}

// TEMP stub: removed at integration.
struct Sampler
{
    public
    {
        addressU:      SamplerAddress
        addressV:      SamplerAddress
        addressW:      SamplerAddress
        magFilter:     SamplerFilter
        minFilter:     SamplerFilter
        mipFilter:     SamplerMipFilter
        maxAnisotropy: f32 = 1
        compare:       bool
        lodBias:       f32
        minLod:        f32
        maxLod:        f32 = 1000
        borderColor:   Math.Vector4
    }
}

// TEMP stub: removed at integration. Stage of an entry point.
enum ShaderStage
{
    Vertex
    Fragment
    Compute
}

// TEMP stub: removed at integration.
struct EntryPoint
{
    public
    {
        name:      String
        stage:     ShaderStage
        localSize: [3] u32 = [1, 1, 1]
    }
}

// TEMP stub: removed at integration.
//
// Resolves resources by descriptor slot. The CPU device numbers its bindless tables as the Prism
// prelude declares them: set zero, binding zero for textures, one for samplers, two for storage
// buffers, three for storage images.
interface IBindings
{
    // Returns the bytes of a storage or uniform buffer range.
    mtd buffer(set, binding, index: u32)->[..] u8

    // Returns a sampled or storage texture, or null.
    mtd texture(set, binding, index: u32)->maybe *Texture

    // Returns the first mip level a storage image or texture entry names.
    //
    // CONTRACT CHANGE needed by the CPU device: a storage descriptor names one level of a texture.
    mtd level(set, binding, index: u32)->u32

    // Returns a sampler.
    mtd sampler(set, binding, index: u32)->maybe *Sampler

    // Returns the push constants of the draw or dispatch.
    mtd pushConstants()->[..] const u8
}

// TEMP stub: removed at integration. Results of one vertex shader invocation.
struct VertexOutput
{
    public
    {
        position:  Math.Vector4
        pointSize: f32
        locations: [16] Math.Vector4
    }
}

// TEMP stub: removed at integration. A parsed SPIR-V module.
#[Swag.NoCopy]
struct Module
{
    public
    {
        words:   Array!{u32}
        entries: Array!{EntryPoint}
    }
}

impl Module
{
    // Placeholder: checks the magic number and gives the module one entry point, `main`, whatever
    // stage the words declare.
    func parse(words: [..] const u32)->Module fail
    {
        if words.count < 5 or words[0] != 0x07230203
        {
            fail Errors.InvalidFormatError{"the words are not a SPIR-V module"}
        }

        var result: #returntype
        result.words.add(words)
        result.entries.add(EntryPoint{name: "main"})
        return result
    }

    // Returns the entry point `name`.
    mtd entryPoint(name: string)->EntryPoint fail
    {
        for entry in .entries where entry.name == name
        {
            return entry
        }

        fail Errors.InvalidFormatError{"the SPIR-V module has no such entry point"}
    }

    // Placeholder: fails at run time.
    mtd runCompute(entry: *const EntryPoint, bindings: IBindings, groups: [3] u32) fail
    {
        discard entry
        discard bindings
        discard groups
        fail Swag.SystemError{"SoftGpu.Spirv is not integrated: the interpreter cannot run compute stages yet"}
    }

    // Placeholder: fails at run time.
    mtd runVertex(entry: *const EntryPoint, bindings: IBindings, inputs: [..] const Math.Vector4, vertexIndex, instanceIndex: u32)->VertexOutput fail
    {
        discard entry
        discard bindings
        discard inputs
        discard vertexIndex
        discard instanceIndex
        fail Swag.SystemError{"SoftGpu.Spirv is not integrated: the interpreter cannot run vertex stages yet"}
    }

    // Placeholder: fails at run time.
    mtd runFragmentQuad(entry: *const EntryPoint, bindings: IBindings, quad: *FragmentQuad) fail
    {
        discard entry
        discard bindings
        discard quad
        fail Swag.SystemError{"SoftGpu.Spirv is not integrated: the interpreter cannot run fragment stages yet"}
    }
}

// TEMP stub: removed at integration. A 2x2 group of fragments.
struct FragmentQuad
{
    public
    {
        x, y: u32
    }
}

// TEMP stub: removed at integration. Shades the fragments of quads the rasterizer produces.
interface IFragmentRunner
{
    mtd shade(quad: *FragmentQuad) fail
}

// TEMP stub: removed at integration.
enum Topology
{
    TriangleList
    TriangleStrip
    TriangleFan
    LineList
    LineStrip
    PointList
}

// TEMP stub: removed at integration.
enum CullFace
{
    None
    Front
    Back
}

// TEMP stub: removed at integration. Winding of the front faces. The CPU device passes the Vulkan-convention value: the Prism front face swapped.
enum Winding
{
    CounterClockwise
    Clockwise
}

// TEMP stub: removed at integration.
enum BlendFactor
{
    Zero
    One
    OneMinusSrcAlpha
}

// TEMP stub: removed at integration.
enum BlendOperation
{
    Add
}

// TEMP stub: removed at integration.
enum DepthCompare
{
    Less
    LessEqual
    Equal
    Greater
    Always
}

// TEMP stub: removed at integration. Blending and color writes of one color attachment.
struct BlendState
{
    public
    {
        enable:      bool
        srcColor:    BlendFactor = .One
        dstColor:    BlendFactor
        srcAlpha:    BlendFactor = .One
        dstAlpha:    BlendFactor
        colorOp:     BlendOperation
        alphaOp:     BlendOperation
        writeMask:   u32 = 0xF     // One bit per channel, red first.
    }
}

// TEMP stub: removed at integration.
struct Viewport
{
    public
    {
        x, y, width, height: f32
        minDepth:            f32
        maxDepth:            f32 = 1
    }
}

// TEMP stub: removed at integration.
struct Scissor
{
    public
    {
        x, y, width, height: u32
    }
}

// TEMP stub: removed at integration. Fixed-function state of a draw.
struct RasterState
{
    public
    {
        topology:         Topology
        cull:             CullFace
        frontFace:        Winding
        viewport:         Viewport
        scissor:          Scissor
        samples:          u32 = 1
        alphaToCoverage:  bool
        colorBlend:       [4] BlendState
        colorCount:       u32
        depthTest:        bool
        depthWrite:       bool
        depthCompare:     DepthCompare
        depthBias:        f32     // Constant factor, in units of the smallest depth step.
        slopeBias:        f32
        negativeOneToOne: bool = true     // Clip depth runs from -1 to 1, as the Prism projections produce it.
    }
}

// TEMP stub: removed at integration. One attachment image: a texture, a level and a layer.
struct AttachmentRef
{
    public
    {
        texture: maybe *Texture
        level:   u32
        layer:   u32
    }
}

// TEMP stub: removed at integration.
struct Attachments
{
    public
    {
        colors:     [4] AttachmentRef
        colorCount: u32
        depth:      AttachmentRef
        hasDepth:   bool
    }
}

// TEMP stub: removed at integration.
struct Raster {}

impl Raster
{
    // Placeholder: fails at run time.
    func drawIndexed(state: *const RasterState, vertices: [..] const VertexOutput, indices: [..] const u32, attachments: *Attachments, runner: IFragmentRunner) fail
    {
        discard state
        discard vertices
        discard indices
        discard attachments
        discard runner
        fail Swag.SystemError{"SoftGpu.Raster is not integrated: the rasterizer cannot draw yet"}
    }
}
