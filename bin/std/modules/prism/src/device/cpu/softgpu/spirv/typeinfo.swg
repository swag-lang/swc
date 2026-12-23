#global namespace SoftGpu.Spirv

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
    AccelerationStructure
    RayQuery
}

// Marks an absent location, built-in or index in the decoded tables.
const NoValue = Swag.U32.Max

// One member of a decoded struct type.
struct MemberInfo
{
    type:          u32               // Index of the member type.
    offset:        u32               // Byte offset in the explicit layout (decoration `Offset`).
    wordOffset:    u32               // Offset in 32-bit words of the register layout.
    matrixStride:  u32               // Byte stride between matrix columns or rows (decoration `MatrixStride`).
    rowMajor:      bool              // Matrix stored row-major (decoration `RowMajor`).
    builtIn:       u32 = NoValue     // Built-in kind when the member is a built-in.
    location:      u32 = NoValue     // Interface location of the member, when given.
    component:     u32
    flat:          bool
    noPerspective: bool
    perPrimitive:  bool     // An output of a mesh shader, or an input of a fragment shader, that each primitive gives once.
}

// A decoded SPIR-V type.
//
// The register layout packs every value into consecutive 32-bit words: scalars and vectors take
// one word per component (two for 64-bit), matrices their columns one after the other, arrays and
// structs their elements and members without padding. The explicit layout is used only to read
// and write storage buffers, uniform buffers and push constants.
struct TypeInfo
{
    kind:         TypeKind
    signed:       bool     // Signed integer.
    bits:         u32      // Width of a scalar in bits.
    words:        u32      // Size in words of the register layout.
    count:        u32      // Components, columns, array length or member count.
    elem:         u32 = NoValue     // Element type of a vector, matrix, array, or pointee type of a pointer.
    first:        u32      // First member in the member table for a struct.
    storage:      u32      // Storage class of a pointer.
    arrayStride:  u32      // Byte stride of an array element in the explicit layout.
    rowMajor:     bool     // Matrix decoration of the type when it is a matrix.
    matrixStride: u32
    elemBytes:    u32 = 4     // Bytes of a component of a scalar, vector or matrix in the explicit layout.
    contiguous:   bool        // The explicit layout equals the register layout.
    block:        bool        // Struct decorated `Block` or `BufferBlock`.
    imageDim:     u32
    imageDepth:   u32
    imageArrayed: u32
    imageMs:      u32
    imageSampled: u32
    imageFormat:  u32
    sampledType:  u32 = NoValue     // Sampled type of an image.
}

// Kind of a resource variable (a descriptor).
enum ResourceKind: u8
{
    Buffer     // Uniform or storage buffer block.
    Image      // Sampled or storage image.
    Sampler
    SampledImage     // A combined image sampler.
    AccelerationStructure
}

// A descriptor variable of the module.
struct ResourceVar
{
    id:       u32
    set:      u32
    binding:  u32
    kind:     ResourceKind
    type:     u32      // Pointee type of the variable.
    arrayed:  bool     // The variable is an array of descriptors.
    writable: bool
    storage:  u32     // Storage class of the variable.
}

// Stage of an entry point.
public enum Stage
{
    Vertex       // Vertex shader.
    Fragment     // Fragment shader.
    Compute      // Compute shader.
    Task         // Task shader, which launches mesh shader workgroups.
    Mesh         // Mesh shader.
}

// One scalar or vector leaf of the interface of an entry point.
//
// A leaf holds up to four words that are read from or written to the interface by location and
// component, or that hold a built-in.
struct InterfaceLeaf
{
    output:        bool
    slot:          u32     // First word of the leaf in the invocation memory.
    words:         u32
    location:      u32 = NoValue
    component:     u32
    builtIn:       u32 = NoValue
    isFloat:       bool
    kind:          ComponentKind
    flat:          bool
    noPerspective: bool
    centroid:      bool
    perSample:     bool
    perPrimitive:  bool

    // Only for an output of a mesh shader, whose `slot` is its first word for element zero in the
    // workgroup memory.
    stride:  u32      // Words from an element to the next.
    written: bool     // Some instruction writes it.
}

// Type of the components of an interface variable.
public enum ComponentKind
{
    Float     // 32-bit floating point.
    Sint      // 32-bit signed integer.
    Uint      // 32-bit unsigned integer.
    Bool      // Boolean, stored as one word.
}

