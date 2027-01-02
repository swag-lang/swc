#global #[Swag.StrictSafety]
/**
# Shaders

A shader stage attribute such as 'Swag.Shader.Compute' marks a function that runs on a device. The compiler makes a
SPIR-V module of it for Vulkan 1.3, which the program gives to the driver. A shader is
plain Swag: it uses the same structures, the same vectors and the same functions as the
rest of the program, and no other tool is needed.
*/

/**
# The Entry Point

The parameter of a compute shader is the structure of its push constants. 'Swag.Shader.Compute' tells
how many invocations run together in each direction.

With 'using Swag', write 'Shader.Compute(64)' and 'Shader.globalInvocationId()'.
With 'using Swag.Shader', write 'Compute(64)' and 'globalInvocationId()'.

What only a device has is in 'Swag.Shader'. A buffer is named by its descriptor set, its
binding, and its place in the table of that binding. The first two are constants. The
result is the address of its first element.
*/

struct ScalePush
{
    source, target: u32     // Places of the buffers in the table
    scale: f32
}

func scaled(value: #simd [4] f32, scale: f32)->#simd [4] f32 => value * scale

#[Swag.Shader.Compute(64)]
func scaleValues(push: ScalePush)
{
    let index  = Swag.Shader.globalInvocationId().x
    let source = Swag.Shader.readBuffer!{#simd [4] f32}(0, 2, push.source)
    let target = Swag.Shader.buffer!{#simd [4] f32}(0, 2, push.target)
    target[index] = scaled(source[index], push.scale)
}

/**
The memory of a buffer has the layout of the Swag type: a structure can be written by the
program and read by the shader without padding added by hand.

# The Code Of A Shader

'Swag.Shader.of' gives the address of the 'Swag.Shader.Code' of a shader: the words of the
module, with what the program needs to start it. The words are known when the program runs,
and not yet in the code that runs at compile time. An optional type argument names the
expected push constant type. The compiler checks the type even when another structure has
the same size.

For diagnostics, 'sourceFile', 'sourceLine' and 'sourceColumn' identify the function name
or the 'parallel' keyword of a generated kernel. The line and byte column start at one.
The compiler records a path relative to the compilation directory, falling back to the file
name outside it. A shader loaded from words alone has an empty name for the source and
zero coordinates. These fields have no effect on shader layout or compatibility.

A compute argument block larger than the portable 128-byte push budget can have a second
entry in 'code.parameterVariant'. The original record still describes the declared block,
including all field offsets and padding. Explicit pipelines keep using its original words.
The second entry reads the same bytes from a read-only storage buffer at set zero, binding
two. Its only push word is the descriptor index. Keep the buffer alive until the dispatch
finishes and round the storage size up to a whole word. Check for an absent variant when
loading external code or using a different descriptor layout.
*/
#test
{
    let code: *const Swag.Shader.Code = Swag.Shader.of!{ScalePush}(scaleValues)
    Swag.require(code == Swag.Shader.of(scaleValues))
    Swag.require(code.sourceFile.count != 0 and code.sourceLine > 0 and code.sourceColumn > 0)
    Swag.require(code.words[0] == 0x0723_0203)     // Every SPIR-V module starts with this number
    Swag.require(code.stage == Swag.Shader.Stage.Compute)
    Swag.require(code.workgroup[0] == 64 and code.workgroup[1] == 1)
    Swag.require(code.constantSize == #sizeof(ScalePush))
}

/**
After specialization, 'code.resources' lists the descriptors reached by the stage. For a direct
index, 'descriptorOffset' is the byte offset of the index in the push constants. Read the actual
index before ordering accesses. Two parameters can name the same buffer. When 'hasResourceInfo'
is false, the indices may depend on shader data. 'hasResourceTableInfo' still identifies every
table when true. For each indirect index, order accesses to every resource the shader can
select from its table.
*/
#test
{
    let code = Swag.Shader.of(scaleValues)
    Swag.require(code.hasResourceInfo and code.resources.count == 2)
    for resource in code.resources
    {
        Swag.require(resource.stride == 4 * #sizeof(f32))
        if resource.descriptorOffset == #offsetof(ScalePush.source)
        {
            Swag.require(resource.access == .Read)
        }
        else
        {
            Swag.require(resource.descriptorOffset == #offsetof(ScalePush.target))
            Swag.require(resource.access == .Write)
        }
    }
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
    mtd const opIndexPtr(at: u32)->*T => Swag.Shader.buffer!{T}(0, 2, .index) + at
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

#[Swag.Shader.Compute(64)]
func moveParticles(push: MovePush)
{
    let index = Swag.Shader.globalInvocationId().x
    push.particles[index].place += push.particles[index].speed * push.delta
}

/**
[[Prism.Canvas]] has such structures for its images and its buffers.

# Textures And Images

A texture, a sampler and an image are named as a buffer is. 'Swag.Shader.sampleLevel' reads a
texture between its texels, 'fetch' reads one texel, and 'extent' gives the size. An image is
read and written texel by texel, and its format is a constant.
*/

struct CopyPush
{
    texture, linear, image: u32     // Places in the tables
}

#[Swag.Shader.Compute(8, y: 8)]
func halveImage(push: CopyPush)
{
    let texel   = cast(#simd [2] s32, Swag.Shader.globalInvocationId().xy)
    let texture = Swag.Shader.texture2D(0, 0, push.texture)
    let linear  = Swag.Shader.sampler(0, 1, push.linear)
    let size    = cast(#simd [2] f32, Swag.Shader.extent(texture))
    let color   = Swag.Shader.sampleLevel(texture, linear, (cast(#simd [2] f32, texel) * 2 + 1) / size, 0)
    Swag.Shader.store(Swag.Shader.image2D(0, 3, push.image, .Rgba16F), texel, color)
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

#[Swag.Shader.Compute(4, y: 4, z: 4)]
func lightVolume(push: LightPush)
{
    let cell   = Swag.Shader.globalInvocationId()
    let at     = (cast(#simd [3] f32, cell) + 0.5) / push.size
    let light  = Swag.Shader.sampleLevel(Swag.Shader.texture3D(0, 0, push.volume), Swag.Shader.sampler(0, 1, push.linear), at, 0)
    let shadow = Swag.Shader.sampleCompare(Swag.Shader.texture2D(0, 0, push.shadows), Swag.Shader.sampler(0, 1, push.comparer), at.xy, at.z)
    Swag.Shader.store(Swag.Shader.image3D(0, 3, push.target, .Rgba16F), cast(#simd [3] s32, cell), light * shadow)
}

/**
A shader can follow a ray through a scene. 'Swag.Shader.startRay' starts it in a variable of type
'Swag.Shader.RayQuery', which only the functions of 'Swag.Shader' read and write. The address of the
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

#[Swag.Shader.Compute(64)]
func traceShadows(push: ShadePush)
{
    let index = Swag.Shader.globalInvocationId().x
    let ray   = Swag.Shader.readBuffer!{ShadowRay}(0, 2, push.rays)[index]
    var query: Swag.Shader.RayQuery
    Swag.Shader.startRay(ref query, push.scene, .FirstHit, 0xFF, ray.origin, 0, ray.direction, ray.reach)
    while Swag.Shader.nextCandidate(ref query)
    {
        // A surface seen from behind does not stop the light.
        if Swag.Shader.hitKind(ref query, .Candidate) == .Triangle and Swag.Shader.isHitFrontFacing(ref query, .Candidate)
        {
            Swag.Shader.acceptCandidate(ref query)
        }
    }

    let isLit = Swag.Shader.hitKind(ref query, .Committed) == .None
    Swag.Shader.buffer!{f32}(0, 2, push.shadows)[index] = isLit ? 1 : 0
}

/**
# Drawing

A 'Swag.Shader.Vertex' shader runs for each vertex of a draw, and a 'Swag.Shader.Fragment' shader for each pixel
that a triangle covers. What the first one returns goes to the second one, which takes it as
a parameter. Its other parameter is the structure of the push constants, and each of them can
be left out.

A field attribute specifies its role. 'Swag.Shader.Position' is the place of
the vertex in clip space. The other fields are what the two stages share: a float changes
smoothly between the vertices, and an integer is the one of the first vertex.
*/

struct DiscVarying
{
    #[Swag.Shader.Position]
    position: #simd [4] f32
    local:    #simd [2] f32     // From -1 to 1 across the square
}

struct DiscPush
{
    center, size: #simd [2] f32
    color:        #simd [4] f32
}

#[Swag.Shader.Vertex]
func placeDisc(push: DiscPush)->DiscVarying
{
    const Corners: [4] #simd [2] f32 = [[-1, -1], [1, -1], [-1, 1], [1, 1]]
    let local = Corners[Swag.Shader.vertexIndex() % 4]
    let place = push.center + local * push.size
    return {position: [place.x, place.y, 0, 1], local: local}
}

/**
A pipeline can also draw a square around each vertex instead of a triangle for three of them.
Its side, in pixels, is the field 'Swag.Shader.PointSize' of what the vertex shader returns. Use it to
shade blocks of pixels: two triangles shade twice the pixels beside their common side.
*/

struct BlockVarying
{
    #[Swag.Shader.Position]
    position: #simd [4] f32

    #[Swag.Shader.PointSize]
    side: f32
}

#[Swag.Shader.Vertex]
func placeBlock()->BlockVarying => {position: [0, 0, 0, 1], side: 8}

/**
A number or a vector that a fragment returns is its first color. A structure gives several
colors, and a 'Swag.Shader.Depth' field gives the depth of the fragment.

Fragments run by squares of two pixels. 'Swag.Shader.dFdx' and 'dFdy' tell how much a value
changes to the next pixel of the square, and 'fwidth' adds their sizes. 'Swag.Shader.sample' uses
them to choose the size of the texels that it reads. The four fragments must all come there:
such a call is made before a choice that they can answer differently, not after.

'Swag.Shader.discardFragment' ends a fragment that writes nothing. 'demoteFragment' writes
nothing either, but goes on for the other fragments of its square.
*/

#[Swag.Shader.Fragment]
func paintDisc(varying: DiscVarying, push: DiscPush)->#simd [4] f32
{
    let distance = Swag.sqrt(varying.local.x * varying.local.x + varying.local.y * varying.local.y)
    let edge     = Swag.Shader.fwidth(distance)
    if distance > 1
    {
        Swag.Shader.discardFragment()
    }

    return push.color * Swag.min((1 - distance) / edge, 1)
}

/**
An input structure whose fields have no stage attributes is marked with
'#[Swag.Shader.StageInput]' on the parameter. For a vertex, it is what the buffers of vertices hold.
'#[Swag.Shader.EarlyDepthTest]' on a fragment makes the depth test before it runs.
*/

struct MeshVertex
{
    position: #simd [3] f32
    uv:       #simd [2] f32
}

#[Swag.Shader.Vertex]
func placeMesh(#[Swag.Shader.StageInput] vertex: MeshVertex)->DiscVarying
{
    return {position: [vertex.position.x, vertex.position.y, vertex.position.z, 1], local: vertex.uv}
}

#test
{
    Swag.require(Swag.Shader.of(placeDisc).stage == .Vertex)
    Swag.require(Swag.Shader.of(placeBlock).stage == .Vertex)
    Swag.require(Swag.Shader.of(paintDisc).stage == .Fragment)
    Swag.require(Swag.Shader.of(placeMesh).constantSize == 0)
}

/**
# Specialization

A parameter marked with '#[Swag.Shader.Specialize]' holds what the program chooses when it makes a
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

#[Swag.Shader.Fragment]
func paintPaper(varying: DiscVarying, push: DiscPush, #[Swag.Shader.Specialize] key: PaperKey)->#simd [4] f32
{
    if not key.hasPattern
    {
        return push.color
    }

    let texture = Swag.Shader.texture2D(0, 0, 0)
    return push.color * Swag.Shader.sample(texture, Swag.Shader.sampler(0, 1, 0), varying.local) * key.contrast
}

#test
{
    Swag.require(Swag.Shader.of(paintPaper).specializationSize == #sizeof(PaperKey))
    Swag.require(Swag.Shader.of(paintDisc).specializationSize == 0)
}

/**
# Generic Shaders

What the program knows when it is built is a generic parameter instead. It must be a number, a
boolean or a value of an enumeration. 'Swag.Shader.of' names the shader with its arguments, and
makes one module for each list of them. A condition '#static if' then chooses the code, and
even the declarations.
*/

#[Swag.Shader.Compute(64)]
func reduceValues!{IsSum: bool, Radius: u32}(push: ScalePush)
{
    let index  = Swag.Shader.globalInvocationId().x
    let source = Swag.Shader.readBuffer!{f32}(0, 2, push.source)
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

    Swag.Shader.buffer!{f32}(0, 2, push.target)[index] = result * push.scale
}

#test
{
    let sum     = Swag.Shader.of(reduceValues!{true, 4})
    let largest = Swag.Shader.of(reduceValues!{false, 4})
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

#[Swag.Shader.Compute(64)]
func fillNoise(push: ScalePush)
{
    let index = Swag.Shader.globalInvocationId().x
    let first = nextRandom(index)
    Swag.Shader.buffer!{u32}(0, 2, push.target)[index] = nextRandom(first)
}

/**
# Invocations That Work Together

A 'groupshared' variable has one copy for each workgroup. 'Swag.Shader.workgroupBarrier' waits
for all the invocations of the workgroup, which then see what the others wrote there.

Every invocation in the group must reach the same barriers in the same order. Guard
the work on an element with a bounds test and place the barrier after that test.
Returning early can leave the other invocations waiting.

For compute shaders the compiler follows a bounded number of steps in workgroup
'(0, 0, 0)', including inlined helpers. When two invocations demonstrably disagree,
the diagnostic gives their zero-based local indices and the one-based barrier number.
A branch that depends on a buffer or a push constant can stop the check. The program
must still ensure participation for every group and every dispatch.

An atomic such as 'Swag.Shader.atomicAdd' changes a number that several invocations change at
once, in a buffer or in a 'groupshared' variable, and returns what it was. The number has 32 or 64
bits. An atomic orders nothing else: 'Swag.Shader.memoryBarrier' does it for the memories that it names.

When invocations read what others write in a buffer while the shader runs, name it by
'Swag.Shader.coherentBuffer' instead of 'Swag.Shader.buffer'.
*/

struct CountPush
{
    source, total, count: u32
}

groupshared var GroupCount: u32

#[Swag.Shader.Compute(64)]
func countPositive(push: CountPush)
{
    let index  = Swag.Shader.globalInvocationId().x
    let source = Swag.Shader.readBuffer!{f32}(0, 2, push.source)
    if Swag.Shader.localInvocationIndex() == 0
    {
        GroupCount = 0
    }

    Swag.Shader.workgroupBarrier()
    if index < push.count and source[index] > 0
    {
        Swag.Shader.atomicAdd(ref GroupCount, 1)
    }

    // One invocation adds the count of its workgroup to the total.
    Swag.Shader.workgroupBarrier()
    if Swag.Shader.localInvocationIndex() == 0
    {
        Swag.Shader.atomicAdd(ref Swag.Shader.buffer!{u32}(0, 2, push.total)[0], GroupCount)
    }
}

/**
# Task and Mesh Stages

A 'Swag.Shader.Mesh' entry point replaces the vertex stage. Its invocations run by workgroups, and each
workgroup gives some vertices and triangles. A 'Swag.Shader.Task' entry point can come before it, to tell
how many of these workgroups to run.

They return nothing, and write behind parameters that are pointers. The type of each one tells
what it is:

- '*T' is what a task gives to the meshes that it starts, which get it as a '*const T'.
- '*[N] T' is at most 'N' vertices, when a field of 'T' is a position.
- '*[N] #simd [3] u32' is at most 'N' triangles, each one the places of its vertices.
- '*[N] T' of another structure is what each triangle has of its own. A fragment reads such a
  value in a field that is '.PerPrimitive'.

'Swag.Shader.setMeshOutputs' tells how many vertices and triangles there are, before the first one
is written. 'Swag.Shader.emitMeshTasks' ends a task.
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

#[Swag.Shader.Task]
func launchBlades(push: BladePush, payload: *BladeTasks)
{
    let group = Swag.Shader.workgroupId().x * 16
    payload.first = group
    Swag.Shader.emitMeshTasks([Swag.min(push.count - group, 16), 1, 1])
}

#[Swag.Shader.Mesh]
func buildBlade(push: BladePush, payload: *const BladeTasks, vertices: *[3] DiscVarying, triangles: *[1] #simd [3] u32, sides: *[1] BladeSide)
{
    let index = payload.first + Swag.Shader.workgroupId().x
    let foot  = Swag.Shader.readBuffer!{#simd [4] f32}(0, 2, push.blades)[index]
    Swag.Shader.setMeshOutputs(3, 1)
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
    Swag.require(Swag.Shader.of(launchBlades).stage == .Task)
    Swag.require(Swag.Shader.of(buildBlade).stage == .Mesh)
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
The same function can also run on the processor.
*/
#test
{
    Swag.require(distanceTo([0, 1, 0, -2], [5, 3, 1]) == 1)
}

/**
# Floating-Point Controls

Apply '#[Swag.Shader.StrictFloat32]' to the entry point when a shader needs
the device to round to nearest with ties to even, preserve subnormal numbers
and retain signed zeros, infinities and NaNs for 'f32'. This includes the
operation ordering of 'Swag.StrictFloat'. A shader that only uses
'Swag.StrictFloat' leaves the device modes at their defaults.

The device needs all three controls. A device that lacks one rejects the
shader. These modes do not guarantee identical approximations for functions
such as sine on different devices.
*/
#[Swag.Shader.Compute(64), Swag.Shader.StrictFloat32]
func scaleAndOffset(push: ScalePush)
{
    let index  = Swag.Shader.globalInvocationId().x
    let source = Swag.Shader.readBuffer!{f32}(0, 2, push.source)
    let target = Swag.Shader.buffer!{f32}(0, 2, push.target)
    target[index] = source[index] * push.scale + 1
}

#test
{
    let code = Swag.Shader.of!{ScalePush}(scaleAndOffset)
    Swag.require(code.stage == .Compute and code.workgroup[0] == 64)
}

/**
# What A Shader Cannot Do

A device has no heap, no stack that grows, and no address of a function. The compiler
refuses a shader that allocates, that fails with an error, that calls itself, or whose
parameter holds something else than numbers, vectors, arrays and structures. A function of
'Swag.Shader' has no meaning on a processor, where a call to it stops the program.

Mistakes such as an index out of range are not detected on a device.

'swc sema --shaders-dir' and 'swc build --shaders-dir' write the module of each shader in a
directory, for the tools of Vulkan, and '--shader-stats' shows what each one costs.

'swc sema --shader <name>' compiles one shader alone, without checking the rest of the program, and writes a
line that describes it. [[Prism.Canvas]] draws with it while a script runs: save the file, and the image
takes the new shader.
*/
