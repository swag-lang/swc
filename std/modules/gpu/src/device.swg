#global public

using Core

// Names a GPU buffer created by an [[Gpu.IDevice]]; the zero value names nothing.
struct BufferHandle
{
    public id: u64     // Opaque identity of this allocation in the current process.
}

// Names a sampled GPU texture created by an [[Gpu.IDevice]]; the zero value names nothing.
struct TextureHandle
{
    public id: u64     // Opaque identity of this allocation in the current process.
}

// Names an offscreen color and depth target created by an [[Gpu.IDevice]]; the zero value names nothing.
struct TargetHandle
{
    public id: u64     // Opaque identity of this allocation in the current process.
}

// Names a pipeline state created by an [[Gpu.IDevice]]; the zero value names nothing.
struct PipelineHandle
{
    public id: u64     // Opaque identity of this allocation in the current process.
}

// Names a sampler state created by an [[Gpu.IDevice]]; the zero value names the texture's default sampling.
struct SamplerHandle
{
    public id: u64     // Opaque identity of this allocation in the current process.
}

// Names a pool of GPU queries created by a device. The zero value names nothing.
struct QueryPoolHandle
{
    public id: u64     // Opaque identity of this allocation in the current process.
}

// Names a ray tracing acceleration structure created by an [[Gpu.IDevice]]; the zero value names nothing.
struct AccelerationStructureHandle
{
    public id: u64     // Opaque identity of this allocation in the current process.
}

// Names a heap of memory created by an [[Gpu.IDevice]], which placed resources share; the zero value names nothing.
struct HeapHandle
{
    public id: u64     // Opaque identity of this allocation in the current process.
}

impl BufferHandle { mtd const isValid()->bool => .id != 0 }
impl TextureHandle { mtd const isValid()->bool => .id != 0 }
impl TargetHandle { mtd const isValid()->bool => .id != 0 }
impl PipelineHandle { mtd const isValid()->bool => .id != 0 }
impl SamplerHandle { mtd const isValid()->bool => .id != 0 }
impl QueryPoolHandle { mtd const isValid()->bool => .id != 0 }
impl AccelerationStructureHandle { mtd const isValid()->bool => .id != 0 }
impl HeapHandle { mtd const isValid()->bool => .id != 0 }

// Keep the record lookup constant-time without using a slot as the resource identity.
// The current record must match the full id. One stamp sequence covers every resource kind
// and device, including devices that were closed and reopened. Exhaustion fails without wrapping.
private const ResourceSlotBits = 24
private const ResourceSlotMask = (1_u64 << ResourceSlotBits) - 1
private var lastResourceStamp: u64

internal func resourceSlot(id: u64)->u32 => cast(u32, id & ResourceSlotMask)

internal func issueResourceId(slot: u64)->u64 fail
{
    if slot > ResourceSlotMask
    {
        fail Errors.OverflowError{"the GPU resource table has no remaining slots"}
    }

    var previous = Swag.atomicLoad(ref lastResourceStamp)
    // Software acceleration addresses reserve the high bit for their address tag.
    while previous < (Swag.U64.Max >> (ResourceSlotBits + 1))
    {
        let next   = previous + 1
        let actual = Swag.atomicCompareExchange(ref lastResourceStamp, previous, next)
        if actual == previous
        {
            return (next << ResourceSlotBits) | slot
        }

        previous = actual
    }

    fail Errors.OverflowError{"the process has exhausted GPU resource identities"}
}

// Resources a heap holds.
//
// Buffers and images never share a heap, so that a driver's granularity between linear and
// optimal resources never makes two neighbors overlap.
enum HeapKind
{
    Buffers     // Buffers of device memory, placed by [[Gpu.IDevice.placeBuffer]].
    Images      // Textures and targets, placed by [[Gpu.IDevice.placeTexture]] and [[Gpu.IDevice.placeTarget]].
}

// Memory a resource takes in a heap, returned by [[Gpu.IDevice.bufferMemory]],
// [[Gpu.IDevice.textureMemory]] and [[Gpu.IDevice.targetMemory]].
struct MemoryRequirements
{
    public
    {
        size:      u64      // Bytes the resource covers from its offset.
        alignment: u64      // Power of two its offset in the heap is a multiple of.
        placeable: bool     // Whether the resource can be placed in a heap at all; when false, create it on its own.
    }
}

// Says how a buffer is used; one buffer may serve several uses.
#[Swag.EnumFlags]
enum BufferUsage
{
    None = 0       // No use declared.
    Vertex         // Per-vertex attributes, bound with [[Gpu.CommandList.setVertexBuffer]].
    Index          // Vertex indices, bound with [[Gpu.CommandList.setIndexBuffer]].
    Uniform        // Constant data read by shaders through a buffer descriptor.
    Storage        // Data read and written by shaders through a buffer descriptor.
    Indirect       // Arguments of indirect draws and dispatches.
    CopySource     // Source of [[Gpu.CommandList.copyBuffer]] and [[Gpu.CommandList.copyBufferToTexture]].
    CopyDest       // Destination of [[Gpu.CommandList.copyBuffer]].

    // Vertices, indices or instances read by the build of an acceleration structure
    // ([[Gpu.AccelerationStructureDesc]]).
    AccelerationInput
}

// Memory a buffer lives in, which decides who reads and writes it.
//
// Device memory is the fastest for the GPU and the CPU never sees it: it is filled by copies from
// upload memory, by shaders, or once at creation. Upload memory is written by the CPU through
// [[Gpu.IDevice.mapBuffer]] and read by the GPU, for staging rings and data that changes every
// frame. Readback memory is written by GPU copies and read by the CPU once the work is complete.
enum MemoryKind
{
    Device       // GPU memory, filled at creation, by copies or by shaders.
    Upload       // CPU-written memory the GPU reads; it stays mapped while it lives.
    Readback     // GPU-written memory the CPU reads; it stays mapped while it lives.
}

// Describes a buffer created by [[Gpu.IDevice.createBuffer]].
struct BufferDesc
{
    public
    {
        size:          u64             // Size in bytes, at least one.
        usage:         BufferUsage     // Every use the buffer serves.
        memory:        MemoryKind = .Device     // Memory it lives in.
        deviceAddress: bool            // Whether shaders reach it by address, through [[Gpu.IDevice.bufferAddress]].
    }
}

// One range of [[Gpu.IDevice.writeBufferRanges]].
struct BufferWrite
{
    public
    {
        offset: u64     // First byte replaced.
        data:   [..] const u8     // Bytes that replace them.
    }
}

// Width of one vertex index.
enum IndexFormat
{
    U16     // Unsigned 16-bit indices.
    U32     // Unsigned 32-bit indices.
}

