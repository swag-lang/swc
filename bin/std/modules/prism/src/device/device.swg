#global public

using Core

// Names a GPU buffer created by an [[Prism.IDevice]]; the zero value names nothing.
struct BufferHandle
{
    id: u32
}

// Names a sampled GPU texture created by an [[Prism.IDevice]]; the zero value names nothing.
struct TextureHandle
{
    id: u32
}

// Names an offscreen color and depth target created by an [[Prism.IDevice]]; the zero value names nothing.
struct TargetHandle
{
    id: u32
}

// Names a pipeline state created by an [[Prism.IDevice]]; the zero value names nothing.
struct PipelineHandle
{
    id: u32
}

// Names a sampler state created by an [[Prism.IDevice]]; the zero value names the texture's default sampling.
struct SamplerHandle
{
    id: u32
}

impl BufferHandle   { mtd const isValid()->bool => .id != 0 }
impl TextureHandle  { mtd const isValid()->bool => .id != 0 }
impl TargetHandle   { mtd const isValid()->bool => .id != 0 }
impl PipelineHandle { mtd const isValid()->bool => .id != 0 }
impl SamplerHandle  { mtd const isValid()->bool => .id != 0 }

// Says how a buffer is bound.
enum BufferUsage
{
    Vertex      // Per-vertex attributes, bound with [[Prism.CommandList.setVertexBuffer]].
    Index       // Vertex indices, bound with [[Prism.CommandList.setIndexBuffer]].
    Texels      // Records shaders read as texels of four 32-bit words, bound with [[Prism.CommandList.setBuffer]].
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
// a display. Their texels are uploaded as native-endian IEEE 754 samples.
enum TextureFormat
{
    Rgba8           // Linear 8-bit red, green, blue and alpha.
    Rgba8Srgb       // sRGB-encoded 8-bit color with linear alpha, decoded when sampled.
    Rgba16Float     // Red, green, blue and alpha as 16-bit floats.
    Rgba32Float     // Red, green, blue and alpha as 32-bit floats.
    Rg16Float       // Red and green as 16-bit floats; blue reads as zero and alpha as one.
    Depth32Float    // Depth as a 32-bit float, drawn by depth passes and read through comparison samplers.
}

impl TextureFormat
{
    // Returns the size of one texel, in bytes.
    func bytesPerTexel(me)->u32
    {
        switch me
        {
        case .Rgba8, .Rgba8Srgb, .Rg16Float, .Depth32Float:
            return 4
        case .Rgba16Float:
            return 8
        case .Rgba32Float:
            return 16
        }
    }
}

// Shape of a texture.
enum TextureDimension
{
    Texture2D   // One image per mip level, sampled with two coordinates.
    Cube        // Six square faces per mip level, sampled with a direction.
}

// Coordinate wrapping of a sampler outside the zero to one range.
enum AddressMode
{
    Repeat              // The texture tiles.
    MirroredRepeat      // The texture tiles, mirrored every other time.
    ClampToEdge         // Coordinates clamp to the edge texels.
}

// Filter between the texels of one mip level.
enum FilterMode
{
    Nearest     // The nearest texel.
    Linear      // A bilinear blend of the four nearest texels.
}

// Comparison a sampler makes between a reference depth and a depth texel.
//
// A comparison sampler returns one where the comparison holds and zero elsewhere, and its linear
// filter blends those results across the nearest texels, the hardware percentage-closer filter
// that shadow maps use.
enum CompareMode
{
    None            // Sampling returns the texel itself.
    LessEqual       // One where the reference depth is less than or equal to the texel.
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
    Float2      // Two 32-bit floats.
    Float3      // Three 32-bit floats.
    Float4      // Four 32-bit floats.
}

// Faces a pipeline discards.
enum CullMode
{
    None        // Both faces are drawn.
    Back        // Back faces are discarded.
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

// How a pipeline combines the colors it draws with those of the target.
enum BlendMode
{
    Opaque      // The drawn color replaces the target color.
    Alpha       // Premultiplied alpha: the target keeps `1 - alpha` of its color and alpha, and the drawn color is added.
}

// Describes the pixels of a texture created by [[Prism.IDevice.createTexture]].
//
// A cube texture has square faces: `width` and `height` are equal. Level `i` of a texture is
// `width >> i` by `height >> i` texels, never less than one. A `Depth32Float` texture is drawn by
// [[Prism.CommandList.beginDepthPass]] when it is renderable; the device builds no mips for it.
struct TextureDesc
{
    public
    {
        width:      u32                             // Width in texels, at least one.
        height:     u32                             // Height in texels, at least one.
        format:     TextureFormat = .Rgba8Srgb      // Storage of each texel.
        mipmaps:    bool = true                     // Whether the device builds and samples a mip chain.
        dimension:  TextureDimension = .Texture2D   // Plain image or cube.
        levels:     u32                             // Mip levels; zero means the full chain with `mipmaps`, one level without.
        renderable: bool                            // Whether passes may draw into it with [[Prism.CommandList.beginTexturePass]] or [[Prism.CommandList.beginDepthPass]].
    }
}

// Names one mip level of one face of a texture.
//
// Faces of a cube follow the order +X, -X, +Y, -Y, +Z, -Z, as `face` zero to five; a 2D texture has
// face zero only. The first row of a face is the row of texture coordinate `t` zero, which is the
// top of the face as a cube direction sees it: on face +X, the row toward +Y.
struct TextureView
{
    public
    {
        texture: TextureHandle     // Texture viewed.
        level:   u32               // Mip level, zero for the largest.
        face:    u32               // Cube face, zero for a 2D texture.
    }
}

// A rectangle of texels of a level that a depth pass draws into; the zero value covers the level.
//
// `x` and `y` count from the first texel of the level, the first row being the one of texture
// coordinate `t` zero.
struct PassRegion
{
    public
    {
        x:      u32     // First column.
        y:      u32     // First row.
        width:  u32     // Columns, zero for the whole level.
        height: u32     // Rows, zero for the whole level.
    }
}

// Describes how a shader reads a texture, through [[Prism.IDevice.createSampler]].
//
// The defaults tile the texture and filter it trilinearly. `maxAnisotropy` above one asks for
// anisotropic filtering; the device clamps it to what it supports, one when it supports none.
struct SamplerDesc
{
    public
    {
        addressU:      AddressMode = .Repeat      // Wrapping of the first coordinate, `s` in glTF.
        addressV:      AddressMode = .Repeat      // Wrapping of the second coordinate, `t` in glTF.
        addressW:      AddressMode = .Repeat      // Wrapping of the third coordinate of a cube direction.
        magFilter:     FilterMode = .Linear       // Filter when a texel covers several pixels.
        minFilter:     FilterMode = .Linear       // Filter when a pixel covers several texels.
        mipFilter:     MipFilterMode = .Linear    // Filter between mip levels.
        maxAnisotropy: f32 = 1                    // Largest anisotropy ratio filtered, one or more.
        compare:       CompareMode = .None        // Depth comparison of a sampler reading a depth texture.
    }
}

// Describes an offscreen target: one color image and a depth image of the same size.
//
// A sampled target can be read by later passes as a texture, bound with
// [[Prism.CommandList.setTexture]]. When it has several samples per pixel, the device resolves
// its color image to one sample when the pass that draws into it ends.
struct TargetDesc
{
    public
    {
        width:   u32                       // Width in pixels, at least one.
        height:  u32                       // Height in pixels, at least one.
        samples: u32 = 1                   // Samples per pixel; the device may lower an unsupported count.
        format:  TextureFormat = .Rgba8    // Storage of the color image; `Rgba16Float` holds linear HDR color.
        sampled: bool                      // Whether later passes read the color image as a texture.
    }
}

// Places one attribute of the vertex shader in a bound vertex buffer.
struct VertexAttribute
{
    public
    {
        location: u32              // Shader input location.
        format:   VertexFormat     // Type of the attribute.
        slot:     u32              // Vertex buffer slot it reads from.
        offset:   u32              // Bytes from the start of a vertex to the attribute.
    }
}

// Carries the shader stages of a pipeline, one source per shading language.
//
// The portable layer supplies every language it has; a backend compiles the one it reads and
// fails when that one is missing. OpenGL reads GLSL 3.30.
struct ShaderSources
{
    public
    {
        glslVertex:   string     // GLSL vertex stage.
        glslFragment: string     // GLSL fragment stage.
    }
}

// Describes a pipeline state created by [[Prism.IDevice.createPipeline]].
//
// Slices are borrowed during the call. Uniform block `i` of `uniformBlocks` is bound at binding
// `i` of [[Prism.CommandList.setUniforms]], and sampler `i` of `samplers` at unit `i` of
// [[Prism.CommandList.setTexture]]. Uniform blocks use the std140 layout.
struct PipelineDesc
{
    public
    {
        shaders:       ShaderSources                  // Shader stages.
        attributes:    [..] const VertexAttribute = []     // Vertex inputs.
        uniformBlocks: [..] const string = []         // Uniform block names, by binding.
        samplers:      [..] const string = []         // Sampler names, by texture unit.
        cullMode:      CullMode = .Back               // Faces discarded by the rasterizer.
        frontFace:     FrontFace = .CounterClockwise  // Winding of front faces on screen.
        depthTest:     bool = true                    // Whether fragments farther than the depth image are discarded.
        depthWrite:    bool = true                    // Whether drawn fragments store their depth, when `depthTest` is set.
        blend:         BlendMode = .Opaque            // How drawn colors combine with the target.
        depthBias:     f32                            // Constant added to drawn depths, in units of the smallest depth step.
        slopeBias:     f32                            // Factor of the depth slope of a triangle added to its depths.
    }
}

// Executes rendering work on one GPU through one graphics API.
//
// Every backend implements this explicit contract; nothing above the device layer talks to a
// graphics API. Resources are named by handles that only the device creating them understands.
// A device is used from one thread at a time, the thread that created it unless the backend
// says otherwise. Creation reports driver failures through `fail`. Destroying an invalid handle
// does nothing. Commands are recorded in a [[Prism.CommandList]] and run by
// [[Prism.IDevice.submit]].
interface IDevice
{
    // Creates a buffer holding a copy of `data`.
    //
    // A `Texels` buffer holds a whole number of 16-byte texels; the device fails when it cannot
    // hold that many.
    mtd createBuffer(usage: BufferUsage, data: [..] const u8)->BufferHandle fail

