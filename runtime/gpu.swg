#global #[Swag.StrictSafety, Swag.NeverLocks]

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

// Does the same for a buffer that several invocations read and write at the same time: each one sees what the others wrote.
//
// It tells nothing about the order in which they see it: see [[Swag.Gpu.memoryBarrier]]. A device goes further to find such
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

// Returns a texture that a table of descriptors holds.
//
// `set` and `binding` name the table, and are constants. `index` is the place of the texture in it.
func texture2D(set, binding, index: u32)->*const Texture2D
func texture2DArray(set, binding, index: u32)->*const Texture2DArray
func texture2DMultisampled(set, binding, index: u32)->*const Texture2DMultisampled
func texture2DInteger(set, binding, index: u32)->*const Texture2DInteger
func texture3D(set, binding, index: u32)->*const Texture3D
func textureCube(set, binding, index: u32)->*const TextureCube

// Returns a sampler that a table of descriptors holds, as [[Swag.Gpu.texture2D]] does for a texture.
func sampler(set, binding, index: u32)->*const Sampler

// Returns an image that a table of descriptors holds. `format` is a constant, which must be the one of the image.
func image2D(set, binding, index: u32, format: ImageFormat)->*Image2D
func image3D(set, binding, index: u32, format: ImageFormat)->*Image3D

// Reads a texture between its texels, at the coordinates `at` that go from zero to one.
//
// The mip level is the one whose texels have the size of a pixel, from the way the coordinates change between neighbor
// pixels. Only a fragment has some: see [[Swag.Gpu.dFdx]]. `bias` is added to it, so a negative one reads smaller texels.
func sample(texture: *const Texture2D, sampler: *const Sampler, at: #simd [2] f32, bias: f32 = 0)->#simd [4] f32
func sample(texture: *const Texture2DArray, sampler: *const Sampler, at: #simd [3] f32, bias: f32 = 0)->#simd [4] f32
func sample(texture: *const Texture3D, sampler: *const Sampler, at: #simd [3] f32, bias: f32 = 0)->#simd [4] f32
func sample(texture: *const TextureCube, sampler: *const Sampler, at: #simd [3] f32, bias: f32 = 0)->#simd [4] f32

// Reads a texture between its texels, at the coordinates `at` that go from zero to one, in the mip level `level`.
// ```swag
// let color = Gpu.sampleLevel(Gpu.texture2D(0, 0, push.color), Gpu.sampler(0, 1, push.linear), uv, 0)
// ```
func sampleLevel(texture: *const Texture2D, sampler: *const Sampler, at: #simd [2] f32, level: f32)->#simd [4] f32
func sampleLevel(texture: *const Texture2DArray, sampler: *const Sampler, at: #simd [3] f32, level: f32)->#simd [4] f32
func sampleLevel(texture: *const Texture3D, sampler: *const Sampler, at: #simd [3] f32, level: f32)->#simd [4] f32
func sampleLevel(texture: *const TextureCube, sampler: *const Sampler, at: #simd [3] f32, level: f32)->#simd [4] f32

// Reads a texture between its texels, as [[Swag.Gpu.sample]] would where the coordinates change by `dx` in a row of pixels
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
func load(image: *const Image3D, at: #simd [3] s32)->#simd [4] f32

// Writes the texel of an image at `at`. A write out of the image does nothing.
func store(image: *Image2D, at: #simd [2] s32, value: #simd [4] f32)
func store(image: *Image3D, at: #simd [3] s32, value: #simd [4] f32)

// Adds to a number that other invocations change too, and returns what it was.
//
// This function and the next ones tell nothing about the rest of the memory: see [[Swag.Gpu.memoryBarrier]]. A number of 64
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
    Buffer        // What [[Swag.Gpu.buffer]] gives
    Workgroup     // The variables `groupshared`
    Image         // What [[Swag.Gpu.image2D]] gives
}

// Makes what the invocation wrote before seen by the others before what it writes next, in the memories `kinds`, which
// is a constant.
//
// It does not wait for another invocation, as [[Swag.Gpu.workgroupBarrier]] does.
func memoryBarrier(kinds: MemoryKind)

// Walk of a ray through a scene, which only a variable of a shader can hold. A copy of one has no meaning.
//
// ```swag
// var query: Gpu.RayQuery
// Gpu.startRay(ref query, scene, .FirstHit, 0xFF, origin, 0, direction, reach)
// while Gpu.nextCandidate(ref query)
// {
//     Gpu.acceptCandidate(ref query)
// }
//
// let isBlocked = Gpu.hitKind(ref query, .Committed) != .None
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
    Candidate     // The one that [[Swag.Gpu.nextCandidate]] has found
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
// A loop that ends before that calls [[Swag.Gpu.stopRay]].
func nextCandidate(query: *RayQuery)->bool

// Accepts a triangle: what is farther is no longer met.
func acceptCandidate(query: *RayQuery)

// Accepts what the shader has found in a box, at `distance`.
func acceptBox(query: *RayQuery, distance: f32)

// Ends a ray before its last candidate.
func stopRay(query: *RayQuery)

// Returns what one of the two hits is. `hit` is a constant, here and in the next functions.
//
// They read a committed hit only once [[Swag.Gpu.nextCandidate]] has returned false, and when there is one.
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
