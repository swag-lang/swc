/**
# Shaders

A function marked with 'Swag.Shader' runs on a graphics device. The compiler makes a
SPIR-V module of it for Vulkan 1.3, which the program gives to the driver. A shader is
plain Swag: it uses the same structures, the same vectors and the same functions as the
rest of the program, and no other tool is needed.
*/

/**
# The Entry Point

The parameter of a shader is the structure of its push constants. 'Swag.Workgroup' tells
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
# Invocations That Work Together

A 'groupshared' variable has one copy for each workgroup. 'Swag.Gpu.workgroupBarrier' waits
for all the invocations of the workgroup, which then see what the others wrote there.

An atomic such as 'Swag.Gpu.atomicAdd' changes a number that several invocations change at
once, in a buffer or in a 'groupshared' variable, and returns what it was. It orders nothing
else: 'Swag.Gpu.memoryBarrier' does it for the memories that it names.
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
# Exact Floats

The driver of a device can merge a product with a sum, and rounds once where the program
rounds twice. Two shaders that must find the same number, such as two passes over the same
geometry, use '#[Swag.StrictFloat]' on a function or on a block. In a shader, a block only
covers its own operations.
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
*/