// An input or an output of an entry point that has a location: one scalar or vector, or one
// column of a matrix, or one element of an array.
//
// A vertex shader's inputs are its vertex attributes, its outputs and a fragment shader's inputs
// are the varyings, and a fragment shader's outputs are its color attachments. Components are
// numbered from zero within the four of a location, so a `vec2` at component two takes `z` and `w`.
public struct InterfaceVariable
{
    public
    {
        location:      u32      // Location of the first component.
        component:     u32      // First component used within the location, zero to three.
        components:    u32      // Number of components, one to four.
        kind:          ComponentKind     // Type of the components.
        flat:          bool     // Not interpolated: the value of the provoking vertex.
        noPerspective: bool     // Interpolated linearly in window space, without perspective correction.
        centroid:      bool     // Interpolated inside the covered area of the pixel.
        perSample:     bool     // Interpolated at each sample, which makes the shader run once per sample.
        perPrimitive:  bool     // Given once for each primitive by a mesh shader; `flat` is set too.
    }
}

// Kind of a descriptor that a shader reads or writes.
public enum DescriptorKind
{
    UniformBuffer             // Uniform buffer block.
    StorageBuffer             // Storage buffer block.
    SampledImage              // Image that is sampled or fetched, without a sampler.
    StorageImage              // Image that is read and written without a sampler.
    Sampler                   // Sampler state.
    CombinedImageSampler      // Image and sampler bound together.
    AccelerationStructure     // Top level acceleration structure that ray queries trace.
}

// Dimensionality of an image descriptor.
public enum ImageDimension
{
    Dim1D           // One-dimensional image.
    Dim2D           // Two-dimensional image.
    Dim3D           // Three-dimensional image.
    Cube            // Cube map.
    Rect            // Rectangle image, without normalized coordinates.
    Buffer          // Texel buffer.
    SubpassData     // Input attachment.
}

// A descriptor binding that an entry point uses.
//
// Several bindings may share the same set and binding numbers when the shader declares separate
// descriptor arrays for different image shapes; each array is listed with its own shape.
public struct DescriptorBinding
{
    public
    {
        set:          u32                // Descriptor set.
        binding:      u32                // Binding number within the set.
        count:        u32                // Number of descriptors of the array, one for a single descriptor, zero when the array is unsized.
        kind:         DescriptorKind     // Type of the descriptor.
        writable:     bool               // The shader may write to the resource.
        dimension:    ImageDimension     // Shape of an image descriptor.
        arrayed:      bool               // An image descriptor of an array of layers.
        multisampled: bool               // An image descriptor of multisampled content.
        depth:        bool               // An image descriptor that the shader samples with a depth comparison.
        sampledKind:  ComponentKind      // Type of the texels that an image descriptor returns.
    }
}

// A shader entry point of a [[Prism.SoftGpu.Spirv.Module]].
public struct EntryPoint
{
    public
    {
        name:               String                        // Name of the entry point.
        stage:              Stage                         // Stage of the entry point.
        localSize:          [3] u32                       // Workgroup size of a compute, task or mesh entry point, `1` otherwise.
        depthReplacing:     bool                          // A fragment shader that writes `FragDepth`.
        earlyFragmentTests: bool                          // The fragment shader asks for early depth and stencil tests.
        originUpperLeft:    bool                          // Fragment coordinates have their origin at the upper left.
        discards:           bool                          // The shader contains a discard, kill or terminate instruction, so its depth test cannot run early.
        writesDepth:        bool                          // The shader writes `FragDepth`.
        usesSampleMask:     bool                          // The shader writes the `SampleMask` output.
        readsFragCoord:     bool                          // The shader reads `FragCoord`.
        readsFrontFacing:   bool                          // The shader reads `FrontFacing`.
        readsPointCoord:    bool                          // The shader reads `PointCoord`.
        readsPrimitiveId:   bool                          // The shader reads `PrimitiveId`.
        readsSampleId:      bool                          // The shader reads `SampleId` or `SamplePosition`, so it runs once per sample.
        readsLayer:         bool                          // The shader reads `Layer` or `ViewportIndex`.
        inputs:             Array!{InterfaceVariable}     // Inputs, sorted by location then component.
        outputs:            Array!{InterfaceVariable}     // Outputs, sorted by location then component.
        descriptors:        Array!{DescriptorBinding}     // Descriptors the entry point uses, in declaration order.
        meshTopology:       MeshTopology                  // Primitives a mesh entry point emits.
        maxVertices:        u32                           // Vertices a workgroup of a mesh entry point emits at most.
        maxPrimitives:      u32                           // Primitives a workgroup of a mesh entry point emits at most.
        writesPrimitiveId:  bool                          // The mesh shader writes `PrimitiveId`.
    }

    id:       u32
    function: u32     // Index of the entry function.
    leaves:   Array!{InterfaceLeaf}
    payload:  MeshPayload     // The payload of a task or mesh entry point.
}

// Describes a function of the decoded program.
struct FunctionInfo
{
    id:         u32
    entryPc:    u32
    returnType: u32
    params:     Array!{u32}     // Slots of the parameters.
    paramWords: Array!{u32}
}
