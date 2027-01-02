#global public

using Core

// Names what a device computes for a program, beside the operations that every processor has.
//
// They are the functions of `Swag.Shader`, and the ones on numbers that a device has an instruction for. Those before
// [[Compiler.FirstDeviceEffect]] only depend on their arguments: they are the operations of
// [[Compiler.IrOp.Compute]], and the others those of [[Compiler.IrOp.Device]].
enum IrDeviceCall: u8
{
    Dot           // Sum of the products of the lanes
    Cross         // Cross product of three lanes
    Length        // Length of a vector
    Normalize     // Vector of the same direction, whose length is one
    MinF          // Lesser of two floats
    MaxF          // Greater of two floats
    MinS          // Lesser of two signed integers
    MaxS          // Greater of two signed integers
    MinU          // Lesser of two unsigned integers
    MaxU          // Greater of two unsigned integers
    AbsF          // Float without its sign
    AbsS          // Signed integer without its sign, wrapping
    Sin           // The functions of the same name in `Swag`, on floats
    Cos
    Tan
    ASin
    ACos
    ATan
    ATan2
    SinH
    CosH
    TanH
    Pow
    Exp
    Exp2
    Log
    Log2
    RoundEven       // Nearest whole number, the even one when there are two
    ReverseBits     // Integer whose first bit is the last one of the other
    PackHalf2       // Two half floats in an integer, the first lane in its low bits. The next ones are alike.
    PackUnorm2      // Two numbers from 0 to 1, on 16 bits each
    PackSnorm2      // Two numbers from -1 to 1
    PackUnorm4      // Four numbers from 0 to 1, on 8 bits each
    PackSnorm4
    UnpackHalf2     // The vectors that they were made of
    UnpackUnorm2
    UnpackSnorm2
    UnpackUnorm4
    UnpackSnorm4
    Any                      // Tells whether a lane of a mask is set
    All                      // Tells whether every lane of a mask is set
    DerivativeX              // How much a value changes with the next pixel of the row
    DerivativeY              // The same with the next pixel of the column
    DerivativeWidth          // The sum of the sizes of both
    Sample                   // Texel of a texture read by a sampler at coordinates of floats, whose changes give the mip level
    SampleLevel              // The same in a given mip level
    SampleGradient           // The same in the mip level that given changes of the coordinates have
    SampleCompare            // Share of the texels around some coordinates that a sampler accepts beside a number
    Gather                   // Channel of the four texels around some coordinates
    Fetch                    // Texel of a texture at coordinates of integers, in a mip level
    Extent                   // Number of texels of a mip level in each direction
    LevelCount               // Number of mip levels of a texture
    SampleCount              // Number of samples of a texel
    GlobalInvocationId       // Place of the invocation among all those of the dispatch
    LocalInvocationId        // Place of the invocation in its workgroup
    LocalInvocationIndex     // The same as one number
    WorkgroupId              // Place of the workgroup in the dispatch
    WorkgroupCount           // Number of workgroups of the dispatch
    VertexIndex              // Place of the vertex in its draw
    InstanceIndex            // Instance that is drawn
    FragmentPosition         // Place of the fragment on the screen, its depth and the inverse of its last coordinate
    IsFrontFacing            // Tells whether the triangle of the fragment faces the camera
    PrimitiveIndex           // Place of the triangle in its draw
    ControlBarrier           // Waits for every invocation of the workgroup, whose writes to its memory are then seen
    MemoryBarrier            // Orders the writes to the memories that its argument tells, a constant
    ImageLoad                // Texel of an image
    ImageStore               // Writes a texel of an image
    AtomicAdd                // Changes a number of 32 or 64 bits behind an address, and gives what it was
    AtomicAnd
    AtomicOr
    AtomicXor
    AtomicMinS
    AtomicMinU
    AtomicMaxS
    AtomicMaxU
    AtomicExchange
    AtomicCompare     // Writes its last argument where the number is the second one
    RayStart          // Prepares a ray in the variable behind the first argument. The next ones only touch this variable.
    RayNext           // Goes to the next candidate, and tells whether there is one
    RayAccept         // Accepts a triangle
    RayAcceptBox      // Accepts what is in a box, at a distance
    RayStop           // Ends the ray
    HitKind           // What the hit is that the second argument tells, a constant, in the order of `Swag.Shader.RayHitKind`
    HitDistance       // What is known of it
    HitCustomIndex
    HitInstance
    HitTableOffset
    HitGeometry
    HitPrimitive
    HitWeights
    HitIsFrontFacing
    HitObjectOrigin
    HitObjectDirection
    Discard           // Ends the invocation of a fragment, which writes nothing. A [[Compiler.IrOp.Trap]] follows it.
    Demote            // Makes the fragment write nothing, and goes on
    EmitTasks         // Starts a number of mesh workgroups in each direction, and ends the task. A [[Compiler.IrOp.Trap]] follows it.
    SetMeshCounts     // Tells how many vertices and triangles a mesh has
}

