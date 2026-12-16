#global namespace Spirv

using Swag, Core

// Kind of a decoded SPIR-V type.
enum TypeKind: u8
{
    Void
    Bool
    Int
    Float
    Vector
    Matrix
    Array
    RuntimeArray
    Struct
    Pointer
    Image
    Sampler
    SampledImage
    Function
}

// Marks an absent location, built-in or index in the decoded tables.
const NoValue = Swag.U32.Max

// One member of a decoded struct type.
struct MemberInfo
{
    type:         u32                  // Index of the member type.
    offset:       u32                  // Byte offset in the explicit layout (decoration `Offset`).
    wordOffset:   u32                  // Offset in 32-bit words of the register layout.
    matrixStride: u32                  // Byte stride between matrix columns or rows (decoration `MatrixStride`).
    rowMajor:     bool                 // Matrix stored row-major (decoration `RowMajor`).
    builtIn:      u32 = NoValue        // Built-in kind when the member is a built-in.
    location:     u32 = NoValue        // Interface location of the member, when given.
    component:    u32
    flat:         bool
    noPerspective: bool
}

// A decoded SPIR-V type.
//
// The register layout packs every value into consecutive 32-bit words: scalars and vectors take
// one word per component (two for 64-bit), matrices their columns one after the other, arrays and
// structs their elements and members without padding. The explicit layout is used only to read
// and write storage buffers, uniform buffers and push constants.
struct TypeInfo
{
    kind:       TypeKind
    signed:     bool                   // Signed integer.
    bits:       u32                    // Width of a scalar in bits.
    words:      u32                    // Size in words of the register layout.
    count:      u32                    // Components, columns, array length or member count.
    elem:       u32 = NoValue          // Element type of a vector, matrix, array, or pointee type of a pointer.
    first:      u32                    // First member in the member table for a struct.
    storage:    u32                    // Storage class of a pointer.
    arrayStride: u32                   // Byte stride of an array element in the explicit layout.
    rowMajor:   bool                   // Matrix decoration of the type when it is a matrix.
    matrixStride: u32
    contiguous: bool                   // The explicit layout equals the register layout.
    block:      bool                   // Struct decorated `Block` or `BufferBlock`.
    imageDim:   u32
    imageDepth: u32
    imageArrayed: u32
    imageMs:    u32
    imageSampled: u32
    imageFormat: u32
    sampledType: u32 = NoValue         // Sampled type of an image.
}

// Kind of a resource variable (a descriptor).
enum ResourceKind: u8
{
    Buffer           // Uniform or storage buffer block.
    Image            // Sampled or storage image.
    Sampler
    SampledImage     // A combined image sampler.
}

// A descriptor variable of the module.
struct ResourceVar
{
    id:        u32
    set:       u32
    binding:   u32
    kind:      ResourceKind
    type:      u32                     // Pointee type of the variable.
    arrayed:   bool                    // The variable is an array of descriptors.
    writable:  bool
}

// Stage of an entry point.
public enum Stage
{
    Vertex      // Vertex shader.
    Fragment    // Fragment shader.
    Compute     // Compute shader.
}

// One scalar or vector leaf of the interface of an entry point.
//
// A leaf holds up to four words that are read from or written to the interface by location and
// component, or that hold a built-in.
struct InterfaceLeaf
{
    output:    bool
    slot:      u32                     // First word of the leaf in the invocation memory.
    words:     u32
    location:  u32 = NoValue
    component: u32
    builtIn:   u32 = NoValue
    isFloat:   bool
    flat:      bool
    noPerspective: bool
    centroid:  bool
}

// A shader entry point of a [[SoftGpu.Spirv.Module]].
public struct EntryPoint
{
    public
    {
        name:      String             // Name of the entry point.
        stage:     Stage              // Stage of the entry point.
        localSize: [3] u32            // Workgroup size of a compute entry point, `1` otherwise.
        depthReplacing:     bool      // A fragment shader that writes `FragDepth`.
        earlyFragmentTests: bool      // The fragment shader asks for early depth and stencil tests.
        originUpperLeft:    bool      // Fragment coordinates have their origin at the upper left.
    }

    id:        u32
    function:  u32                     // Index of the entry function.
    leaves:    Array!{InterfaceLeaf}
    discards:  bool                    // The shader contains a discard or terminate instruction.
    writesDepth: bool
    usesSampleMask: bool
}

// Describes a function of the decoded program.
struct FunctionInfo
{
    id:        u32
    entryPc:   u32
    returnType: u32
    params:    Array!{u32}             // Slots of the parameters.
    paramWords: Array!{u32}
}
