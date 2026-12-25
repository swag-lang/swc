#global public

using Core

// Names what a device computes for a program, beside the operations that every processor has.
//
// They are the functions of `Swag.Gpu`, and the ones on numbers that a device has an instruction for. Those before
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
    Any                      // Tells whether a lane of a mask is set
    All                      // Tells whether every lane of a mask is set
    SampleLevel              // Texel of a texture read by a sampler at coordinates of floats, in a mip level
    Gather                   // Channel of the four texels around some coordinates
    Fetch                    // Texel of a texture at coordinates of integers, in a mip level
    Extent                   // Number of texels of a mip level in each direction
    GlobalInvocationId       // Place of the invocation among all those of the dispatch
    LocalInvocationId        // Place of the invocation in its workgroup
    LocalInvocationIndex     // The same as one number
    WorkgroupId              // Place of the workgroup in the dispatch
    WorkgroupCount           // Number of workgroups of the dispatch
    ControlBarrier           // Waits for every invocation of the workgroup, whose writes to its memory are then seen
    MemoryBarrier            // Orders the writes to the memories that its argument tells, a constant
    ImageLoad                // Texel of an image
    ImageStore               // Writes a texel of an image
    AtomicAdd                // Changes a number of 32 bits behind an address, and gives what it was
    AtomicAnd
    AtomicOr
    AtomicXor
    AtomicMinS
    AtomicMinU
    AtomicMaxS
    AtomicMaxU
    AtomicExchange
    AtomicCompare     // Writes its last argument where the number is the second one
}

// First function that other invocations can see.
const FirstDeviceEffect = IrDeviceCall.ControlBarrier

// Tells whether a function that only depends on its arguments reads a texture, which costs far more than a computation.
func readsTexture(call: IrDeviceCall)->bool => call >= .SampleLevel and call <= .Extent

// Tells how the bytes behind an address are laid out, for a device that has to know it.
enum IrLayoutKind: u8
{
    Scalar        // A number of type `type`
    Vector        // `count` numbers of type `type`, one after the other
    Array         // `count` values of layout `element`, every `stride` bytes; zero when only the program knows how many
    Structure     // `count` members from `first` on in [[Compiler.IrDeviceTypes.members]]
}

// Describes a type of a device in memory.
struct IrLayout
{
    public kind:       IrLayoutKind     // Family
    public type:       IrType           // Type of a number
    public size:       u32              // Bytes that it takes
    public stride:     u32              // Bytes between two elements
    public element:    u32              // Layout of an element
    public count:      u32              // Number of lanes, of elements or of members
    public first:      u32              // First member
    public name:       String           // Name in the source, or nothing
    public hasAddress: bool             // An address is somewhere in it, which only a variable of a function can hold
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
    Buffer         // Memory that a shader reads and writes
    ReadBuffer     // Memory that nothing writes while the shader runs
    Texture        // Texels that a shader reads
    Sampler        // Way to read between texels
    Image          // Texels that a shader reads and writes
    Workgroup      // Memory that a workgroup shares, which has no descriptor. Its binding only tells it from the others.
}

// Names how the texels of an image are in memory, in the order of `Swag.Gpu.ImageFormat`.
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
    public kind:    IrResourceKind     // What each descriptor gives
    public set:     u32                // Its descriptor set
    public binding: u32                // Its binding there
    public layout:  u32                // Layout of an element of a buffer, or [[Compiler.NoValue]]
    public format:  IrImageFormat      // How the texels of an image are
}

// Names the stage of a device that starts a function.
enum IrStage: u8
{
    Compute     // Runs for each invocation of a dispatch
}

// Describes a function that a device starts.
struct IrShader
{
    public function:  u32               // Index in [[Compiler.IrModule.functions]]
    public stage:     IrStage           // What starts it
    public workgroup: [3] u32           // Number of invocations of a workgroup in each direction
    public constants: u32 = NoValue     // Layout of its push constants, whose address is its parameter, or [[Compiler.NoValue]]
}

// Describes what a module made for a device has beside its code. It is empty for a processor.
struct IrDevice
{
    public shaders:   Array!{IrShader}           // Functions that the device starts
    public resources: Array!{IrResource}         // Tables of descriptors, which [[Compiler.IrOp.ResourceAddress]] names
    public layouts:   Array!{IrLayout}           // Types in memory, each one once
    public members:   Array!{IrLayoutMember}     // Members of every structure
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
func maskOfLanes(type: IrType)->IrType => vectorTypeOf(.I32, laneCount(type))

// Returns the operation on numbers that the detail of an [[Compiler.IrOp.Each]] tells, which must be one.
#[Swag.Inline]
func eachOpOf(detail: u32)->IrOp
{
    let code = cast(u8, detail & 0xFF)
    return deref cast(*const IrOp, ref code)
}

// What the detail of an [[Compiler.IrOp.Each]] also has when its lanes round as [[Compiler.RoundedFloat]] tells for a float.
const RoundedEach = 0x100_u32

// Marks the operations on floats of `code` that a device could merge or reorder, for it to round each one by itself.
//
// The marks follow the operations where they are copied, so a function keeps its rounding wherever it is inlined.
func roundFloats(code: [..] IrInst)
{
    for ref inst in code
    {
        let op = inst.op == .Each ? eachOpOf(inst.detail) : inst.op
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