// Storage of a texel.
//
// Float formats hold linear values: radiance, lighting tables and other data beyond the range of
// a display. Their texels are uploaded as native-endian IEEE 754 samples. Packed formats are
// uploaded as one native-endian 32-bit word per texel, first channel in the lowest bits. Channels
// a format lacks read as zero, and alpha as one.
//
// `Rgba8Srgb`, `Bgra8`, `Depth32Float` and `R16Unorm` cannot be storage images ([[Gpu.TextureFormat.supportsStorage]]).
//
// Block-compressed formats store four-by-four texel blocks, a row of blocks per four rows of
// texels, the last row and column of blocks covering whatever texels remain. Shaders only sample
// them: they are never storage images or render targets, and the device builds no mip levels
// from them. Each needs its device feature: [[Gpu.DeviceFeatures.bcTextures]],
// [[Gpu.DeviceFeatures.astcTextures]] or [[Gpu.DeviceFeatures.etc2Textures]].
enum TextureFormat
{
    Rgba8            // Linear 8-bit red, green, blue and alpha; storage `rgba8`.
    Rgba8Srgb        // sRGB-encoded 8-bit color with linear alpha, decoded when sampled.
    Rgba16Float      // Red, green, blue and alpha as 16-bit floats; storage `rgba16f`.
    Rgba32Float      // Red, green, blue and alpha as 32-bit floats; storage `rgba32f`.
    Rg16Float        // Red and green as 16-bit floats; storage `rg16f`.
    Depth32Float     // Depth as a 32-bit float, drawn by depth passes and read through comparison samplers.
    R8               // Linear 8-bit red, such as ambient occlusion; storage `r8`.
    R16Float         // Red as a 16-bit float; storage `r16f`.
    R32Float         // Red as a 32-bit float, such as linear depth; storage `r32f`.
    Rg32Float        // Red and green as 32-bit floats, such as depth moments; storage `rg32f`.
    R32Uint          // Red as a 32-bit unsigned integer, read without filtering; storage `r32ui`.
    Rg32Uint         // Red and green as 32-bit unsigned integers, such as the draw and triangle of a visibility buffer, read without filtering; storage `rg32ui`.
    Rg11B10Float     // Packed HDR color: 11-bit red and green, 10-bit blue floats, no sign; storage `r11f_g11f_b10f`.
    Rgb10A2          // Packed 10-bit red, green, blue and 2-bit alpha, such as encoded normals; storage `rgb10_a2`.
    Bc1              // Linear BC1 blocks of 8 bytes, with one-bit alpha.
    Bc1Srgb          // sRGB-encoded BC1 blocks with one-bit alpha.
    Bc2              // Linear BC2 blocks of 16 bytes: explicit four-bit alpha, then BC1 color.
    Bc2Srgb          // sRGB-encoded BC2 blocks with linear alpha.
    Bc3              // Linear BC3 blocks of 16 bytes: interpolated alpha, then BC1 color.
    Bc3Srgb          // sRGB-encoded BC3 blocks with linear alpha.
    Bc4              // Unsigned BC4 blocks of 8 bytes, read as red.
    Bc5              // Unsigned BC5 blocks of 16 bytes, read as red and green.
    Bc6hUfloat       // BC6H blocks of 16 bytes: HDR red, green and blue as unsigned half floats.
    Bc6hSfloat       // BC6H blocks of 16 bytes: HDR red, green and blue as signed half floats.
    Bc7              // Linear BC7 blocks of 16 bytes.
    Bc7Srgb          // sRGB-encoded BC7 blocks with linear alpha.
    Astc4x4          // Linear ASTC 4x4 LDR blocks of 16 bytes.
    Astc4x4Srgb      // sRGB-encoded ASTC 4x4 LDR blocks with linear alpha.
    Etc2Rgb          // Linear opaque ETC2 RGB blocks of 8 bytes.
    Etc2RgbSrgb      // sRGB-encoded opaque ETC2 RGB blocks.
    Etc2Rgba         // Linear ETC2 RGBA blocks of 16 bytes: EAC alpha, then ETC2 color.
    Etc2RgbaSrgb     // sRGB-encoded ETC2 RGBA blocks with linear alpha.
    Bgra8            // Blue, green, red and alpha in four 8-bit channels, for native window targets.
    R16Unorm         // Red as a normalized unsigned 16-bit sample.
}

impl TextureFormat
{
    // Returns the size of one texel, in bytes, or zero for a block-compressed format.
    mtd bytesPerTexel()->u32
    {
        switch me
        {
        case .R8: return 1
        case .R16Float, .R16Unorm: return 2

        case .Rgba8, .Rgba8Srgb, .Bgra8, .Rg16Float, .Depth32Float,
             .R32Float, .R32Uint, .Rg11B10Float, .Rgb10A2:
            return 4

        case .Rgba16Float, .Rg32Float, .Rg32Uint: return 8
        case .Rgba32Float: return 16

        case .Bc1, .Bc1Srgb, .Bc2, .Bc2Srgb, .Bc3, .Bc3Srgb, .Bc4,
             .Bc5, .Bc6hUfloat, .Bc6hSfloat, .Bc7, .Bc7Srgb, .Astc4x4,
             .Astc4x4Srgb, .Etc2Rgb, .Etc2RgbSrgb, .Etc2Rgba, .Etc2RgbaSrgb:
            return 0
        }
    }

    // Returns the size of one four-by-four block of a block-compressed format, in bytes, or zero
    // for a format stored texel by texel.
    mtd bytesPerBlock()->u32
    {
        switch me
        {
        case .Bc1, .Bc1Srgb, .Bc4, .Etc2Rgb, .Etc2RgbSrgb: return 8

        case .Bc2, .Bc2Srgb, .Bc3, .Bc3Srgb, .Bc5, .Bc6hUfloat, .Bc6hSfloat,
             .Bc7, .Bc7Srgb, .Astc4x4, .Astc4x4Srgb, .Etc2Rgba, .Etc2RgbaSrgb:
            return 16

        default: return 0
        }
    }

    // Reports whether the format stores four-by-four blocks rather than texels.
    mtd isCompressed()->bool => me.bytesPerBlock() != 0

    // Returns the bytes of one `width` by `height` image of the format: its texels, or its blocks.
    mtd byteCount(width, height: u32)->u64
    {
        let block = me.bytesPerBlock()
        if block
        {
            return ((cast(u64, width) + 3) / 4) * ((cast(u64, height) + 3) / 4) * block
        }

        return cast(u64, width) * height * me.bytesPerTexel()
    }

    // Returns the format that reads the same storage as sRGB-encoded color, or the format itself
    // when it has no such variant.
    mtd srgbVariant()->TextureFormat
    {
        switch me
        {
        case .Rgba8:    return .Rgba8Srgb
        case .Bc1:      return .Bc1Srgb
        case .Bc2:      return .Bc2Srgb
        case .Bc3:      return .Bc3Srgb
        case .Bc7:      return .Bc7Srgb
        case .Astc4x4:  return .Astc4x4Srgb
        case .Etc2Rgb:  return .Etc2RgbSrgb
        case .Etc2Rgba: return .Etc2RgbaSrgb
        default:        return me
        }
    }

    // Reports whether shaders can write the format as a storage image.
    mtd supportsStorage()->bool => me != .Rgba8Srgb and
                                      me != .Bgra8 and
                                      me != .Depth32Float and
                                      me != .R16Unorm and
                                      not me.isCompressed()

    // Reports whether shaders read the format as unsigned integers, through a `utexture`.
    mtd isInteger()->bool => me == .R32Uint or me == .Rg32Uint
}

// Shape of a texture.
//
// A 3D texture and a 2D array hold `depth` slices or `layers` images of the same size; a 3D
// texture is filtered between slices and its levels halve the depth too, while the layers of an
// array are separate images, as the probes of an irradiance atlas or the slices of a lookup
// table are.
enum TextureDimension
{
    Texture2D     // One image per mip level, sampled with two coordinates.
    Cube          // Six square faces per mip level, sampled with a direction.
    Texture3D     // A volume of `depth` slices per mip level, sampled with three coordinates.
    Array2D       // `layers` images per mip level, sampled with two coordinates and a layer.
}

// Coordinate wrapping of a sampler outside the zero to one range.
enum AddressMode
{
    Repeat             // The texture tiles.
    MirroredRepeat     // The texture tiles, mirrored every other time.
    ClampToEdge        // Coordinates clamp to the edge texels.
}

// Filter between the texels of one mip level.
enum FilterMode
{
    Nearest     // The nearest texel.
    Linear      // A bilinear blend of the four nearest texels.
}

// Filter between mip levels.
enum MipFilterMode
{
    None        // Only the first level of the texture is sampled.
    Nearest     // The nearest level.
    Linear      // A blend of the two nearest levels.
}

// Type of one vertex attribute in its buffer.
enum VertexFormat
{
    Float2       // Two 32-bit floats.
    Float3       // Three 32-bit floats.
    Float4       // Four 32-bit floats.
    Unorm8x4     // Four unsigned eight-bit components, each read as a float between zero and one.
    Float1       // One 32-bit float.
}

internal impl VertexFormat
{
    mtd byteCount()->u32
    {
        switch #complete me
        {
        case .Float2: return 8
        case .Float3: return 12
        case .Float4: return 16
        case .Unorm8x4, .Float1: return 4
        }
    }
}

