// What only a device of the machine computes, for the functions that [[Swag.Shader]] marks and those that they call.
//
// The compiler implements these functions. They have no meaning on a processor, where a call to one of them stops the
// program.
#global namespace Swag.Gpu

// Returns the address of the first element of a buffer that a table of descriptors holds.
//
// `set` and `binding` name the table, and are constants. `index` is the place of the buffer in it.
// ```swag
// let lights = Gpu.buffer!{Light}(0, 2, push.lights)
// let first  = lights[0]
// ```
func buffer!{T}(set, binding, index: u32)->[*] T

// Does the same for a buffer that nothing writes while the shader runs, whichever table it is reached through.
//
// A device can then read it once for many invocations, and in another order than the program.
func readBuffer!{T}(set, binding, index: u32)->[*] const T

// Image of two dimensions that a shader reads, which only an address names.
struct Texture2D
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

// Returns a texture that a table of descriptors holds.
//
// `set` and `binding` name the table, and are constants. `index` is the place of the texture in it.
func texture2D(set, binding, index: u32)->*const Texture2D

// Returns a sampler that a table of descriptors holds, as [[Swag.Gpu.texture2D]] does for a texture.
func sampler(set, binding, index: u32)->*const Sampler

// Returns an image that a table of descriptors holds. `format` is a constant, which must be the one of the image.
func image2D(set, binding, index: u32, format: ImageFormat)->*Image2D

// Reads a texture between its texels, at the coordinates `at` that go from zero to one.
//
// The mip level is the one whose texels have the size of a pixel, from the way the coordinates change between neighbor
// pixels. Only a fragment has some: see [[Swag.Gpu.dFdx]]. `bias` is added to it, so a negative one reads smaller texels.
func sample(texture: *const Texture2D, sampler: *const Sampler, at: #simd [2] f32, bias: f32 = 0)->#simd [4] f32

// Reads a texture between its texels, at the coordinates `at` that go from zero to one, in the mip level `level`.
// ```swag
// let color = Gpu.sampleLevel(Gpu.texture2D(0, 0, push.color), Gpu.sampler(0, 1, push.linear), uv, 0)
// ```
func sampleLevel(texture: *const Texture2D, sampler: *const Sampler, at: #simd [2] f32, level: f32)->#simd [4] f32

// Returns the channel `channel`, a constant, of the four texels between which the coordinates `at` are.
//
// They come from the first mip level, in the order lower left, lower right, upper right, upper left, where up is the
// first row.
func gather(texture: *const Texture2D, sampler: *const Sampler, at: #simd [2] f32, channel: u32 = 0)->#simd [4] f32

// Returns the texel of a texture at `at`, which must be inside of the mip level `level`.
func fetch(texture: *const Texture2D, at: #simd [2] s32, level: s32 = 0)->#simd [4] f32

// Returns the number of texels of a mip level in each direction.
func extent(texture: *const Texture2D, level: s32 = 0)->#simd [2] s32

// Reads the texel of an image at `at`. A channel that the format does not have is 0, or 1 for the last one.
func load(image: *const Image2D, at: #simd [2] s32)->#simd [4] f32

// Writes the texel of an image at `at`. A write out of the image does nothing.
func store(image: *Image2D, at: #simd [2] s32, value: #simd [4] f32)

// Adds to a number that other invocations change too, and returns what it was.
//
// This function and the next ones tell nothing about the rest of the memory: see [[Swag.Gpu.memoryBarrier]].
#[Swag.Discardable]
{
    func atomicAdd(address: *u32, value: u32)->u32
    func atomicAdd(address: *s32, value: s32)->s32
}

// Keeps the bits that `value` has too, and returns what the number was.
#[Swag.Discardable]
func atomicAnd(address: *u32, value: u32)->u32

// Adds the bits of `value`, and returns what the number was.
#[Swag.Discardable]
func atomicOr(address: *u32, value: u32)->u32

// Changes the bits that `value` has, and returns what the number was.
#[Swag.Discardable]
func atomicXor(address: *u32, value: u32)->u32

// Writes the lesser of the number and of `value`, and returns what it was.
#[Swag.Discardable]
{
    func atomicMin(address: *u32, value: u32)->u32
    func atomicMin(address: *s32, value: s32)->s32
}

// Writes the greater of the number and of `value`, and returns what it was.
#[Swag.Discardable]
{
    func atomicMax(address: *u32, value: u32)->u32
    func atomicMax(address: *s32, value: s32)->s32
}

// Writes `value`, and returns what the number was.
#[Swag.Discardable]
func atomicExchange(address: *u32, value: u32)->u32

// Writes `value` if the number is `expected`, and returns what it was.
#[Swag.Discardable]
func atomicCompareExchange(address: *u32, expected, value: u32)->u32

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

// Returns how much a value changes between two neighbor pixels of a row.
//
// Fragments run by squares of two pixels, which compute it together. All of them must thus come there: in a choice that
// they do not answer alike, the result is not known.
func dFdx(value: f32)->f32
func dFdx(value: #simd [2] f32)->#simd [2] f32
func dFdx(value: #simd [3] f32)->#simd [3] f32
func dFdx(value: #simd [4] f32)->#simd [4] f32

// Returns how much a value changes between two neighbor pixels of a column, as [[Swag.Gpu.dFdx]] does for a row.
func dFdy(value: f32)->f32
func dFdy(value: #simd [2] f32)->#simd [2] f32
func dFdy(value: #simd [3] f32)->#simd [3] f32
func dFdy(value: #simd [4] f32)->#simd [4] f32

// Returns the size of [[Swag.Gpu.dFdx]] plus the one of [[Swag.Gpu.dFdy]].
func fwidth(value: f32)->f32
func fwidth(value: #simd [2] f32)->#simd [2] f32
func fwidth(value: #simd [3] f32)->#simd [3] f32
func fwidth(value: #simd [4] f32)->#simd [4] f32

// Ends the invocation of a fragment, which writes no color and no depth.
#[Swag.NoReturn]
func discardFragment()

// Makes the fragment write nothing from there on, but goes on, for its neighbors to compute how values change.
func demoteFragment()

// Waits for every invocation of the workgroup to come there. What they wrote before in the memory that they share is then
// seen by all.
func workgroupBarrier()

// Names memories that a barrier orders.
#[Swag.EnumFlags]
enum MemoryKind: u32
{
    Buffer        // What [[Swag.Gpu.buffer]] gives
    Workgroup     // The variables `groupshared`
    Image         // What [[Swag.Gpu.image2D]] gives
}

// Makes what the invocation wrote before seen by the others before what it writes next, in the memories `kinds`, which
// is a constant.
//
// It does not wait for another invocation, as [[Swag.Gpu.workgroupBarrier]] does.
func memoryBarrier(kinds: MemoryKind)
