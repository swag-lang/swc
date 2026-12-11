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

impl BufferHandle   { mtd const isValid()->bool => .id != 0 }
impl TextureHandle  { mtd const isValid()->bool => .id != 0 }
impl TargetHandle   { mtd const isValid()->bool => .id != 0 }
impl PipelineHandle { mtd const isValid()->bool => .id != 0 }

// Says how a buffer is bound.
enum BufferUsage
{
    Vertex      // Per-vertex attributes, bound with [[Prism.CommandList.setVertexBuffer]].
    Index       // Vertex indices, bound with [[Prism.CommandList.setIndexBuffer]].
}

// Width of one vertex index.
enum IndexFormat
{
    U16     // Unsigned 16-bit indices.
    U32     // Unsigned 32-bit indices.
}

// Storage of a texel.
enum TextureFormat
{
    Rgba8       // Linear 8-bit red, green, blue and alpha.
    Rgba8Srgb   // sRGB-encoded 8-bit color with linear alpha, decoded when sampled.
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
struct TextureDesc
{
    public
    {
        width:   u32                           // Width in texels, at least one.
        height:  u32                           // Height in texels, at least one.
        format:  TextureFormat = .Rgba8Srgb    // Storage of each texel.
        mipmaps: bool = true                   // Whether the device builds and samples a mip chain.
    }
}

// Storage of the color image of a target.
enum TargetFormat
{
    Rgba8           // Linear 8-bit red, green, blue and alpha, written and read back as is.
    Rgba16Float     // 16-bit floats per channel, for linear high-dynamic-range color.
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
        format:  TargetFormat = .Rgba8     // Storage of the color image.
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
    mtd createBuffer(usage: BufferUsage, data: [..] const u8)->BufferHandle fail

    // Releases a buffer.
    mtd destroyBuffer(buffer: BufferHandle)

    // Creates a texture from tightly packed rows of `desc.width` texels, first row at the top.
    mtd createTexture(desc: TextureDesc, pixels: [..] const u8)->TextureHandle fail

    // Releases a texture.
    mtd destroyTexture(texture: TextureHandle)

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