// What the vertices of a pipeline draw.
enum PrimitiveTopology
{
    Triangles     // Three vertices for each triangle.
    Points        // A square for each vertex, with the side that its stage gives: see [[Swag.Shader.PointSize]].
}

// Faces a pipeline discards.
enum CullMode
{
    None     // Both faces are drawn.
    Back     // Back faces are discarded.
}

// Winding on screen of the faces a pipeline treats as front faces.
//
// A transform that mirrors its geometry, one with a negative determinant, reverses the winding
// its triangles have on screen; drawing it with the other winding keeps its outside facing out.
enum FrontFace
{
    CounterClockwise     // Faces wound counter-clockwise on screen are front faces.
    Clockwise            // Faces wound clockwise on screen are front faces.
}

// How a pipeline compares the depth of a fragment with the depth already in the target.
//
// A depth prepass writes the depth of the opaque scene with `Less`; the shading pass that follows
// draws the same triangles with `Equal` and writes no depth, so each sample is shaded once.
enum CompareOp
{
    Less          // The fragment is kept when it is nearer.
    LessEqual     // The fragment is kept when it is nearer or at the same depth.
    Equal         // The fragment is kept at exactly the same depth.
    Greater       // The fragment is kept when it is farther, as for drawing what the scene hides.
    Always        // The fragment is always kept.
}

// How a pipeline combines the colors it draws with those of the target.
enum BlendMode
{
    Opaque             // The drawn color replaces the target color.
    Alpha              // Premultiplied alpha: the target keeps `1 - alpha` of its color and alpha, and the drawn color is added.
    Additive           // The draw adds its color and alpha to the target.
    StraightAlpha      // Multiplies the source RGB by its alpha before adding the uncovered target color and alpha.
    DestinationOut     // Keeps the target color and alpha outside the source's coverage.
    Maximum            // Keeps the larger value of the source and target in each channel.
    ConsumeAlpha       // Mixes source and target RGB by destination alpha, then clears the written alpha.
}

// Selects the channels a pipeline writes in each color attachment.
#[Swag.EnumFlags]
enum ColorWriteMask: u32
{
    None = 0     // Preserve every channel.
    Red          // Write red.
    Green        // Write green.
    Blue         // Write blue.
    Alpha        // Write alpha.
    All = Red | Green | Blue | Alpha     // Write every channel.
}

// Describes the pixels of a texture created by [[Gpu.IDevice.createTexture]].
//
// A cube texture has square faces: `width` and `height` are equal. Level `i` of a texture is
// `width >> i` by `height >> i` texels, never less than one, and `depth >> i` slices for a 3D
// texture. A texture created with `storage` is written by shaders through the descriptors of
// [[Gpu.IDevice.createStorageTextureDescriptor]], when the device has
// [[Gpu.DeviceFeatures.storageTextures]] and the format supports it.
struct TextureDesc
{
    public
    {
        width:      u32                               // Width in texels, at least one.
        height:     u32                               // Height in texels, at least one.
        format:     TextureFormat    = .Rgba8Srgb     // Storage of each texel.
        mipmaps:    bool             = true           // Whether the device builds and samples a mip chain.
        dimension:  TextureDimension = .Texture2D     // Plain image, cube, volume or array.
        levels:     u32                               // Mip levels; zero means the full chain with `mipmaps`, one level without.
        renderable: bool                              // Whether passes may draw into it with [[Gpu.CommandList.beginTexturePass]] or [[Gpu.CommandList.beginDepthPass]].
        depth:      u32              = 1              // Slices of a 3D texture; one for any other dimension.
        layers:     u32              = 1              // Images of a 2D array; one for any other dimension.
        storage:    bool                              // Whether shaders write it as a storage image.
    }
}

impl TextureDesc
{
    // Returns the images of each level the texture holds: six faces, the layers of an array, or
    // one image, as [[Gpu.TextureView.face]] and [[Gpu.TextureView.layer]] count them.
    mtd const imageCount()->u32
    {
        switch .dimension
        {
        case .Cube:    return 6
        case .Array2D: return .layers
        default:       return 1
        }
    }
}

// Names one mip level of one face, layer or slice of a texture.
//
// Faces of a cube follow the order +X, -X, +Y, -Y, +Z, -Z, as `face` zero to five; a 2D texture has
// face zero only. The first row of a face is the row of texture coordinate `t` zero, which is the
// top of the face as a cube direction sees it: on face +X, the row toward +Y. `layer` names an
// image of a 2D array, or a slice of the level of a 3D texture, and stays zero for the other
// dimensions.
struct TextureView
{
    public
    {
        texture: TextureHandle     // Texture viewed.
        level:   u32     // Mip level, zero for the largest.
        face:    u32     // Cube face, zero for a 2D texture.
        layer:   u32     // Layer of a 2D array, or slice of a 3D texture.
    }
}

// Owns the dimensions, format and tightly packed native bytes of a device readback.
struct TexelReadback
{
    public
    {
        width:  u32               // Width of the image, in texels.
        height: u32               // Height of the image, in texels.
        format: TextureFormat     // Native encoding of one texel.
        bytes:  Array!{u8}        // Owned rows, in the order documented by the read operation.
    }
}

// Describes how a shader reads a texture, through [[Gpu.IDevice.createSampler]].
//
// The defaults tile the texture and filter it trilinearly. `maxAnisotropy` above one asks for
// anisotropic filtering; the device clamps it to what it supports, one when it supports none.
struct SamplerDesc
{
    public
    {
        addressU:      AddressMode   = .Repeat     // Wrapping of the first coordinate, `s` in glTF.
        addressV:      AddressMode   = .Repeat     // Wrapping of the second coordinate, `t` in glTF.
        addressW:      AddressMode   = .Repeat     // Wrapping of the third coordinate of a cube direction.
        magFilter:     FilterMode    = .Linear     // Filter when a texel covers several pixels.
        minFilter:     FilterMode    = .Linear     // Filter when a pixel covers several texels.
        mipFilter:     MipFilterMode = .Linear     // Filter between mip levels.
        maxAnisotropy: f32           = 1           // Largest anisotropy ratio filtered, one or more.
        compare:       bool     // Whether it compares a reference with a depth texture, passing with `LessEqual`.
    }
}

// Most color images a target, a texture pass or a pipeline draws into.
const MaxColorImages = 4_u32

// Describes an offscreen target: color images and a depth image of the same size.
//
// A target has one color image, or `colorCount` of them up to
// [[Gpu.DeviceFeatures.maxColorImages]] for a pass that writes several outputs at once, as a
// depth prepass that also stores normals and motion vectors does: fragment output `i` goes to
// color image `i`. Color image zero has `format`, and image `i` above zero has `extraFormats[i - 1]`.
// The color images of a target move between states together: one `Color` barrier covers them all.
//
// A sampled target can be read by later passes as a texture, through the descriptors of
// [[Gpu.IDevice.createTargetDescriptor]] and [[Gpu.IDevice.createTargetColorDescriptor]]. With
// `sampledDepth`, shaders also read its depth image, in the `DepthRead` state, through
// [[Gpu.IDevice.createTargetDepthDescriptor]]. When it has several samples per pixel, the device
// resolves its color images to one sample when the pass that draws into it ends. By default,
// integer attachments take sample zero and other color attachments average their samples.
// The pipeline `resolve` names can override this for color image zero.
//
// A custom resolve draws one full-screen triangle into color image zero, in a pass of its own
// after the pass ends. The device keeps a texture table entry of the multisampled image for it,
// in the `texture2DMS` shape, and pushes its index as [[Gpu.ResolveConstants]]: the fragment
// stage reads the samples with `texelFetch(prismTexture2DMS(index), texel, sample)`. Its pipeline
// reads nothing else, no vertex buffer and no other push constant; it is created with
// `pushConstantBytes` of at least the size of [[Gpu.ResolveConstants]] and attachments
// `{color: format, samples: 1, depth: false}`, writes every texel, and stays alive as long as the
// target. A target with one sample ignores it.
struct TargetDesc
{
    public
    {
        width:        u32                        // Width in pixels, at least one.
        height:       u32                        // Height in pixels, at least one.
        samples:      u32 = 1                    // Samples per pixel; the device may lower an unsupported count.
        format:       TextureFormat = .Rgba8     // Storage of color image zero; `Rgba16Float` holds linear HDR color.
        sampled:      bool                       // Whether later passes read the color images as textures.
        colorCount:   u32 = 1                    // Color images, from one to [[Gpu.MaxColorImages]].
        extraFormats: [3] TextureFormat          // Storage of color images one and above.
        sampledDepth: bool                       // Whether shaders read the depth image; with several samples, only of a count [[Gpu.DeviceFeatures.sampledDepthSamples]] holds.
        resolve:      PipelineHandle             // Pipeline that resolves color image zero of a multisampled target; none for the average of its samples.
    }
}