// First function that other invocations can see.
const FirstDeviceEffect = IrDeviceCall.ControlBarrier

// First function that gives what the device knows of the invocation.
const FirstDeviceInput = IrDeviceCall.GlobalInvocationId

// Tells whether a function that only depends on its arguments reads a texture, which costs far more than a computation.
func readsTexture(call: IrDeviceCall)->bool => call >= .Sample and call <= .SampleCount

// Tells whether a function gives texels, and not what is known of the texture.
func readsTexels(call: IrDeviceCall)->bool => call >= .Sample and call < .Extent

// Tells whether a function follows a ray. It only reads and writes the variable that holds the ray.
func followsRay(call: IrDeviceCall)->bool => call >= .RayStart and call <= .HitObjectDirection

// Tells whether a function computes with the values of the neighbor invocations. All of them must come to it: it cannot go
// under a condition that was not there.
func isShared(call: IrDeviceCall)->bool => call >= .DerivativeX and call <= .Sample

// Tells how the bytes behind an address are laid out, for a device that has to know it.
enum IrLayoutKind: u8
{
    Scalar        // A number of type `type`
    Vector        // `count` numbers of type `type`, one after the other
    Array         // `count` values of layout `element`, every `stride` bytes; zero when only the program knows how many
    Structure     // `count` members from `first` on in [[Compiler.IrDeviceTypes.members]]
    Ray           // The state of a ray, which only the device knows
}

// Describes a type of a device in memory.
struct IrLayout
{
    public kind:    IrLayoutKind     // Family
    public type:    IrType           // Type of a number
    public size:    u32              // Bytes that it takes
    public stride:  u32              // Bytes between two elements
    public element: u32              // Layout of an element
    public count:   u32              // Number of lanes, of elements or of members
    public first:   u32              // First member
    public name:    String           // Name in the source, or nothing
    public isLocal: bool             // Only a variable of a function can hold it, since an address or a ray is somewhere in it
}

// Describes a member of a structure in memory.
struct IrLayoutMember
{
    public name:   String     // Name in the source
    public offset: u32        // Place in bytes
    public layout: u32        // Its layout
}

// Names what a program reaches through a descriptor.
enum IrResourceKind: u8
{
    Buffer             // Memory that a shader reads and writes
    ReadBuffer         // Memory that nothing writes while the shader runs
    CoherentBuffer     // Memory where each invocation sees what the others write
    Texture            // Texels that a shader reads
    Sampler            // Way to read between texels
    Image              // Texels that a shader reads and writes
    Workgroup          // Memory that a workgroup shares, which has no descriptor. Its binding only tells it from the others.
    Private            // Memory of each invocation, in the same way. The optimizer makes a stack variable of it.
}

// Names how the texels of a texture or of an image are found.
enum IrImageShape: u8
{
    Plane       // By two coordinates
    Planes      // By two coordinates and the number of a plane
    Volume      // By three coordinates
    Cube        // By a direction from the center of a cube
    Samples     // By two coordinates and the number of a sample
}

