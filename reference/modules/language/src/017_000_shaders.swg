/**
# Shaders

A function marked with 'Swag.Shader' runs on a graphics device. The compiler makes a
SPIR-V module of it for Vulkan 1.3, which the program gives to the driver. A shader is
plain Swag: it uses the same structures, the same vectors and the same functions as the
rest of the program, and no other tool is needed.
*/

/**
# The Entry Point

The parameter of a compute shader is the structure of its push constants. 'Swag.Workgroup' tells
how many invocations run together in each direction.

What only a device has is in 'Swag.Gpu'. A buffer is named by its descriptor set, its
binding, and its place in the table of that binding. The first two are constants. The
result is the address of its first element.
*/

struct ScalePush
{
    source, target: u32     // Places of the buffers in the table
    scale: f32
}

func scaled(value: #simd [4] f32, scale: f32)->#simd [4] f32 => value * scale

#[Swag.Shader(.Compute), Swag.Workgroup(64)]
func scaleValues(push: ScalePush)
{
    let index  = Swag.Gpu.globalInvocationId().x
    let source = Swag.Gpu.readBuffer!{#simd [4] f32}(0, 2, push.source)
    let target = Swag.Gpu.buffer!{#simd [4] f32}(0, 2, push.target)
    target[index] = scaled(source[index], push.scale)
}

/**
The memory of a buffer has the layout of the Swag type: a structure can be written by the
program and read by the shader without padding added by hand.

# The Code Of A Shader

'Swag.shaderOf' gives the address of the 'Swag.ShaderCode' of a shader: the words of the
module, with what the program needs to start it. The words are known when the program runs,
and not yet in the code that runs at compile time.
*/
#test
{
    let code = Swag.shaderOf(scaleValues)
    Swag.require(code.words[0] == 0x0723_0203)     // Every SPIR-V module starts with this number
    Swag.require(code.stage == .Compute)
    Swag.require(code.workgroup[0] == 64 and code.workgroup[1] == 1)
    Swag.require(code.constantSize == #sizeof(ScalePush))
}

/**
A function that a shader calls is an ordinary function, so a test can check it on the
processor.
*/
#test
{
    let value = scaled([1, 2, 3, 4], 2)
    Swag.require(value.w == 8)
}

/**
A place in a table is only a number. Give it a structure of its own, which costs nothing on the
device: the compiler then knows what each constant names, and 'opIndexPtr' gives an element. The
shader writes the elements, though its constants stay read-only.
*/

struct Cells!{T}
{
    index: u32
}

impl Cells
{
    #[Swag.Inline]
    mtd const opIndexPtr(at: u32)->*T => Swag.Gpu.buffer!{T}(0, 2, .index) + at
}

struct Particle
{
    place, speed: #simd [4] f32
}

struct MovePush
{
    particles: Cells!{Particle}
    delta:     f32
}

#[Swag.Shader(.Compute), Swag.Workgroup(64)]
func moveParticles(push: MovePush)
{
    let index = Swag.Gpu.globalInvocationId().x
    push.particles[index].place += push.particles[index].speed * push.delta
}

/**
[[Prism.Canvas]] has such structures for its images and its buffers.

# Textures And Images

A texture, a sampler and an image are named as a buffer is. 'Swag.Gpu.sampleLevel' reads a
texture between its texels, 'fetch' reads one texel, and 'extent' gives the size. An image is
read and written texel by texel, and its format is a constant.
*/

struct CopyPush
{
    texture, linear, image: u32     // Places in the tables
}

#[Swag.Shader(.Compute), Swag.Workgroup(8, y: 8)]
func halveImage(push: CopyPush)
{
    let texel   = cast(#simd [2] s32, Swag.Gpu.globalInvocationId().xy)
    let texture = Swag.Gpu.texture2D(0, 0, push.texture)
    let linear  = Swag.Gpu.sampler(0, 1, push.linear)
    let size    = cast(#simd [2] f32, Swag.Gpu.extent(texture))
    let color   = Swag.Gpu.sampleLevel(texture, linear, (cast(#simd [2] f32, texel) * 2 + 1) / size, 0)
    Swag.Gpu.store(Swag.Gpu.image2D(0, 3, push.image, .Rgba16F), texel, color)
}

/**
'texture2DArray', 'texture3D' and 'textureCube' name the textures of the other shapes, which take
three coordinates. The third one is the layer, the depth, or the last part of a direction.
'image3D' names a volume to write. 'texture2DInteger' reads whole numbers, and
'texture2DMultisampled' reads one sample of a texel.

'sampleCompare' reads a map of depths as a shadow: it compares the texels around a place with a
reference, and returns the part of them that passes. 'sampleGradient' takes how fast the
coordinates change, for a shader that has no derivatives.
*/

struct LightPush
{
    volume, shadows, linear, comparer, target: u32     // Places in the tables
    size: f32
}

#[Swag.Shader(.Compute), Swag.Workgroup(4, y: 4, z: 4)]
func lightVolume(push: LightPush)
{
    let cell   = Swag.Gpu.globalInvocationId()
    let at     = (cast(#simd [3] f32, cell) + 0.5) / push.size
    let light  = Swag.Gpu.sampleLevel(Swag.Gpu.texture3D(0, 0, push.volume), Swag.Gpu.sampler(0, 1, push.linear), at, 0)
    let shadow = Swag.Gpu.sampleCompare(Swag.Gpu.texture2D(0, 0, push.shadows), Swag.Gpu.sampler(0, 1, push.comparer), at.xy, at.z)
    Swag.Gpu.store(Swag.Gpu.image3D(0, 3, push.target, .Rgba16F), cast(#simd [3] s32, cell), light * shadow)
}

/**
A shader can follow a ray through a scene. 'Swag.Gpu.startRay' starts it in a variable of type
'Swag.Gpu.RayQuery', which only the functions of 'Swag.Gpu' read and write. The address of the
scene is the one that Vulkan gives for an acceleration structure.

'nextCandidate' goes to the next surface that the ray meets and that the shader has to judge.
'acceptCandidate' keeps it, and 'stopRay' ends the search. The functions whose name starts with
'hit' describe either the surface to judge, '.Candidate', or the nearest one that was kept,
'.Committed'. Which one is a constant.
*/

struct ShadePush
{
    scene:         u64     // Address of the scene
    rays, shadows: u32     // Places in the table of buffers
}

struct ShadowRay
{
    origin:    #simd [3] f32
    reach:     f32
    direction: #simd [3] f32
    padding:   u32
}

#[Swag.Shader(.Compute), Swag.Workgroup(64)]
func traceShadows(push: ShadePush)
{
    let index = Swag.Gpu.globalInvocationId().x
    let ray   = Swag.Gpu.readBuffer!{ShadowRay}(0, 2, push.rays)[index]
    var query: Swag.Gpu.RayQuery
    Swag.Gpu.startRay(ref query, push.scene, .FirstHit, 0xFF, ray.origin, 0, ray.direction, ray.reach)
    while Swag.Gpu.nextCandidate(ref query)
    {
        // A surface seen from behind does not stop the light.
        if Swag.Gpu.hitKind(ref query, .Candidate) == .Triangle and Swag.Gpu.isHitFrontFacing(ref query, .Candidate)
        {
            Swag.Gpu.acceptCandidate(ref query)
        }
    }

    let isLit = Swag.Gpu.hitKind(ref query, .Committed) == .None
    Swag.Gpu.buffer!{f32}(0, 2, push.shadows)[index] = isLit ? 1 : 0
}

/**
# Drawing

A '.Vertex' shader runs for each vertex of a draw, and a '.Fragment' shader for each pixel
that a triangle covers. What the first one returns goes to the second one, which takes it as
a parameter. Its other parameter is the structure of the push constants, and each of them can
be left out.

'Swag.ShaderField' tells what a field of such a structure is. The '.Position' is the place of
the vertex in clip space. The other fields are what the two stages share: a float changes
smoothly between the vertices, and an integer is the one of the first vertex.
*/

struct DiscVarying
{
    #[Swag.ShaderField(.Position)]
    position: #simd [4] f32
    local:    #simd [2] f32     // From -1 to 1 across the square
}

struct DiscPush
{
    center, size: #simd [2] f32
    color:        #simd [4] f32
}

#[Swag.Shader(.Vertex)]
func placeDisc(push: DiscPush)->DiscVarying
{
    const Corners: [4] #simd [2] f32 = [[-1, -1], [1, -1], [-1, 1], [1, 1]]
    let local = Corners[Swag.Gpu.vertexIndex() % 4]
    let place = push.center + local * push.size
    return {position: [place.x, place.y, 0, 1], local: local}
}

/**
A number or a vector that a fragment returns is its first color. A structure gives several
colors, and a '.Depth' field gives the depth of the fragment.

Fragments run by squares of two pixels. 'Swag.Gpu.dFdx' and 'dFdy' tell how much a value
changes to the next pixel of the square, and 'fwidth' adds their sizes. 'Swag.Gpu.sample' uses
them to choose the size of the texels that it reads. The four fragments must all come there:
such a call is made before a choice that they can answer differently, not after.

'Swag.Gpu.discardFragment' ends a fragment that writes nothing. 'demoteFragment' writes
nothing either, but goes on for the other fragments of its square.
*/

#[Swag.Shader(.Fragment)]
func paintDisc(varying: DiscVarying, push: DiscPush)->#simd [4] f32
{
    let distance = Swag.sqrt(varying.local.x * varying.local.x + varying.local.y * varying.local.y)
    let edge     = Swag.Gpu.fwidth(distance)
    if distance > 1
    {
        Swag.Gpu.discardFragment()
    }

    return push.color * Swag.min((1 - distance) / edge, 1)
}

/**
An input structure whose fields have no 'Swag.ShaderField' is marked with
'#[Swag.StageInput]' on the parameter. For a vertex, it is what the buffers of vertices hold.
'#[Swag.EarlyDepthTest]' on a fragment makes the depth test before it runs.
*/

struct MeshVertex
{
    position: #simd [3] f32
    uv:       #simd [2] f32
}

#[Swag.Shader(.Vertex)]
func placeMesh(#[Swag.StageInput] vertex: MeshVertex)->DiscVarying
{
    return {position: [vertex.position.x, vertex.position.y, vertex.position.z, 1], local: vertex.uv}
}

#test
{
    Swag.require(Swag.shaderOf(placeDisc).stage == .Vertex)
    Swag.require(Swag.shaderOf(paintDisc).stage == .Fragment)
    Swag.require(Swag.shaderOf(placeMesh).constantSize == 0)
}

/**
# Specialization

A parameter marked with '#[Swag.Specialize]' holds what the program chooses when it makes a
pipeline, not when it draws. The device compiles the shader for these values, so the code of a
choice that is not made costs nothing. One shader then serves every material of a scene.

Each 32 bits of the structure are a specialization constant of SPIR-V, whose id is their place.
One that the program does not give is zero.
*/

struct PaperKey
{
    hasPattern: bool
    contrast:   f32
}

#[Swag.Shader(.Fragment)]
func paintPaper(varying: DiscVarying, push: DiscPush, #[Swag.Specialize] key: PaperKey)->#simd [4] f32
{
    if not key.hasPattern
    {
        return push.color
    }

    let texture = Swag.Gpu.texture2D(0, 0, 0)
    return push.color * Swag.Gpu.sample(texture, Swag.Gpu.sampler(0, 1, 0), varying.local) * key.contrast
}

#test
{
    Swag.require(Swag.shaderOf(paintPaper).specializationSize == #sizeof(PaperKey))
    Swag.require(Swag.shaderOf(paintDisc).specializationSize == 0)
}

/**
# Generic Shaders

What the program knows when it is built is a generic parameter instead. It must be a number, a
boolean or a value of an enumeration. 'Swag.shaderOf' names the shader with its arguments, and
makes one module for each list of them. A condition '#static if' then chooses the code, and
even the declarations.
*/

#[Swag.Shader(.Compute), Swag.Workgroup(64)]
func reduceValues!{IsSum: bool, Radius: u32}(push: ScalePush)
{
    let index  = Swag.Gpu.globalInvocationId().x
    let source = Swag.Gpu.readBuffer!{f32}(0, 2, push.source)
    var result = source[index]
    for i in Radius
    {
        #static if IsSum
        {
            result += source[index + i + 1]
        }
        else
        {
            result = Swag.max(result, source[index + i + 1])
        }
    }

    Swag.Gpu.buffer!{f32}(0, 2, push.target)[index] = result * push.scale
}

#test
{
    let sum     = Swag.shaderOf(reduceValues!{true, 4})
    let largest = Swag.shaderOf(reduceValues!{false, 4})
    Swag.require(sum.name != largest.name and sum.workgroup[0] == 64)
}

/**
# Variables Of An Invocation

A 'tls' variable has one copy for each invocation, as it has one for each thread on a
processor. It starts with its initial value, and every function that the shader calls sees the
same copy. It costs nothing more than a local variable.
*/

tls var DrawnCount: u32 = 1

func nextRandom(seed: u32)->u32
{
    DrawnCount += 2
    return (seed ^ DrawnCount) * #wrap 0x9E37_79B1
}

#[Swag.Shader(.Compute), Swag.Workgroup(64)]
func fillNoise(push: ScalePush)
{
    let index = Swag.Gpu.globalInvocationId().x
    let first = nextRandom(index)
    Swag.Gpu.buffer!{u32}(0, 2, push.target)[index] = nextRandom(first)
}

/**
# Invocations That Work Together

A 'groupshared' variable has one copy for each workgroup. 'Swag.Gpu.workgroupBarrier' waits
for all the invocations of the workgroup, which then see what the others wrote there.

An atomic such as 'Swag.Gpu.atomicAdd' changes a number that several invocations change at
once, in a buffer or in a 'groupshared' variable, and returns what it was. The number has 32 or 64
bits. An atomic orders nothing else: 'Swag.Gpu.memoryBarrier' does it for the memories that it names.

When invocations read what others write in a buffer while the shader runs, name it by
'Swag.Gpu.coherentBuffer' instead of 'Swag.Gpu.buffer'.
*/

struct CountPush
{
    source, total, count: u32
}

groupshared var GroupCount: u32

#[Swag.Shader(.Compute), Swag.Workgroup(64)]
func countPositive(push: CountPush)
{
    let index  = Swag.Gpu.globalInvocationId().x
    let source = Swag.Gpu.readBuffer!{f32}(0, 2, push.source)
    if Swag.Gpu.localInvocationIndex() == 0
    {
        GroupCount = 0
    }

    Swag.Gpu.workgroupBarrier()
    if index < push.count and source[index] > 0
    {
        Swag.Gpu.atomicAdd(ref GroupCount, 1)
    }

    // One invocation adds the count of its workgroup to the total.
    Swag.Gpu.workgroupBarrier()
    if Swag.Gpu.localInvocationIndex() == 0
    {
        Swag.Gpu.atomicAdd(ref Swag.Gpu.buffer!{u32}(0, 2, push.total)[0], GroupCount)
    }
}

/**
# Task and Mesh Stages

A '.Mesh' entry point replaces the vertex stage. Its invocations run by workgroups, and each
workgroup gives some vertices and triangles. A '.Task' entry point can come before it, to tell
how many of these workgroups to run.

They return nothing, and write behind parameters that are pointers. The type of each one tells
what it is:

- '*T' is what a task gives to the meshes that it starts, which get it as a '*const T'.
- '*[N] T' is at most 'N' vertices, when a field of 'T' is a position.
- '*[N] #simd [3] u32' is at most 'N' triangles, each one the places of its vertices.
- '*[N] T' of another structure is what each triangle has of its own. A fragment reads such a
  value in a field that is '.PerPrimitive'.

'Swag.Gpu.setMeshOutputs' tells how many vertices and triangles there are, before the first one
is written. 'Swag.Gpu.emitMeshTasks' ends a task.
*/

struct BladePush
{
    blades, count: u32     // The buffer of the blades of grass, and how many it has
}

struct BladeTasks
{
    first: u32
}

struct BladeSide
{
    color: #simd [4] f32
}

#[Swag.Shader(.Task)]
func launchBlades(push: BladePush, payload: *BladeTasks)
{
    let group = Swag.Gpu.workgroupId().x * 16
    payload.first = group
    Swag.Gpu.emitMeshTasks([Swag.min(push.count - group, 16), 1, 1])
}

#[Swag.Shader(.Mesh)]
func buildBlade(push: BladePush, payload: *const BladeTasks, vertices: *[3] DiscVarying, triangles: *[1] #simd [3] u32, sides: *[1] BladeSide)
{
    let index = payload.first + Swag.Gpu.workgroupId().x
    let foot  = Swag.Gpu.readBuffer!{#simd [4] f32}(0, 2, push.blades)[index]
    Swag.Gpu.setMeshOutputs(3, 1)
    for corner in 3_u32
    {
        let side   = cast(f32, corner) - 1
        let vertex = ref (deref vertices)[corner]
        vertex.position = [foot.x + side * 0.01, corner == 1 ? foot.y + foot.w : foot.y, foot.z, 1]
        vertex.local    = [side, 0]
    }

    (deref triangles)[0]   = [0, 1, 2]
    (deref sides)[0].color = [0.1, 0.5 + foot.w, 0.1, 1]
}

#test
{
    Swag.require(Swag.shaderOf(launchBlades).stage == .Task)
    Swag.require(Swag.shaderOf(buildBlade).stage == .Mesh)
}

/**
# Exact Floats

In a shader, the compiler can change the order of a sum, and the driver of the device can merge
a product with a sum, which rounds once where the program rounds twice. Two shaders that must find the same number, such as two passes over the same
geometry, use '#[Swag.StrictFloat]' on a function or on a block. In a shader, a block only
covers its own operations. When that number is the position of a vertex, its field is a
'.StrictPosition', for the device to keep all of its bits too.
*/

#[Swag.StrictFloat]
func distanceTo(plane: #simd [4] f32, point: #simd [3] f32)->f32
    => plane.x * point.x + plane.y * point.y + plane.z * point.z + plane.w

/**
A strict function gives the same number on the processor too.
*/
#test
{
    Swag.require(distanceTo([0, 1, 0, -2], [5, 3, 1]) == 1)
}

/**
# What A Shader Cannot Do

A device has no heap, no stack that grows, and no address of a function. The compiler
refuses a shader that allocates, that fails with an error, that calls itself, or whose
parameter holds something else than numbers, vectors, arrays and structures. A function of
'Swag.Gpu' has no meaning on a processor, where a call to it stops the program.

Mistakes such as an index out of range are not detected on a device.

'swc sema --shaders-dir' and 'swc build --shaders-dir' write the module of each shader in a
directory, for the tools of Vulkan, and '--shader-stats' shows what each one costs.

'swc sema --shader <name>' compiles one shader alone, without checking the rest of the program, and writes a
line that describes it. [[Prism.Canvas]] draws with it while a script runs: save the file, and the image
takes the new shader.
*/