impl TargetDesc
{
    // Returns the format of color image `index`.
    mtd const colorFormat(index: u32)->TextureFormat => index == 0 ? .format : .extraFormats[index - 1]
}

// Push constants of the pipeline that resolves color image zero of a multisampled target
// ([[Gpu.TargetDesc.resolve]]), written by the device before it draws.
struct ResolveConstants
{
    public
    {
        samples: u32     // Texture table index of the multisampled image, read through `prismTexture2DMS`.
    }
}

// Places one attribute of the vertex shader in a bound vertex buffer.
struct VertexAttribute
{
    public
    {
        location: u32     // Shader input location.
        format:   VertexFormat     // Type of the attribute.
        slot:     u32     // Vertex buffer slot it reads from.
        offset:   u32     // Bytes from the start of a vertex to the attribute.
    }
}

// Gives the code of one shader stage: a function of the program, or a text that the device compiles.
//
// `Swag.shaderOf(f)` and a `string` convert to it, so the value goes straight in [[Gpu.ShaderSources]].
//
// - `code` is a function with a shader stage attribute that was compiled with the program. Its mistakes are errors
//   of the build, it needs neither the compiler of the device nor a cook tier, and it knows its stage,
//   its workgroup and the size of its push constants. Nothing copies the words: they stay valid as long
//   as the device, as what `Swag.shaderOf` returns does. Its specialization constants are zero.
// - `text` names a function with a shader stage attribute and the bits of its generic arguments, then holds the
//   files that declare it (see the device contract). A text whose SPIR-V a cook tier holds, such as the
//   baked set a program ships, loads without the compiler. It is borrowed during a call.
// - `files` are the texts that come right after `text`, borrowed too. The program holds them compressed, and
//   once each: stages that share their files refer to the same ones.
struct StageSource
{
    public
    {
        text:  string = ""     // Text of the stage, or its start, empty for none.
        files: [..] const PackedShaderFile = []     // Rest of the text.
        code:  maybe *const Swag.ShaderCode         // Function of the program, which `text` does not replace.
    }
}

impl StageSource
{
    // Uses the text of a stage.
    #[Swag.ConstExpr, Swag.Implicit]
    mtd opSet(value: string)
    {
        .text  = value
        .files = []
        .code  = null
    }

    // Uses the code of a function, as `Swag.shaderOf` returns it.
    #[Swag.ConstExpr, Swag.Implicit]
    mtd opSet(value: *const Swag.ShaderCode)
    {
        .text  = ""
        .files = []
        .code  = value
    }

    // Returns whether the pipeline has no such stage.
    mtd const isEmpty()->bool => .code == null and .text.count == 0

    // Returns the whole text of the stage in one piece.
    mtd const wholeText()->String
    {
        var length = .text.count
        for file in .files
        {
            length += file.size
        }

        var result: #returntype
        result.reserve(length)
        result += .text
        for file in .files
        {
            file.appendTo(ref result)
        }

        return result
    }
}

// Carries the shader stages of a pipeline, each as a function of the program or as a text.
//
// ```swag
// let blur = expect device.createComputePipeline({shaders: {compute: Swag.shaderOf(blurRows)}})
// ```
//
// A graphics pipeline draws either from a vertex stage or, on a device with
// [[Gpu.DeviceFeatures.meshShaders]], from a mesh stage and an optional task stage before it.
// A mesh pipeline reads no vertex attribute and draws with [[Gpu.CommandList.drawMeshTasks]] and
// its indirect forms.
//
// `name` names the pipeline's shaders for the tools that read the names of graphics objects: a
// debugger shows it, and the Khronos validation layer instruments only the shaders whose name
// matches its `gpuav_shaders_to_instrument` patterns when `gpuav_select_instrumented_shaders` is
// on, which keeps GPU-assisted validation fast enough to reach a failing frame. Prism names its
// pipelines after their main shader file, such as `visibilityclassify.swg`. An empty name takes the one
// of the function of the mesh, vertex or compute stage, when the program gives it as code.
struct ShaderSources
{
    public
    {
        vertex:   StageSource     // Vertex stage.
        fragment: StageSource     // Fragment stage.
        compute:  StageSource     // Compute stage of a compute pipeline.
        task:     StageSource     // Task stage of a mesh pipeline, empty for none.
        mesh:     StageSource     // Mesh stage of a mesh pipeline, which then has no vertex stage.
        name:     string = ""     // Name given to every stage of the pipeline, for debuggers and validation. Required when the stages are texts.
    }
}

impl ShaderSources
{
    // A linked pair already names both stages of a vertex pipeline.
    #[Swag.ConstExpr, Swag.Implicit]
    mtd opSet(pair: *const Swag.Shader.LinkedStages)
    {
        deref me = {vertex: pair.vertex, fragment: pair.fragment}
    }
}

internal impl ShaderSources
{
    // Returns the name of a pipeline whose main stage is `main`.
    mtd const nameFor(main: StageSource)->string fail
    {
        if .name.count
        {
            return .name
        }

        if let code = main.code where code.name.count
        {
            return code.name
        }

        fail Errors.BadParameterError{"a pipeline requires a shader name"}
    }

    // Checks the stages of a graphics pipeline that the program gives as code, and returns the most push
    // constants they read, in bytes.
    mtd const checkGraphics(name: string)->u32 fail
    {
        let vertex   = try .vertex.checkCode(.Vertex, name)
        let fragment = try .fragment.checkCode(.Fragment, name)
        let task     = try .task.checkCode(.Task, name)
        let mesh     = try .mesh.checkCode(.Mesh, name)
        try checkGraphicsVaryings(.vertex.code, .fragment.code, name)
        return Math.max(Math.max(vertex, fragment), Math.max(task, mesh))
    }
}

internal impl StageSource
{
    // Checks that code of the program is for `stage`, and returns the size of its push constants. A text is
    // checked once it is compiled, and gives zero.
    mtd const checkCode(stage: Swag.ShaderStage, name: string)->u32 fail
    {
        func nameOf(stage: Swag.ShaderStage)->string
        {
            switch stage
            {
            case .Compute:  return "compute"
            case .Vertex:   return "vertex"
            case .Fragment: return "fragment"
            case .Task:     return "task"
            case .Mesh:     return "mesh"
            }
        }

        let code = .code
        if not code
        {
            return 0
        }

        if code.stage != stage
        {
            let message = Format.toString("shader '%': the function '%' is a % shader, given as the % stage", name, code.name, nameOf(code.stage), nameOf(stage))
            fail Errors.BadParameterError{Errors.mkString(message)}
        }

        if not code.words.count
        {
            let message = Format.toString("shader '%': the function '%' has no SPIR-V, which what runs at compile time cannot read", name, code.name)
            fail Errors.BadParameterError{Errors.mkString(message)}
        }

        return code.constantSize
    }
}