// Names how the texels of an image are in memory, in the order of `Swag.Shader.ImageFormat`.
enum IrImageFormat: u8
{
    Rgba32F
    Rgba16F
    R32F
    Rgba8
    Rg32F
    Rg16F
    R16F
}

// Describes a table of descriptors of a device.
struct IrResource
{
    public kind:      IrResourceKind     // What each descriptor gives
    public set:       u32                // Its descriptor set
    public binding:   u32                // Its binding there
    public layout:    u32                // Layout of an element of a buffer, or [[Compiler.NoValue]]
    public format:    IrImageFormat      // How the texels of an image are
    public shape:     IrImageShape       // How the texels of a texture or of an image are found
    public isInteger: bool               // The texels are integers
}

// Names the stage of a device that starts a function, in the order of `Swag.ShaderStage`.
enum IrStage: u8
{
    Compute      // Runs for each invocation of a dispatch
    Vertex       // Runs for each vertex of a draw
    Fragment     // Runs for each pixel that a triangle covers
    Task         // Runs by workgroups, and starts those of the next stage
    Mesh         // Runs by workgroups, and gives vertices and triangles
}

// Tells whether the invocations of a stage run by workgroups.
func hasWorkgroups(stage: IrStage)->bool => stage != .Vertex and stage != .Fragment

// Names the field attributes of `Swag.Shader`.
enum IrFieldRole: u8
{
    Smooth             // Goes from a vertex to another one in perspective
    Linear             // Does it on the screen
    Sample             // Is computed again at each sample
    Flat               // Is the one of the first vertex
    PerPrimitive       // Is the one of the triangle
    Position           // Place in clip space
    StrictPosition     // The same, with the same bits in each shader that computes it alike
    Depth              // Depth of a fragment
    PrimitiveIndex     // Number of a triangle
    PointSize          // Side of the square of a vertex
}

// Tells whether a role is one that the two stages find by a number.
func hasLocation(role: IrFieldRole)->bool => role < .Position

// Describes a field that goes from a stage to the next one.
struct IrStageField
{
    public role:     IrFieldRole     // What it is
    public location: u32             // Number that both stages know it by, when its role has one
}

// Names a memory that a device gives to a function that it starts.
enum IrShaderMemory: u8
{
    Constants          // The push constants
    Specialization     // What the program gives when it makes the pipeline
    Inputs             // What the previous stage gives
    Outputs            // What the next stage gets
    Payload            // What a task gives to the meshes that it starts
    Vertices           // The vertices of a mesh, an array
    Triangles          // The places of the three vertices of each triangle, an array
    Primitives         // What each triangle has of its own, an array
}

// Describes a memory that a device gives to a function that it starts, through the address in one of its parameters.
struct IrShaderParameter
{
    public memory: IrShaderMemory     // Which one it is
    public layout: u32     // What it holds
    public first:  u32     // First field of a memory that goes between two stages, in [[Compiler.IrDevice.fields]]
}

// Describes a function that a device starts.
struct IrShader
{
    public function:   u32         // Index in [[Compiler.IrModule.functions]]
    public stage:      IrStage     // What starts it
    public workgroup:  [3] u32     // Number of invocations of a workgroup in each direction
    public parameters: Array!{IrShaderParameter}     // What each of its parameters is, then what it returns when it has a value
    public testsEarly: bool        // The depth test comes before it
    public strictFloat32: bool     // The entry point requests 32-bit floating-point execution modes
    public locations:  u32         // Number of locations that the vertices and the triangles of a mesh take
}

impl IrShader
{
    // Returns the layout of a memory, or [[Compiler.NoValue]] when the function has none.
    mtd const layoutOf(memory: IrShaderMemory)->u32
    {
        for parameter in .parameters where parameter.memory == memory
        {
            return parameter.layout
        }

        return NoValue
    }
}

