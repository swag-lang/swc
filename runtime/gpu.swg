#global #[Swag.StrictSafety, Swag.NeverLocks]

// What only a device of the machine computes, for the functions with a shader stage attribute and those that they call.
//
// The compiler implements these functions. They have no meaning on a processor, where a call to one of them stops the
// program.
#global namespace Swag.Shader

// The stage that starts a shader function.
public alias Stage = Swag.ShaderStage

// Compiled SPIR-V and the information the device needs to run it.
public alias Code = Swag.ShaderCode

// Returns the compiled code of a named shader, including a specialization of a generic entry.
#[Swag.Macro]
public func of(entry: #code)->*const Code
{
    return Swag.shaderOf(entry)
}

// Returns the compiled code of a named shader after checking the exact push constant type.
#[Swag.Macro]
public func of!{Push}(entry: #code)->*const Code
{
    return Swag.shaderOf(entry, Push)
}

// Also verifies the stage before a typed binding records the command.
#[Swag.Macro]
public func of!{Push, Wanted: Stage}(entry: #code)->*const Code
{
    return Swag.shaderOf(entry, Push, Wanted)
}

// A vertex and fragment stage checked together at compile time.
public struct LinkedStages
{
    #[Swag.View]
    public readonly
    {
        vertex:   *const Code     // Vertex stage checked with the fragment stage.
        fragment: *const Code     // Fragment stage checked with the vertex stage.
    }
}

// Checks that every user input of the fragment has a compatible vertex output
// at its location. Field names may differ, and unused outputs are allowed.
#[Swag.Macro]
public func link(vertex, fragment: #code)->*const LinkedStages
{
    return Swag.__shaderLink(vertex, fragment)
}

// Also checks the fragment push type and any push type the vertex declares.
#[Swag.Macro]
public func link!{Push}(vertex, fragment: #code)->*const LinkedStages
{
    return Swag.__shaderLink(vertex, fragment, Push)
}

// Runs a compute shader in workgroups of `x` by `y` by `z` invocations. Each shader stage compiles to SPIR-V.
//
// Its parameters are structures, each one there or not: what the previous stage gives, which [[Swag.Shader.StageInput]] or a
// field attribute tells, and its push constants. What it returns goes to the next stage.
//
// A task or a mesh stage returns nothing. It writes behind its parameters that are pointers instead:
//
// - `*T` is what a task stage gives to the mesh stage, which gets it as a `*const T`. Both can leave it out.
// - `*[N] T` is the vertices of a mesh stage when a field of `T` is a position, at most `N` of them.
// - `*[N] #simd [3] u32` is the triangles, each one the places of its three vertices.
// - `*[N] T` of another structure is what each triangle has of its own.
//
// [[Swag.Shader.setMeshOutputs]] and [[Swag.Shader.emitMeshTasks]] tell how many there are.
//
// It can have generic parameters that are constants: `Swag.shaderOf` then names it with its arguments, and each list
// of them makes a module. A `tls` variable is one of each invocation, and starts with its initial value.
//
// It can use the functions of [[Swag.Shader]], and any function of the program whose code has a meaning there: no
// allocation, no error, no recursion. A processor cannot call it.
// ```swag
// #[Swag.Shader.Compute(64)]
// func double(push: DoublePush)
// {
//     let index  = Swag.Shader.globalInvocationId().x
//     let values = Swag.Shader.buffer!{f32}(0, 0, push.values)
//     values[index] *= 2
// }
// ```
#[Swag.AttrUsage(Swag.AttributeUsage.Function)]
attr Compute(x: u32 = 1, y: u32 = 1, z: u32 = 1)

// Runs once per vertex and returns the fields passed to the fragment stage.
#[Swag.AttrUsage(Swag.AttributeUsage.Function)]
attr Vertex()

// Runs for each covered fragment and returns its colors.
#[Swag.AttrUsage(Swag.AttributeUsage.Function)]
attr Fragment()

// Starts mesh workgroups from a workgroup of `x` by `y` by `z` invocations.
#[Swag.AttrUsage(Swag.AttributeUsage.Function)]
attr Task(x: u32 = 1, y: u32 = 1, z: u32 = 1)

// Produces vertices and triangles from a workgroup of `x` by `y` by `z` invocations.
#[Swag.AttrUsage(Swag.AttributeUsage.Function)]
attr Mesh(x: u32 = 1, y: u32 = 1, z: u32 = 1)

// Interpolates a field between vertices in perspective. This is the default for floats.
//
// `location` is the number that the fields of the two stages share. Without one, a field takes the one after the field
// before it, from zero on. The roles that the device knows, such as `Position`, have none.
// ```swag
// struct PointVaryings
// {
//     #[Swag.Shader.Position]
//     position: #simd [4] f32
//     local:    #simd [2] f32
// }
// ```
#[Swag.AttrUsage(Swag.AttributeUsage.StructVariable)]
attr Smooth(location: u32 = Swag.U32.Max)

// Interpolates the field on the screen, without perspective.
#[Swag.AttrUsage(Swag.AttributeUsage.StructVariable)]
attr Linear(location: u32 = Swag.U32.Max)

// As `Smooth`, at each sample of a pixel instead of once for all.
#[Swag.AttrUsage(Swag.AttributeUsage.StructVariable)]
attr Sample(location: u32 = Swag.U32.Max)

// Uses the value of the first vertex everywhere. Integers are always flat.
#[Swag.AttrUsage(Swag.AttributeUsage.StructVariable)]
attr Flat(location: u32 = Swag.U32.Max)

// Is the one that a mesh stage gives to the whole triangle.
#[Swag.AttrUsage(Swag.AttributeUsage.StructVariable)]
attr PerPrimitive(location: u32 = Swag.U32.Max)

// Place of a vertex in clip space, which each vertex stage gives.
#[Swag.AttrUsage(Swag.AttributeUsage.StructVariable)]
attr Position()

// Marks a position that must have the same bits when computed alike by different shaders.
#[Swag.AttrUsage(Swag.AttributeUsage.StructVariable)]
attr StrictPosition()

// Side in pixels of the square that a pipeline of points draws around the place of a vertex.
//
// A square covers a block of pixels once. Two triangles shade the pixels beside their common side twice, which is a
// quarter of a block of 8 by 8.
#[Swag.AttrUsage(Swag.AttributeUsage.StructVariable)]
attr PointSize()

// Depth of a fragment, instead of the one of the triangle.
#[Swag.AttrUsage(Swag.AttributeUsage.StructVariable)]
attr Depth()

// Number of a triangle that a mesh stage gives, which [[Swag.Shader.primitiveIndex]] reads.
#[Swag.AttrUsage(Swag.AttributeUsage.StructVariable)]
attr PrimitiveIndex()

// Tells that a parameter of a shader is what the previous stage gives, when no field of it has a
// field attribute. For a vertex, it is what the buffers of vertices hold.
#[Swag.AttrUsage(Swag.AttributeUsage.FunctionParameter)]
attr StageInput()

// Tells that a parameter of a shader holds what the program chooses when it makes a pipeline, rather than when
// it draws.
//
// The device compiles the shader for these values, so a choice between them costs nothing. Each 32 bits of the
// structure are a specialization constant of the module, whose id is their place: 0 for the first ones, then 1. One
// that the program does not give is zero.
#[Swag.AttrUsage(Swag.AttributeUsage.FunctionParameter)]
attr Specialize()

// Makes the depth test before a fragment shader runs, even when it discards or writes to a memory.
#[Swag.AttrUsage(Swag.AttributeUsage.Function)]
attr EarlyDepthTest()

// Requests round-to-nearest-even, subnormal preservation and preservation of signed zeros,
// infinities and NaNs for 32-bit floating-point operations throughout a shader entry point.
// This also applies [[Swag.StrictFloat]] to the entry point. The device needs all three
// float controls. This does not impose an accuracy guarantee on transcendental functions.
#[Swag.AttrUsage(Swag.AttributeUsage.Function)]
attr StrictFloat32()

// Returns the address of the first element of a buffer that a table of descriptors holds.
//
// `set` and `binding` name the table, and are constants. `index` is the place of the buffer in it.
// ```swag
// let lights = Shader.buffer!{Light}(0, 2, push.lights)
// let first  = lights[0]
// ```
func buffer!{T}(set, binding, index: u32)->[*] T

// Does the same for a buffer that nothing writes while the shader runs, whichever table it is reached through.
//
// A device can then read it once for many invocations, and in another order than the program.
func readBuffer!{T}(set, binding, index: u32)->[*] const T

// Does the same for a buffer that several invocations read and write at the same time: each one sees what the others wrote.
//
// It tells nothing about the order in which they see it: see [[Swag.Shader.memoryBarrier]]. A device goes further to find such
// memory, and has nothing to gain from it when an invocation reads only what it wrote.
func coherentBuffer!{T}(set, binding, index: u32)->[*] T

// Image of two dimensions that a shader reads, which only an address names.
struct Texture2D
{
    private unused: u32
}

// Images of two dimensions that have the same size, which only an address names. The last coordinate is the number of one.
struct Texture2DArray
{
    private unused: u32
}

// Image of two dimensions that holds several samples of each pixel, which only an address names. No sampler reads it.
struct Texture2DMultisampled
{
    private unused: u32
}

// Image of two dimensions whose texels are integers, which only an address names. No sampler reads it.
struct Texture2DInteger
{
    private unused: u32
}

// Image of three dimensions that a shader reads, which only an address names.
struct Texture3D
{
    private unused: u32
}

// Six images around a point, which only an address names. Its coordinates are a direction from this point.
struct TextureCube
{
    private unused: u32
}

// Way to read between the texels of a texture, which only an address names.
struct Sampler
{
    private unused: u32
}

// Image of two dimensions that a shader reads and writes texel by texel, which only an address names.
struct Image2D
{
    private unused: u32
}

// A storage view of equal-sized layers. The third coordinate is relative to the first layer in the view.
struct Image2DArray
{
    private unused: u32
}

// Image of three dimensions that a shader reads and writes texel by texel, which only an address names.
struct Image3D
{
    private unused: u32
}

// Names how the texels of an image are in memory: the channels, the bits of each one, and `F` for floats.
enum ImageFormat: u32
{
    Rgba32F
    Rgba16F
    R32F
    Rgba8
    Rg32F
    Rg16F
    R16F
}

// Names the kind of descriptor used by a shader stage.
enum ResourceKind: u8
{
    Buffer
    ReadBuffer
    CoherentBuffer
    Texture
    Sampler
    Image
}

// Describes all operations that may reach a descriptor. An atomic update also sets Read and Write.
#[Swag.EnumFlags]
enum Access: u8
{
    Read   = 1
    Write  = 2
    Atomic = 4
}

// The numeric family of a varying that connects graphics shader stages.
enum VaryingKind: u8
{
    Float
    Integer
}

// How a fragment stage obtains a value from a graphics primitive.
enum Interpolation: u8
{
    Smooth           // Perspective-correct interpolation.
    Linear           // Interpolation in screen coordinates.
    Sample           // Evaluation at each covered sample.
    Flat             // Value of the provoking vertex.
    PerPrimitive     // Value supplied for the whole primitive.
}

// Declares the shape of one user varying at a shader interface location.
struct Varying
{
    public
    {
        location:      u32               // First location the value occupies.
        arrayLength:   u32               // Element count for an array, zero for a scalar or vector.
        width:         u8                // Bit width of a component.
        lanes:         u8                // Number of components in one element, one for a scalar.
        kind:          VaryingKind       // Numeric family of one component.
        interpolation: Interpolation     // How a fragment receives the value.
    }
}

// The storage view expected by an image access. Unknown imposes no dimension check.
enum ImageDimension: u8
{
    Unknown
    Image2D
    Image2DArray
    Image3D
}

// Describes a table access after shader specialization and inlining.
//
// With [[Swag.ShaderCode.hasResourceInfo]], read a u32 at descriptorOffset in the actual push
// constants to find the descriptor. Two fields may resolve to the same storage.
// [[Swag.ShaderCode.hasResourceTableInfo]] also describes tables reached through indirect indices.
// To order an indirect access, include every resource the index can select.
struct Resource
{
    public
    {
        set:              u32                // Descriptor set
        binding:          u32                // Binding of the table
        descriptorOffset: u32                // Byte offset of the descriptor index, or Swag.U32.Max for an indirect index
        stride:           u32                // Bytes per buffer element, or zero for other resources
        format:           ImageFormat        // Storage texel format, only meaningful for Image
        kind:             ResourceKind       // Kind of the table
        access:           Access             // Union of the possible operations
        dimension:        ImageDimension     // Expected storage image view, Unknown for other resources
    }
}

// Returns a texture that a table of descriptors holds.
//
// `set` and `binding` name the table, and are constants. `index` is the place of the texture in it.
func texture2D(set, binding, index: u32)->*const Texture2D
func texture2DArray(set, binding, index: u32)->*const Texture2DArray
func texture2DMultisampled(set, binding, index: u32)->*const Texture2DMultisampled
func texture2DInteger(set, binding, index: u32)->*const Texture2DInteger
func texture3D(set, binding, index: u32)->*const Texture3D
func textureCube(set, binding, index: u32)->*const TextureCube

// Returns a sampler that a table of descriptors holds, as [[Swag.Shader.texture2D]] does for a texture.
func sampler(set, binding, index: u32)->*const Sampler

// Returns an image that a table of descriptors holds. `format` is a constant, which must be the one of the image.
func image2D(set, binding, index: u32, format: ImageFormat)->*Image2D

// Returns a storage image array. The layer coordinate starts at zero in the selected view.
func image2DArray(set, binding, index: u32, format: ImageFormat)->*Image2DArray
func image3D(set, binding, index: u32, format: ImageFormat)->*Image3D

// Reads a texture between its texels, at the coordinates `at` that go from zero to one.
//
// The mip level is the one whose texels have the size of a pixel, from the way the coordinates change between neighbor
// pixels. Only a fragment has some: see [[Swag.Shader.dFdx]]. `bias` is added to it, so a negative one reads smaller texels.
func sample(texture: *const Texture2D, sampler: *const Sampler, at: #simd [2] f32, bias: f32 = 0)->#simd [4] f32
func sample(texture: *const Texture2DArray, sampler: *const Sampler, at: #simd [3] f32, bias: f32 = 0)->#simd [4] f32
func sample(texture: *const Texture3D, sampler: *const Sampler, at: #simd [3] f32, bias: f32 = 0)->#simd [4] f32
func sample(texture: *const TextureCube, sampler: *const Sampler, at: #simd [3] f32, bias: f32 = 0)->#simd [4] f32

// Reads a texture between its texels, at the coordinates `at` that go from zero to one, in the mip level `level`.
// ```swag
// let color = Shader.sampleLevel(Shader.texture2D(0, 0, push.color), Shader.sampler(0, 1, push.linear), uv, 0)
// ```
func sampleLevel(texture: *const Texture2D, sampler: *const Sampler, at: #simd [2] f32, level: f32)->#simd [4] f32
func sampleLevel(texture: *const Texture2DArray, sampler: *const Sampler, at: #simd [3] f32, level: f32)->#simd [4] f32
func sampleLevel(texture: *const Texture3D, sampler: *const Sampler, at: #simd [3] f32, level: f32)->#simd [4] f32
func sampleLevel(texture: *const TextureCube, sampler: *const Sampler, at: #simd [3] f32, level: f32)->#simd [4] f32

// Reads a texture between its texels, as [[Swag.Shader.sample]] would where the coordinates change by `dx` in a row of pixels
// and by `dy` in a column.
func sampleGradient(texture: *const Texture2D, sampler: *const Sampler, at, dx, dy: #simd [2] f32)->#simd [4] f32
func sampleGradient(texture: *const Texture2DArray, sampler: *const Sampler, at: #simd [3] f32, dx, dy: #simd [2] f32)->#simd [4] f32
func sampleGradient(texture: *const Texture3D, sampler: *const Sampler, at, dx, dy: #simd [3] f32)->#simd [4] f32
func sampleGradient(texture: *const TextureCube, sampler: *const Sampler, at, dx, dy: #simd [3] f32)->#simd [4] f32

// Compares `reference` with the texels around the coordinates `at`, and returns the share of them that pass.
//
// `sampler` is one that compares, and tells how. It is the way to read the map of a shadow, which holds depths.
func sampleCompare(texture: *const Texture2D, sampler: *const Sampler, at: #simd [2] f32, reference: f32, level: f32 = 0)->f32

// Returns the channel `channel`, a constant, of the four texels between which the coordinates `at` are.
//
// They come from the first mip level, in the order lower left, lower right, upper right, upper left, where up is the
// first row.
func gather(texture: *const Texture2D, sampler: *const Sampler, at: #simd [2] f32, channel: u32 = 0)->#simd [4] f32
func gather(texture: *const Texture2DArray, sampler: *const Sampler, at: #simd [3] f32, channel: u32 = 0)->#simd [4] f32
func gather(texture: *const TextureCube, sampler: *const Sampler, at: #simd [3] f32, channel: u32 = 0)->#simd [4] f32

// Returns the texel of a texture at `at`, which must be inside of the mip level `level`.
func fetch(texture: *const Texture2D, at: #simd [2] s32, level: s32 = 0)->#simd [4] f32
func fetch(texture: *const Texture2DInteger, at: #simd [2] s32, level: s32 = 0)->#simd [4] u32
func fetch(texture: *const Texture2DArray, at: #simd [3] s32, level: s32 = 0)->#simd [4] f32
func fetch(texture: *const Texture3D, at: #simd [3] s32, level: s32 = 0)->#simd [4] f32

// Returns the sample `index` of the texel of a texture at `at`.
func fetch(texture: *const Texture2DMultisampled, at: #simd [2] s32, index: s32)->#simd [4] f32

// Returns the number of texels of a mip level in each direction.
func extent(texture: *const Texture2D, level: s32 = 0)->#simd [2] s32
func extent(texture: *const Texture2DInteger, level: s32 = 0)->#simd [2] s32
func extent(texture: *const TextureCube, level: s32 = 0)->#simd [2] s32
func extent(texture: *const Texture3D, level: s32 = 0)->#simd [3] s32

// Does the same for images of the same size. The last number is how many they are.
func extent(texture: *const Texture2DArray, level: s32 = 0)->#simd [3] s32

// Returns the number of texels in each direction of what has no mip levels.
func extent(texture: *const Texture2DMultisampled)->#simd [2] s32
func extent(image: *const Image2D)->#simd [2] s32

// Returns the width, height and layer count of the selected view.
func extent(image: *const Image2DArray)->#simd [3] s32
func extent(image: *const Image3D)->#simd [3] s32

// Returns the number of mip levels of a texture.
func levelCount(texture: *const Texture2D)->u32
func levelCount(texture: *const Texture2DArray)->u32
func levelCount(texture: *const Texture3D)->u32
func levelCount(texture: *const TextureCube)->u32

// Returns the number of samples of each texel of a texture.
func sampleCount(texture: *const Texture2DMultisampled)->u32

// Reads the texel of an image at `at`. A channel that the format does not have is 0, or 1 for the last one.
func load(image: *const Image2D, at: #simd [2] s32)->#simd [4] f32
func load(image: *const Image2DArray, at: #simd [3] s32)->#simd [4] f32
func load(image: *const Image3D, at: #simd [3] s32)->#simd [4] f32

// Writes the texel of an image at `at`. A write out of the image does nothing.
func store(image: *Image2D, at: #simd [2] s32, value: #simd [4] f32)
func store(image: *Image2DArray, at: #simd [3] s32, value: #simd [4] f32)
func store(image: *Image3D, at: #simd [3] s32, value: #simd [4] f32)

// Adds to a number that other invocations change too, and returns what it was.
//
// This function and the next ones tell nothing about the rest of the memory: see [[Swag.Shader.memoryBarrier]]. A number of 64
// bits must be one in the structure of its buffer, and needs a device with `shaderBufferInt64Atomics`.
#[Swag.Discardable]
{
    func atomicAdd(address: *u32, value: u32)->u32
    func atomicAdd(address: *u64, value: u64)->u64
    func atomicAdd(address: *s32, value: s32)->s32
}

// Keeps the bits that `value` has too, and returns what the number was.
#[Swag.Discardable]
{
    func atomicAnd(address: *u32, value: u32)->u32
    func atomicAnd(address: *u64, value: u64)->u64
}

// Adds the bits of `value`, and returns what the number was.
#[Swag.Discardable]
{
    func atomicOr(address: *u32, value: u32)->u32
    func atomicOr(address: *u64, value: u64)->u64
}

// Changes the bits that `value` has, and returns what the number was.
#[Swag.Discardable]
{
    func atomicXor(address: *u32, value: u32)->u32
    func atomicXor(address: *u64, value: u64)->u64
}

// Writes the lesser of the number and of `value`, and returns what it was.
#[Swag.Discardable]
{
    func atomicMin(address: *u32, value: u32)->u32
    func atomicMin(address: *u64, value: u64)->u64
    func atomicMin(address: *s32, value: s32)->s32
}

// Writes the greater of the number and of `value`, and returns what it was.
#[Swag.Discardable]
{
    func atomicMax(address: *u32, value: u32)->u32
    func atomicMax(address: *u64, value: u64)->u64
    func atomicMax(address: *s32, value: s32)->s32
}

// Writes `value`, and returns what the number was.
#[Swag.Discardable]
{
    func atomicExchange(address: *u32, value: u32)->u32
    func atomicExchange(address: *u64, value: u64)->u64
}

// Writes `value` if the number is `expected`, and returns what it was.
#[Swag.Discardable]
{
    func atomicCompareExchange(address: *u32, expected, value: u32)->u32
    func atomicCompareExchange(address: *u64, expected, value: u64)->u64
}

// Returns the place of the invocation among all those of the dispatch.
func globalInvocationId()->#simd [3] u32

// Returns the place of the invocation in its workgroup.
func localInvocationId()->#simd [3] u32

// Returns the place of the invocation in its workgroup as one number, which grows first along `x`, then `y`, then `z`.
func localInvocationIndex()->u32

// Returns the place of the workgroup in the dispatch.
func workgroupId()->#simd [3] u32

// Returns the number of workgroups of the dispatch in each direction.
func workgroupCount()->#simd [3] u32

// Returns the place of the vertex in its draw. In an indexed draw, it is the index, with the offset of the vertices.
func vertexIndex()->u32

// Returns the instance that is drawn, with the first instance of the draw.
func instanceIndex()->u32

// Returns the center of the pixel on the screen, in pixels, then its depth, then the inverse of the last coordinate that
// the vertices gave.
func fragmentPosition()->#simd [4] f32

// Tells whether the triangle of the fragment faces the camera.
func isFrontFacing()->bool

// Returns the place of the triangle in its draw.
func primitiveIndex()->u32

// Rounds to the nearest integer, halfway cases to the even one.
//
// It is one instruction, where [[Swag.round]] needs several to go away from zero.
func roundEven(value: f32)->f32
func roundEven(value: #simd [2] f32)->#simd [2] f32
func roundEven(value: #simd [3] f32)->#simd [3] f32
func roundEven(value: #simd [4] f32)->#simd [4] f32

// Returns the integer whose first bit is the last one of `value`, and so on.
func reverseBits(value: u32)->u32

// Returns two floats as half floats in one integer. The first one is in the low bits.
func packHalf2x16(value: #simd [2] f32)->u32

// Returns numbers from 0 to 1 as integers of 16 or 8 bits in one integer, each rounded and kept in this range. The first one
// is in the low bits.
func packUnorm2x16(value: #simd [2] f32)->u32
func packUnorm4x8(value: #simd [4] f32)->u32

// Does the same with numbers from -1 to 1.
func packSnorm2x16(value: #simd [2] f32)->u32
func packSnorm4x8(value: #simd [4] f32)->u32

// Returns the numbers that the function of the same name put in an integer.
func unpackHalf2x16(value: u32)->#simd [2] f32
func unpackUnorm2x16(value: u32)->#simd [2] f32
func unpackUnorm4x8(value: u32)->#simd [4] f32
func unpackSnorm2x16(value: u32)->#simd [2] f32
func unpackSnorm4x8(value: u32)->#simd [4] f32

// Returns how much a value changes between two neighbor pixels of a row.
//
// Fragments run by squares of two pixels, which compute it together. All of them must thus come there: in a choice that
// they do not answer alike, the result is not known.
func dFdx(value: f32)->f32
func dFdx(value: #simd [2] f32)->#simd [2] f32
func dFdx(value: #simd [3] f32)->#simd [3] f32
func dFdx(value: #simd [4] f32)->#simd [4] f32

// Returns how much a value changes between two neighbor pixels of a column, as [[Swag.Shader.dFdx]] does for a row.
func dFdy(value: f32)->f32
func dFdy(value: #simd [2] f32)->#simd [2] f32
func dFdy(value: #simd [3] f32)->#simd [3] f32
func dFdy(value: #simd [4] f32)->#simd [4] f32

// Returns the size of [[Swag.Shader.dFdx]] plus the one of [[Swag.Shader.dFdy]].
func fwidth(value: f32)->f32
func fwidth(value: #simd [2] f32)->#simd [2] f32
func fwidth(value: #simd [3] f32)->#simd [3] f32
func fwidth(value: #simd [4] f32)->#simd [4] f32

// Ends the invocation of a fragment, which writes no color and no depth.
#[Swag.NoReturn]
func discardFragment()

// Makes the fragment write nothing from there on, but goes on, for its neighbors to compute how values change.
func demoteFragment()

// Ends a task stage, and starts `count` workgroups of the mesh stage in each direction.
//
// Every invocation of the workgroup must come to it once, with the same number. What the mesh stage gets is what the
// workgroup wrote before.
#[Swag.NoReturn]
func emitMeshTasks(count: #simd [3] u32)

// Tells how many vertices and triangles a workgroup of a mesh stage gives, at most the numbers of its parameters.
//
// Every invocation of the workgroup must come to it once, with the same numbers, before it writes one of them.
func setMeshOutputs(vertices, triangles: u32)

// Waits for every invocation of the workgroup to come there. What they wrote before in the memory that they share is then
// seen by all.
func workgroupBarrier()

// Names memories that a barrier orders.
#[Swag.EnumFlags]
enum MemoryKind: u32
{
    Buffer        // What [[Swag.Shader.buffer]] gives
    Workgroup     // The variables `groupshared`
    Image         // What [[Swag.Shader.image2D]] gives
}

// Makes what the invocation wrote before seen by the others before what it writes next, in the memories `kinds`, which
// is a constant.
//
// It does not wait for another invocation, as [[Swag.Shader.workgroupBarrier]] does.
func memoryBarrier(kinds: MemoryKind)

// Walk of a ray through a scene, which only a variable of a shader can hold. A copy of one has no meaning.
//
// ```swag
// var query: Shader.RayQuery
// Shader.startRay(ref query, scene, .FirstHit, 0xFF, origin, 0, direction, reach)
// while Shader.nextCandidate(ref query)
// {
//     Shader.acceptCandidate(ref query)
// }
//
// let isBlocked = Shader.hitKind(ref query, .Committed) != .None
// ```
struct RayQuery
{
    private unused: u32
}

// Names what a ray does with the surfaces of a scene. Without any, each one is as its geometry says.
#[Swag.EnumFlags]
enum RayFlags: u32
{
    None          = 0x00
    Opaque        = 0x01     // Every surface stops the ray without being a candidate
    NotOpaque     = 0x02     // Every surface is a candidate
    FirstHit      = 0x04     // The ray ends at the first surface that is accepted
    SkipBack      = 0x10     // The ray goes through a triangle that it meets from behind
    SkipFront     = 0x20     // The same from the front
    SkipOpaque    = 0x40     // The ray goes through what is opaque
    SkipNotOpaque = 0x80     // The ray goes through what is not opaque
}

// Names one of the two hits that a ray query holds.
enum RayHit: u32
{
    Candidate     // The one that [[Swag.Shader.nextCandidate]] has found
    Committed     // The nearest one that was accepted
}

// Names what a ray has hit.
enum RayHitKind: u32
{
    None     // Nothing, which only the committed hit can be
    Triangle
    Box     // A box, around something that the shader has to intersect itself
}

// Prepares a ray, and forgets what the query held.
//
// `scene` is the address of the acceleration structure of the scene. The ray only meets the instances whose mask shares a
// bit with the lowest 8 bits of `mask`. Distances are counted in lengths of `direction`, from `nearest` to `farthest`.
func startRay(query: *RayQuery, scene: u64, flags: RayFlags, mask: u32, origin: #simd [3] f32, nearest: f32, direction: #simd [3] f32, farthest: f32)

// Goes on to the next candidate, and returns false once there is none left.
//
// A loop that ends before that calls [[Swag.Shader.stopRay]].
func nextCandidate(query: *RayQuery)->bool

// Accepts a triangle: what is farther is no longer met.
func acceptCandidate(query: *RayQuery)

// Accepts what the shader has found in a box, at `distance`.
func acceptBox(query: *RayQuery, distance: f32)

// Ends a ray before its last candidate.
func stopRay(query: *RayQuery)

// Returns what one of the two hits is. `hit` is a constant, here and in the next functions.
//
// They read a committed hit only once [[Swag.Shader.nextCandidate]] has returned false, and when there is one.
func hitKind(query: *const RayQuery, hit: RayHit)->RayHitKind

// Returns the distance of a triangle along the ray.
func hitDistance(query: *const RayQuery, hit: RayHit)->f32

// Returns the number that the scene gives to the instance, on 24 bits.
func hitCustomIndex(query: *const RayQuery, hit: RayHit)->u32

// Returns the place of the instance in the scene.
func hitInstance(query: *const RayQuery, hit: RayHit)->u32

// Returns the offset of the instance in a table of shaders, on 24 bits, which a query leaves free for another use.
func hitTableOffset(query: *const RayQuery, hit: RayHit)->u32

// Returns the place of the geometry in its instance.
func hitGeometry(query: *const RayQuery, hit: RayHit)->u32

// Returns the place of the triangle or of the box in its geometry.
func hitPrimitive(query: *const RayQuery, hit: RayHit)->u32

// Returns the weights of the second and of the third vertices of the triangle.
func hitWeights(query: *const RayQuery, hit: RayHit)->#simd [2] f32

// Tells whether the ray hits the front of the triangle.
func isHitFrontFacing(query: *const RayQuery, hit: RayHit)->bool

// Returns the origin and the direction of the ray in the space of the instance.
func hitObjectOrigin(query: *const RayQuery, hit: RayHit)->#simd [3] f32
func hitObjectDirection(query: *const RayQuery, hit: RayHit)->#simd [3] f32