// Returns the size of the push constants of a pipeline: `stated`, or `read`, what its stages read, when it is zero.
private func pushConstantsOf(stated, read: u32, name: string)->u32 fail
{
    let result = stated ? stated : read
    if result < read
    {
        let message = Format.toString("shader '%': the pipeline states % bytes of push constants, and its stages read %", name, stated, read)
        fail Errors.BadParameterError{Errors.mkString(message)}
    }

    if result > MaxPushConstantBytes
    {
        fail Errors.BadParameterError{"the push constants of the pipeline exceed the largest block the device takes"}
    }

    return result
}

// Formats of the images a graphics pipeline draws into.
//
// Vulkan and Direct3D 12 compile them into the pipeline. A sample count of zero leaves them
// unknown: such a backend then specializes the pipeline when it first draws into a target, which
// is a compilation on the frame path that std.prism.021 forbids, so state them. A pipeline that writes several
// color images states them as its target or texture pass has them: `colorCount` images, the
// first of format `color` and the others of `extraColors`. Blending and color writes apply to every
// color image unless [[Gpu.PipelineDesc.attachmentWriteMasks]] narrows its channels.
struct AttachmentLayout
{
    public
    {
        color:       TextureFormat = .Rgba8     // Format of color image zero.
        samples:     u32                        // Samples per pixel; zero when unknown.
        depth:       bool = true                // Whether the pass has a depth image, as a target has and a texture pass has not.
        noColor:     bool                       // Whether the pass has no color image, as a depth pass.
        colorCount:  u32  = 1                   // Color images, from one to [[Gpu.MaxColorImages]], unless `noColor`.
        extraColors: [3] TextureFormat          // Formats of color images one and above.
    }
}

// A rectangle in a render target or a texture level, from the top left in pixels.
//
// [[Gpu.CommandList.beginDepthPass]] accepts zero dimensions to extend to the edge.
struct PassRegion
{
    public
    {
        x:      u32     // First column.
        y:      u32     // First row.
        width:  u32     // Number of columns.
        height: u32     // Number of rows.
    }
}

internal impl PassRegion
{
    // Intersects this rectangle with the pass bounds, including an empty intersection.
    mtd const clippedTo(bounds: PassRegion)->PassRegion
    {
        let boundRight  = cast(u64, bounds.x) + bounds.width
        let boundBottom = cast(u64, bounds.y) + bounds.height
        let left        = Math.clamp(cast(u64, .x), cast(u64, bounds.x), boundRight)
        let top         = Math.clamp(cast(u64, .y), cast(u64, bounds.y), boundBottom)
        let right       = Math.min(cast(u64, .x) + .width, boundRight)
        let bottom      = Math.min(cast(u64, .y) + .height, boundBottom)
        return {
            x: cast(u32, left),
            y: cast(u32, top),
            width: right > left ? cast(u32, right - left) : 0,
            height: bottom > top ? cast(u32, bottom - top) : 0}
    }
}

// Describes a pipeline state created by [[Gpu.IDevice.createPipeline]].
//
// Slices are borrowed during the call. A pipeline reads its per-draw values from push constants
// ([[Gpu.CommandList.setPushConstants]]) and its resources from the bindless tables through
// descriptor indices those values carry; its shaders declare no other uniform or sampler.
//
// Shaders are cooked assets: a device that compiles finds their code in its cook tiers, else
// compiles it. When no tier holds `shaders` and `fallback` names stages a tier holds, such as a
// neutral permutation of the same pass baked with the program, the device creates the pipeline
// from the fallback at once, cooks `shaders` off the frame, and swaps the pipeline it builds from
// them in at a later submission, under the same handle; without a compiler the fallback stays.
// The fallback reads the same push constants and vertex inputs, or fewer of them.
struct PipelineDesc
{
    public
    {
        shaders:           ShaderSources                       // Shader stages.
        fallback:          ShaderSources                       // Stages drawn while those of `shaders` cook; empty to compile them at once.
        attributes:        [..] const VertexAttribute = []     // Vertex inputs.
        cullMode:          CullMode  = .Back                   // Faces discarded by the rasterizer.
        frontFace:         FrontFace = .CounterClockwise       // Winding of front faces on screen.
        depthTest:         bool      = true                    // Whether fragments are tested against the depth image.
        depthWrite:        bool      = true                    // Whether drawn fragments store their depth, when `depthTest` is set.
        depthCompare:      CompareOp = .Less                   // Test that keeps a fragment, when `depthTest` is set.
        colorWrite:        bool      = true                    // Whether drawn fragments store their color; off for a depth-only pass.
        alphaToCoverage:   bool                                // Whether fragment alpha selects the samples covered in a multisampled target.
        blend:             BlendMode = .Opaque                 // How drawn colors combine with the target.
        depthBias:         f32                                 // Constant added to drawn depths, in units of the smallest depth step.
        slopeBias:         f32                                 // Factor of the depth slope of a triangle added to its depths.
        attachments:       AttachmentLayout                    // Formats of the images drawn into.
        pushConstantBytes: u32                                 // Size of the push constants, at most [[Gpu.DeviceFeatures.maxPushConstantBytes]]; zero for what the stages given as code read.
    }

    // Primitives of a vertex stage; a mesh stage chooses its own. A square has no diagonal, whose pixels two triangles shade twice.
    public topology:         PrimitiveTopology = .Triangles
    public dynamicDepthBias: bool     // Shadow passes supply the bias when recording.
    public dynamicFrontFace: bool     // Material draws select the winding when binding.
    public colorWriteMask:   ColorWriteMask = .All     // Channels written when `colorWrite` is enabled.

    // Per-attachment channels, intersected with `colorWriteMask`. Different masks need
    // [[Gpu.DeviceFeatures.independentColorWrites]]. Unused masks are ignored when the attachment
    // layout is known; with an unknown layout every mask must be supported.
    public attachmentWriteMasks: [MaxColorImages] ColorWriteMask = [.All, .All, .All, .All]
}

internal impl PipelineDesc
{
    mtd const writtenChannels(index: u32 = 0)->ColorWriteMask => .colorWrite ? .colorWriteMask & .attachmentWriteMasks[index] : .None

    // An unknown layout can select any of the device's color images at draw time.
    mtd const usesIndependentColorWrites()->bool
    {
        let count = .attachments.noColor ? 0 : .attachments.samples == 0 ? MaxColorImages : Math.min(.attachments.colorCount, MaxColorImages)
        if count < 2
        {
            return false
        }
        for index in 1 until count where .writtenChannels(index) != .writtenChannels(0)
        {
            return true
        }
        return false
    }

    // Checks the stages given as code and returns the description with what they tell in the fields left empty.
    public mtd const resolved()->PipelineDesc fail
        where result from me
    {
        var result = deref me
        let name   = try .shaders.nameFor(.shaders.mesh.isEmpty() ? .shaders.vertex : .shaders.mesh)
        let read   = try .shaders.checkGraphics(name)
        result.shaders.name      = name
        result.pushConstantBytes = try pushConstantsOf(.pushConstantBytes, Math.max(read, try .fallback.checkGraphics(name)), name)
        return result
    }
}

// Describes a compute pipeline created by [[Gpu.IDevice.createComputePipeline]].
//
// Slices are borrowed during the call. The shader reads its parameters from push constants and
// its resources from the bindless tables, as a graphics pipeline of the explicit binding model
// does.
struct ComputePipelineDesc
{
    public
    {
        shaders: ShaderSources     // Only the compute stages are read.
        pushConstantBytes: u32     // Size of the push constants; zero for what a stage given as code reads.
    }
}

internal impl ComputePipelineDesc
{
    // Checks a stage given as code and returns the description with what it tells in the fields left empty.
    public mtd const resolved()->ComputePipelineDesc fail
        where result from me
    {
        var result = deref me
        let name   = try .shaders.nameFor(.shaders.compute)
        let read   = try .shaders.compute.checkCode(.Compute, name)
        result.shaders.name      = name
        result.pushConstantBytes = try pushConstantsOf(.pushConstantBytes, read, name)
        return result
    }
}