    // Releases a buffer.
    mtd destroyBuffer(buffer: BufferHandle)

    // Replaces `data.count` bytes of `buffer` from byte `offset` with `data`.
    //
    // Following submissions read the new bytes. Fails when the range passes the end of the buffer.
    mtd writeBuffer(buffer: BufferHandle, offset: u64, data: [..] const u8) fail

    // Creates a texture from tightly packed rows of `desc.width` texels, first row at the top.
    //
    // `pixels` holds the first level of every face, faces one after the other in
    // [[Prism.TextureView]] order, each in the texel layout of `desc.format`. With `desc.mipmaps`,
    // the device builds the other levels from it. An empty `pixels` leaves every level undefined,
    // to be filled with [[Prism.IDevice.writeTexture]] or drawn by a texture pass.
    mtd createTexture(desc: TextureDesc, pixels: [..] const u8)->TextureHandle fail

    // Releases a texture.
    mtd destroyTexture(texture: TextureHandle)

    // Replaces one level of one face of a texture with tightly packed rows, first row at the top.
    //
    // `pixels` holds every texel of the level in the layout of the texture's format. Fails when
    // the view or the size does not match the texture.
    mtd writeTexture(view: TextureView, pixels: [..] const u8) fail

    // Copies one level of one face of a texture into a new RGBAF32 image.
    //
    // Waits for the GPU. Channels missing from the texture's format read as zero, and alpha as
    // one. The image rows follow the [[Pixel.Image]] convention, so its top row is the first row
    // of the face.
    mtd readTexture(view: TextureView)->Pixel.Image fail