// Describes what a module made for a device has beside its code. It is empty for a processor.
struct IrDevice
{
    public shaders:   Array!{IrShader}           // Functions that the device starts
    public resources: Array!{IrResource}         // Tables of descriptors, which [[Compiler.IrOp.ResourceAddress]] names
    public layouts:   Array!{IrLayout}           // Types in memory, each one once
    public members:   Array!{IrLayoutMember}     // Members of every structure
    public fields:    Array!{IrStageField}       // Fields of the inputs and of the outputs, one for each member of their structures
}

internal impl IrDevice
{
    // Returns the members of a structure.
    mtd const membersOf(layout: *const IrLayout)->[..] const IrLayoutMember => rangeOf(ref .members, layout.first, layout.count)
}

// Returns the vector of `count` lanes of type `lane`, or `Void` when no device has it.
func vectorTypeOf(lane: IrType, count: u32)->IrType
{
    if count < 2 or count > 4
    {
        return .Void
    }

    const Floats   = [IrType.F32x2, .F32x3, .F32x4]
    const Integers = [IrType.I32x2, .I32x3, .I32x4]
    return lane == .F32 ? Floats[count - 2] : lane == .I32 ? Integers[count - 2] : .Void
}

#[Swag.Inline]
{
    // Tells whether `type` is a vector whose lanes have a type of their own.
    func hasLanes(type: IrType)->bool
        where never writes => type >= .F32x2

    // Returns the type of the lanes of `type`, which is itself for a scalar.
    func laneOf(type: IrType)->IrType => not hasLanes(type) ? type : type <= .F32x4 ? .F32 : .I32

    // Returns the number of lanes of `type`, which is one for a scalar.
    func laneCount(type: IrType)->u32
    {
        return not hasLanes(type) ? 1_u32 : type <= .F32x4 ? cast(u32, cast(u8, type) - cast(u8, IrType.F32x2)) + 2 : cast(u32, cast(u8, type) - cast(u8, IrType.I32x2)) + 2
    }
}

// Returns the vector that a comparison of vectors of type `type` gives.
private func maskOfLanes(type: IrType)->IrType => vectorTypeOf(.I32, laneCount(type))

// Returns the operation on numbers that the detail of an [[Compiler.IrOp.Each]] tells, which must be one.
#[Swag.Inline]
func eachOpOf(detail: u32)->IrOp
{
    let code = cast(u8, detail & 0xFF)
    return deref cast(*const IrOp, ref code)
}

// Returns the operation of an instruction, or the one on each lane.
#[Swag.Inline]
func laneOpOf(inst: *const IrInst)->IrOp => inst.op == .Each ? eachOpOf(inst.detail) : inst.op

// What the detail of an [[Compiler.IrOp.Each]] also has when its lanes round as [[Compiler.RoundedFloat]] tells for a float.
const RoundedEach = 0x100_u32

// Marks the operations on floats of `code` that a device could merge or reorder, for it to round each one by itself.
//
// The marks follow the operations where they are copied, so a function keeps its rounding wherever it is inlined.
func roundFloats(code: [..] IrInst)
{
    for ref inst in code
    {
        let op = laneOpOf(inst)
        if op < .AddF or op > .DivF
        {
            continue
        }

        if inst.op == .Each
        {
            inst.detail |= RoundedEach
        }
        else
        {
            inst.imm = RoundedFloat
        }
    }
}

// Returns the function that the detail of a [[Compiler.IrOp.Compute]] or of a [[Compiler.IrOp.Device]] tells.
#[Swag.Inline]
func deviceCallOf(detail: u32)->IrDeviceCall
{
    let code = cast(u8, detail & 0xFF)
    return deref cast(*const IrDeviceCall, ref code)
}

// Returns which lane of its two operands lane `index` of a [[Compiler.IrOp.Shuffle]] is: those of the second one come
// after all those of the first one.
#[Swag.Inline]
func shuffledLane(detail, index: u32)->u32 => detail >> (index * 4) & 0xF