// Executes rendering work on one GPU through one graphics API.
//
// Every backend implements this explicit contract; nothing above the device layer talks to a
// graphics API. The contract is shaped after Vulkan and Direct3D 12, and Vulkan 1.3 is the one
// backend; [[Gpu.DeviceFeatures]] says what a device supports. Resources are named by
// handles that only the device creating them understands. A device is used from one thread at a
// time, the thread that created it unless the backend says otherwise. Creation reports driver
// failures through `fail`. Destroying an invalid handle does nothing.
//
// Work is recorded into [[Gpu.CommandList]] values, which are plain data: any thread records
// one, typically one per job of the frame's task graph, and the device thread submits them in
// order to a queue ([[Gpu.QueueKind]]) with [[Gpu.IDevice.submit]]. Each submission returns a
// [[Gpu.SubmitTicket]], a point on the queue's timeline that the CPU polls or waits for and
// that later submissions wait for on the GPU; [[Gpu.FrameRing]] keeps frames in flight with it.
//
// Every resource is in one [[Gpu.ResourceState]] at a time. A list moves its resources between
// states with [[Gpu.CommandList.barrier]], as the render graph computes them; the device inserts
// no barrier for them. Shaders of the explicit binding model reach textures, samplers and buffers
// through bindless tables, by the index of a [[Gpu.Descriptor]], and take their per-draw values
// from push constants.
interface IDevice
{
    // Returns what the device supports.
    mtd features()->DeviceFeatures

    // Reads the memory heaps of the device, with the budget and usage of the process in each.
    //
    // The read asks the driver: call it about once per frame, not per resource.
    mtd memoryStatus()->DeviceMemory

    // Creates a buffer of `desc.size` bytes, starting with a copy of `data`.
    //
    // `data` is empty or at most `desc.size` bytes long; bytes past it are zero. A buffer of
    // [[Gpu.MemoryKind.Readback]] memory starts in the `CopyDest` state, any other in `AnyRead`.
    mtd createBuffer(desc: BufferDesc, data: [..] const u8)->BufferHandle fail

    // Returns the bytes of a buffer of upload or readback memory, mapped while the buffer lives.
    //
    // Write upload memory only where no submitted work that reads it is still running, then call
    // [[Gpu.IDevice.flushBuffer]] before submitting work that reads the written range. Read
    // readback memory once the work that wrote it is complete, after
    // [[Gpu.IDevice.invalidateBuffer]]. Fails for a buffer of device memory.
    mtd mapBuffer(buffer: BufferHandle)->[..] u8 fail

    // Makes the CPU writes into a range of a mapped upload buffer visible to later submissions.
    mtd flushBuffer(buffer: BufferHandle, offset, size: u64) fail

    // Makes the GPU writes into a range of a mapped readback buffer visible to the CPU.
    //
    // Call it once the submission that wrote the range is complete.
    mtd invalidateBuffer(buffer: BufferHandle, offset, size: u64) fail

    // Returns the GPU address of a buffer created with `deviceAddress`, zero when the device has
    // no buffer addresses ([[Gpu.DeviceFeatures.deviceAddress]]).
    mtd bufferAddress(buffer: BufferHandle)->u64

    // Replaces `data.count` bytes of a buffer of device memory from byte `offset`.
    //
    // The bytes reach the buffer after the work submitted before the call and before the work
    // submitted after it, on every queue, like the initial data of a creation. The buffer is in
    // its resting state and stays in it. Fails when the range does not fit the buffer, or when
    // the buffer lives in upload or readback memory, which the CPU writes through
    // [[Gpu.IDevice.mapBuffer]].
    mtd writeBuffer(buffer: BufferHandle, offset: u64, data: [..] const u8) fail

    // Replaces several ranges of a buffer of device memory, as one [[Gpu.IDevice.writeBuffer]]
    // per entry of `writes` does, but ordered with other work once for them all.
    //
    // The ranges must not overlap. Prefer this over a loop of single writes when scattered
    // records of an array change together. Fails before writing anything when a range does not
    // fit the buffer.
    mtd writeBufferRanges(buffer: BufferHandle, writes: [..] const BufferWrite) fail

    // Releases a buffer.
    mtd destroyBuffer(buffer: BufferHandle)

    // Creates a texture from tightly packed rows of `desc.width` texels, first row at the top.
    //
    // `pixels` holds the first level of every face, layer or slice, one after the other in
    // [[Gpu.TextureView]] order, each in the texel layout of `desc.format`. With `desc.mipmaps`,
    // the device builds the other levels from it. An empty `pixels` leaves every level undefined,
    // to be filled with [[Gpu.IDevice.writeTexture]], drawn by a texture pass or written by
    // shaders.
    //
    // A block-compressed format holds rows of blocks, first row at the top, and the device builds
    // no levels from them: `pixels` then holds every level of the texture, largest first, each
    // with all its faces, layers or slices in [[Gpu.TextureView]] order.
    //
    // Fails when the device lacks what the description asks: a 3D texture without
    // [[Gpu.DeviceFeatures.volumeTextures]], a 2D array without
    // [[Gpu.DeviceFeatures.arrayTextures]], `storage` without
    // [[Gpu.DeviceFeatures.storageTextures]] or with a format that is not
    // [[Gpu.TextureFormat.supportsStorage]], or a block-compressed format without its feature,
    // `renderable`, or as a 3D texture.
    mtd createTexture(desc: TextureDesc, pixels: [..] const u8)->TextureHandle fail

    // Releases a texture.
    mtd destroyTexture(texture: TextureHandle)

    // Replaces one level of one face, layer or slice of a texture with tightly packed rows, first
    // row at the top.
    //
    // `pixels` holds every texel of the level in the layout of the texture's format, or every
    // block of a block-compressed format. Fails when the view or the size does not match the
    // texture.
    mtd writeTexture(view: TextureView, pixels: [..] const u8) fail

    // Copies `count` whole levels of `source` from `sourceLevel` into `target` from `targetLevel`,
    // every face, layer and slice, after the work submitted before the call and before the work
    // submitted after it.
    //
    // This is how a texture streamed by level changes its resident levels: the levels it holds
    // move into a larger texture that gains a finer level, or into a smaller one that drops it,
    // and the table entry of the new texture replaces the old one. Both textures have the same
    // format, dimension and image count, each copied level has the same size in both, and both
    // are in `ShaderRead` before and after the copy. Fails when they do not match.
    mtd copyTextureLevels(source: TextureHandle, sourceLevel: u32, target: TextureHandle, targetLevel: u32, count: u32) fail

    // Copies one level of one face, layer or slice into owned native texels.
    //
    // Waits for the GPU. Rows are tightly packed, first row of the texture view first.
    // Fails when the view is invalid, the transfer fails, or the texture is block-compressed.
    mtd readTextureTexels(view: TextureView)->TexelReadback fail

    // Appends one level of one face, layer or slice of a texture to `bytes`, as it is stored.
    //
    // Waits for the GPU. The texels come in tightly packed rows of the texture's format, first row
    // first, converted to nothing: a 16-bit float texture reads back as 16-bit floats, the layout
    // [[Gpu.IDevice.writeTexture]] takes. Fails for a block-compressed format.
    mtd readTextureBytes(view: TextureView, bytes: *Array!{u8}) fail

    // Creates a sampler state, which shaders read through [[Gpu.IDevice.createSamplerDescriptor]].
    mtd createSampler(desc: SamplerDesc)->SamplerHandle fail

    // Releases a sampler state.
    mtd destroySampler(sampler: SamplerHandle)

    // Creates an offscreen color and depth target.
    //
    // Fails when `desc.colorCount` exceeds [[Gpu.DeviceFeatures.maxColorImages]], with
    // `sampledDepth` on a device without [[Gpu.DeviceFeatures.sampledDepth]] or with a sample
    // count [[Gpu.DeviceFeatures.sampledDepthSamples]] does not hold, or when `desc.resolve`
    // names no graphics pipeline.
    mtd createTarget(desc: TargetDesc)->TargetHandle fail

    // Releases a target.
    mtd destroyTarget(target: TargetHandle)