    // Creates a sampler state, bound beside a texture by [[Prism.CommandList.setTexture]].
    mtd createSampler(desc: SamplerDesc)->SamplerHandle fail

    // Releases a sampler state.
    mtd destroySampler(sampler: SamplerHandle)

    // Creates an offscreen color and depth target.
    mtd createTarget(desc: TargetDesc)->TargetHandle fail

    // Releases a target.
    mtd destroyTarget(target: TargetHandle)

    // Returns the description of `target`, with the sample count the device chose.
    //
    // Fails when the device does not own `target`.
    mtd targetDesc(target: TargetHandle)->TargetDesc fail

    // Compiles a pipeline state.
    //
    // Fails with the compiler log when no shader source of the device's language compiles.
    mtd createPipeline(desc: PipelineDesc)->PipelineHandle fail

    // Releases a pipeline state.
    mtd destroyPipeline(pipeline: PipelineHandle)

    // Runs the recorded commands in order.
    //
    // Fails when a command names a resource the device does not own.
    mtd submit(commands: *const CommandList) fail

    // Copies the color image of `target`, resolved to one sample, into a new RGBA8 image.
    //
    // Waits for the GPU. The image rows follow the [[Pixel.Image]] convention. Floating-point
    // colors are clamped to the range from 0 to 1.
    mtd readTarget(target: TargetHandle)->Pixel.Image fail
}