    // Returns the description of `target`, with the sample count the device chose.
    //
    // Fails when the device does not own `target`.
    mtd targetDesc(target: TargetHandle)->TargetDesc fail

    // Returns the memory a buffer of `desc` takes when placed in a heap of buffers.
    //
    // Only buffers of device memory are placeable. Fails when `desc` does not describe a buffer
    // the device creates.
    mtd bufferMemory(desc: BufferDesc)->MemoryRequirements fail

    // Returns the memory a texture of `desc` takes when placed in a heap of images.
    //
    // Fails as [[Gpu.IDevice.createTexture]] does for `desc`.
    mtd textureMemory(desc: TextureDesc)->MemoryRequirements fail

    // Returns the memory a target of `desc` takes when placed in a heap of images: every one of its
    // images, one after the other.
    //
    // Fails as [[Gpu.IDevice.createTarget]] does for `desc`.
    mtd targetMemory(desc: TargetDesc)->MemoryRequirements fail

    // Creates a heap of `size` bytes of device memory that resources of `kind` are placed in.
    //
    // Placed resources whose ranges overlap share the memory: the caller uses at most one of them
    // at a time. The first barrier of a resource whose range another resource used before it sets
    // [[Gpu.Barrier.aliased]]. Fails when the device has no memory for the heap.
    mtd createHeap(kind: HeapKind, size: u64)->HeapHandle fail
        where ends me

    // Releases a heap once the work submitted so far is complete.
    //
    // Destroy the resources placed in it first; the heap keeps no record of them.
    mtd destroyHeap(heap: HeapHandle)

    // Creates a buffer of `desc` in the bytes of a heap of buffers from `offset`, with no content.
    //
    // A placed buffer starts in the `Undefined` state, owns no memory, and leaves the heap's memory
    // when destroyed. Fails when `desc` is not placeable ([[Gpu.IDevice.bufferMemory]]), when
    // `offset` is not a multiple of its alignment, or when its range does not fit the heap.
    mtd placeBuffer(desc: BufferDesc, heap: HeapHandle, offset: u64)->BufferHandle fail

    // Creates a texture of `desc` in the bytes of a heap of images from `offset`, with undefined
    // content.
    //
    // A placed texture starts with every level and face in the `Undefined` state: its first
    // barrier discards its content. It owns no memory and leaves the heap's memory when destroyed.
    // Fails as [[Gpu.IDevice.placeBuffer]] does, and as [[Gpu.IDevice.createTexture]] does for
    // `desc`.
    mtd placeTexture(desc: TextureDesc, heap: HeapHandle, offset: u64)->TextureHandle fail

    // Creates a target of `desc` in the bytes of a heap of images from `offset`, its images one
    // after the other, with undefined content.
    //
    // Its color and depth images start in the `Undefined` state: their first barriers discard
    // their content. It owns no memory and leaves the heap's memory when destroyed. Fails as
    // [[Gpu.IDevice.placeBuffer]] does, and as [[Gpu.IDevice.createTarget]] does for `desc`.
    mtd placeTarget(desc: TargetDesc, heap: HeapHandle, offset: u64)->TargetHandle fail

    // Compiles a pipeline state.
    //
    // Fails with the compiler log when no shader source of the device's language compiles.
    mtd createPipeline(desc: PipelineDesc)->PipelineHandle fail

    // Compiles a compute pipeline.
    //
    // Fails when the device has no compute ([[Gpu.DeviceFeatures.compute]]), and with the
    // compiler log when the compute stage of the device's language does not compile.
    mtd createComputePipeline(desc: ComputePipelineDesc)->PipelineHandle fail

    // Releases a graphics or compute pipeline.
    mtd destroyPipeline(pipeline: PipelineHandle)

    // Writes a texture into the bindless texture table and returns its entry.
    //
    // Shaders sample it by the entry's index with a sampler of the sampler table. Release the
    // entry before the texture.
    mtd createTextureDescriptor(texture: TextureHandle)->Descriptor fail

    // Writes color image zero of a sampled target into the bindless texture table.
    mtd createTargetDescriptor(target: TargetHandle)->Descriptor fail

    // Writes color image `color` of a sampled target into the bindless texture table.
    mtd createTargetColorDescriptor(target: TargetHandle, color: u32)->Descriptor fail

    // Writes the depth image of a target created with `sampledDepth` into the bindless texture
    // table.
    //
    // Shaders read it as a float texture, in the `DepthRead` state, with a plain sampler or a
    // comparison sampler; the depth of a multisampled target in the `texture2DMS` shape, with
    // `texelFetch(prismTexture2DMS(index), texel, sample)`.
    mtd createTargetDepthDescriptor(target: TargetHandle)->Descriptor fail

    // Writes one level of a texture created with `storage` into the bindless storage texture table.
    //
    // Shaders load and store its texels by the entry's index, through an image array of its
    // format and dimension that they declare with the `PRISM_IMAGE` macro of the prelude: every
    // face of a cube and every layer of an array as layers of a 2D array image, every slice of a
    // 3D texture. The texture is in the
    // `ShaderWrite` state while shaders write it and in `ShaderRead` while they only load it.
    // Fails without [[Gpu.DeviceFeatures.storageTextures]], or when the level is missing.
    mtd createStorageTextureDescriptor(texture: TextureHandle, level: u32)->Descriptor fail

    // Writes a sampler into the bindless sampler table and returns its entry.
    mtd createSamplerDescriptor(sampler: SamplerHandle)->Descriptor fail

    // Writes `size` bytes of a buffer from `offset` into the bindless buffer table.
    //
    // A zero `size` reaches to the end of the buffer. The range must be nonempty and fit within
    // [[Gpu.DeviceFeatures.maxStorageBufferBytes]]. Fails when the offset is not aligned for the
    // device, the range exceeds the buffer or the device has no storage buffers
    // ([[Gpu.DeviceFeatures.storageBuffers]]).
    mtd createBufferDescriptor(buffer: BufferHandle, offset, size: u64)->Descriptor fail

    // Writes a top level acceleration structure into the bindless acceleration structure table.
    //
    // Shaders trace rays against it with ray queries, by the entry's index. Fails without
    // [[Gpu.DeviceFeatures.rayQuery]], or for a bottom level.
    mtd createAccelerationStructureDescriptor(structure: AccelerationStructureHandle)->Descriptor fail

    // Releases a descriptor issued by this device once. Its index is available for reuse after
    // submitted work that can read it completes.
    mtd destroyDescriptor(descriptor: Descriptor)

    // Creates an acceleration structure, with the memory and scratch of its builds; its content is
    // undefined until [[Gpu.CommandList.buildAccelerationStructure]] runs.
    //
    // Fails without [[Gpu.DeviceFeatures.rayQuery]], for a bottom level without geometry or a
    // top level without instances, or when a buffer it reads was not created with the usage
    // `AccelerationInput`. The structure rests in the `AccelerationRead` state.
    mtd createAccelerationStructure(desc: AccelerationStructureDesc)->AccelerationStructureHandle fail

    // Releases an acceleration structure.
    mtd destroyAccelerationStructure(structure: AccelerationStructureHandle)

    // Returns the address of a bottom level that [[Gpu.AccelerationInstance.structure]] holds,
    // zero without [[Gpu.DeviceFeatures.rayQuery]].
    mtd accelerationStructureAddress(structure: AccelerationStructureHandle)->u64

    // Creates a pool of `count` timestamp queries, written by [[Gpu.CommandList.writeTimestamp]].
    mtd createQueryPool(count: u32)->QueryPoolHandle fail

    // Releases a query pool.
    mtd destroyQueryPool(pool: QueryPoolHandle)

    // Reads `results.count` timestamps of `pool` from query `first`, in nanoseconds.
    //
    // Waits for the GPU when the submission that wrote them is not complete: read them once its
    // ticket is. Only differences between timestamps of one queue are meaningful, and a queue that
    // writes fewer than 64 bits wraps around, so a later timestamp can read smaller. Fails when the
    // device has no timestamps or the range leaves the pool.
    mtd readTimestamps(pool: QueryPoolHandle, first: u32, results: [..] u64) fail

    // Runs the lists of `desc` in order on its queue, after the work of its waits, and returns the
    // point of the queue's timeline that completes with them.
    //
    // Rejects a foreign wait or a command naming a resource of another device before submission.
    mtd submit(desc: SubmitDesc)->SubmitTicket fail

    // Reports completion for an empty ticket or a completed submission of this device.
    // Submitted tickets may be polled while another thread records or submits work.
    mtd isComplete(ticket: SubmitTicket)->bool

    // Blocks the calling thread until the work of `ticket` is complete.
    //
    // Fails when a nonempty ticket is foreign or the device is lost.
    mtd wait(ticket: SubmitTicket) fail

    // Copies color image zero of `target`, resolved to one sample, into owned native texels.
    //
    // Waits for the GPU. Rows are tightly packed, bottom row of clip space first.
    // Fails when `target` does not belong to this device or when the transfer fails.
    mtd readTargetTexels(target: TargetHandle)->TexelReadback fail

    // Copies the color image of `target`, resolved to one sample, into a buffer of readback memory
    // from byte `offset`, after the work submitted before the call and before the work submitted
    // after it, and returns the ticket of the copy without waiting for it.
    //
    // The copy holds tightly packed rows of texels in the format of the target, the bottom row of
    // clip space first, as [[Gpu.IDevice.readTargetTexels]] orders them. Read it once the ticket is
    // complete, after [[Gpu.IDevice.invalidateBuffer]]. Fails when the buffer is not of readback
    // memory or the copy does not fit in it from `offset`.
    mtd copyTargetToBuffer(target: TargetHandle, buffer: BufferHandle, offset: u64)->SubmitTicket fail
}

// Optional capability of a [[Gpu.IDevice]] that can negotiate a target before creation.
interface ITargetSelection
{
    // Returns the description that createTarget would use, including the supported
    // sample count and whether a custom resolve can run, before allocating a target.
    mtd selectTarget(desc: TargetDesc)->TargetDesc fail
}

// Optional device service that prepares pipelines in the background for later creation.
interface IPipelinePreparation
{
    // Reports whether this device can compile text stages that are missing from its shader stores.
    mtd canCookStage()->bool

    // Starts preparing the graphics pipeline described by `desc`.
    //
    // The same device's [[Gpu.IDevice.createPipeline]] uses the prepared result when it is available.
    // Preparation can skip unsupported or already queued descriptions. Creation reports errors.
    mtd prepareGraphics(desc: PipelineDesc)
        where ends me

    // Starts preparing the compute pipeline described by `desc`.
    //
    // [[Gpu.IDevice.createComputePipeline]] uses the result with the same guarantees as
    // [[Gpu.IPipelinePreparation.prepareGraphics]].
    mtd prepareCompute(desc: ComputePipelineDesc)
        where ends me
}

// Optional device service for drawing with pipelines prepared in the background.
interface IPipelineAdoption
{
    // Returns the prepared graphics pipeline described by `desc` when it is ready.
    //
    // The caller owns the returned handle on the underlying [[Gpu.IDevice]]. Release it through
    // [[Gpu.IDevice.destroyPipeline]]. A device may start preparing on a miss. An empty
    // handle leaves the caller on its current path and permits a retry on a later frame.
    // The call neither waits for the build nor compiles a missing pipeline on the caller.
    mtd adoptGraphicsPipeline(desc: PipelineDesc)->PipelineHandle
        where ends me

    // Returns the prepared compute pipeline described by `desc` when it is ready.
    //
    // The creation and ownership guarantees match [[Gpu.IPipelineAdoption.adoptGraphicsPipeline]].
    mtd adoptComputePipeline(desc: ComputePipelineDesc)->PipelineHandle
        where ends me
}

// Reports a pipeline that a background lane still builds, to a caller that must not wait for it.
//
// The creation has asked for the pipeline: the same call succeeds once it is built.
struct PipelinePendingError
{
    public
    {
        using base: Swag.BaseError
    }
}

// Describes a background pipeline request on the device that owns it.
enum PipelineReadiness
{
    Unavailable     // This device cannot queue the given description.
    Pending         // The job is queued or running.
    Ready           // The result is ready for adoption.
    Failed          // The job finished without a usable result.
}

// Optional device service for polling pipeline preparations without taking their results.
//
// A query may start a preparation. It never waits for a job or builds a pipeline on the caller.
// A failed job stays failed on repeated polls. An explicit creation through [[Gpu.IDevice]]
// reports construction errors. Adoption through [[Gpu.IPipelineAdoption]] or explicit creation
// consumes the prepared job. A subsequent query may start a new one.
interface IPipelineReadiness
{
    // Reports the status of the graphics pipeline described by `desc`.
    //
    // When `desc.attachments.samples` is nonzero, `.Ready` includes the attachment variant
    // chosen by the device. A zero sample count defers format specialization to the first draw.
    mtd graphicsPipelineStatus(desc: PipelineDesc)->PipelineReadiness
        where ends me

    // Reports the status of the compute pipeline described by `desc`.
    mtd computePipelineStatus(desc: ComputePipelineDesc)->PipelineReadiness
        where ends me
}

// Places a GPU timestamp on the CPU's monotonic clock. The zero value has no sample.
struct CalibratedTimestamp
{
    public
    {
        monotonicNs:    u64     // Estimated value on the CPU's monotonic clock, in nanoseconds.
        maxDeviationNs: u64     // Maximum deviation of the clock sample, in nanoseconds.
    }
}

impl CalibratedTimestamp
{
    // Reports whether both clocks were sampled together.
    mtd const isValid()->bool => .maxDeviationNs != 0
}

// Optional device capability for relating GPU and CPU events.
interface ITimestampCalibration
{
    // Converts a recent graphics queue timestamp from [[Gpu.IDevice.readTimestamps]].
    //
    // The sample must be within half the queue timestamp's wrap period of the current time.
    // Returns the zero value when the clock domains cannot be sampled together.
    mtd calibrateTimestamp(nanoseconds: u64)->CalibratedTimestamp
}

// Counts the GPU work of a pass. A device can invoke shaders for work later discarded.
struct PipelineStatistics
{
    public
    {
        inputPrimitives:     u64      // Primitives assembled from the submitted draw input.
        vertexInvocations:   u64      // Vertex shader invocations.
        clippingInvocations: u64      // Primitives processed by clipping.
        clippingPrimitives:  u64      // Primitives emitted by clipping.
        fragmentInvocations: u64      // Fragment shader invocations.
        computeInvocations:  u64      // Compute shader invocations.
        measured:            bool     // Whether the device returned this sample.
    }
}

// Optional device capability for measuring the work of command lists.
interface IPipelineStatistics
{
    // Creates `count` pipeline statistics queries for lists submitted to `queue`.
    //
    // Fails when the device has no pipeline statistics, the count is zero or the queue is
    // [[Gpu.QueueKind.Transfer]]. Release the pool with [[Gpu.IDevice.destroyQueryPool]].
    mtd createPipelineStatisticsPool(queue: QueueKind, count: u32)->QueryPoolHandle fail
        where ends me

    // Resets the first `count` queries so they can be written again.
    //
    // Submissions using these queries need to be complete. Fails when the range leaves the pool.
    mtd resetPipelineStatistics(pool: QueryPoolHandle, count: u32) fail

    // Copies the statistics from `first` for `results.count` queries without waiting.
    //
    // Fails when the range leaves the pool or the results are unavailable. A compute-only queue
    // reports zero for graphics counters.
    mtd readPipelineStatistics(pool: QueryPoolHandle, first: u32, results: [..] PipelineStatistics) fail
}

#[Swag.Inline]
public func monotonicTicksToNanoseconds(ticks: u64)->u64
{
    let frequency = Time.monotonicFrequency()
    return (ticks / frequency) * 1_000_000_000 + ((ticks % frequency) * 1_000_000_000) / frequency
}
