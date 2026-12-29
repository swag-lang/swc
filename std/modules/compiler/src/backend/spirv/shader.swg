#global public

using Core

// Tells what a shader costs beside its instructions, for a person to look where one is slower than expected.
struct SpirvStatistics
{
    public instructions: u32     // Instructions of the module
    public wordAccesses: u32     // Accesses that see a buffer as words, since they do not follow the types of the source
    public splitVectors: u32     // Vectors that are read or written one lane at a time
    public exitFlags:    u32     // Variables that tell where an exit through several loops goes
}

// Access flags of a descriptor, with the values of Swag.Shader.Access.
#[Swag.EnumFlags]
enum SpirvAccess: u8
{
    Read   = 1
    Write  = 2
    Atomic = 4
}

// Mirrors Swag.Shader.ImageDimension, with zero reserved for unreflected views.
enum SpirvImageDimension: u8
{
    Unknown
    Image2D
    Image2DArray
    Image3D
}

// Mirrors Swag.Shader.Resource in a program compiled with this compiler.
struct SpirvResource
{
    public set:              u32
    public binding:          u32
    public descriptorOffset: u32                // Byte offset in the push constants, or NoValue for indirect indexing
    public stride:           u32                // Size of a buffer element
    public format:           u32                // IrImageFormat for a storage image
    public kind:             IrResourceKind
    public access:           SpirvAccess
    public dimension:        SpirvImageDimension
}

// Mirrors Swag.Shader.Varying in a program compiled with this compiler.
struct SpirvVarying
{
    public location:    u32
    public arrayLength: u32
    public width:       u8
    public lanes:       u8
    public kind:        u8
    public role:        IrFieldRole
}

// Holds one compiled entry point.
struct SpirvShader
{
    public name:               String              // Name of the function, and of the entry point
    public words:              Array!{u32}         // Module, or nothing when it failed
    public failure:            String              // What the shader has that a device cannot do, or nothing
    public position:           u32                 // Place of the failure in the source
    public constantSize:       u32                 // Size of its push constants, in bytes
    public specializationSize: u32                 // Size of its specialization, in bytes
    public structures:         Array!{u64}         // Structures that the program fills, as `Swag.ShaderCode` has them
    public constantLayout:     u64                 // Fingerprint of the push constant layout, or zero
    public specializationLayout: u64               // Fingerprint of the specialization layout, or zero
    public resources:          Array!{SpirvResource}    // Descriptors reached by the emitted code
    public hasResourceInfo:      bool   // Every descriptor index comes from the push constants.
    public hasResourceTableInfo: bool   // Every accessed table is listed, including indirect indices.
    public inputs:             Array!{SpirvVarying}     // Located inputs of the entry point
    public outputs:            Array!{SpirvVarying}     // Located outputs of the entry point
    public hasVaryingInfo:     bool                     // True for stages described by those lists
    public statistics:        SpirvStatistics         // What it costs
}

// Every Vulkan device supports at least this many push bytes.
internal const PortablePushBytes = 128_u32

// Compiles entry point `index` of [[Compiler.IrDevice.shaders]] to a module of SPIR-V 1.6 for Vulkan 1.3.
//
// `module` must be made for [[Compiler.CodeArch.SpirV]] and optimized, since a function that still calls another one is
// refused. The function can get more values, and stays the same otherwise.
func compileShader(module: *IrModule, index: u32)->SpirvShader
{
    var writer: SpirvWriter
    var result = writer.run(module, index)
    result.constantSize       = sizeOfMemory(module, index, .Constants)
    result.specializationSize = sizeOfMemory(module, index, .Specialization)
    let shader = ref module.device.shaders[index]
    result.constantLayout       = fingerprint(module, shader.layoutOf(.Constants))
    result.specializationLayout = fingerprint(module, shader.layoutOf(.Specialization))
    addStructures(ref result, module, index)
    if shader.stage == .Vertex or shader.stage == .Fragment
    {
        for parameter in shader.parameters
        {
            switch parameter.memory
            {
            case .Inputs:  addVaryings(ref result.inputs, module, deref parameter)
            case .Outputs: addVaryings(ref result.outputs, module, deref parameter)
            default:       break
            }
        }

        result.hasVaryingInfo = true
    }

    return result
}

// Builds a second compute entry with just the descriptor of its arguments in push
// memory. Explicit bindings can reserve this slot for another kind of resource.
internal func compileParameterShader(module: *IrModule, index: u32, logical: *const SpirvShader)->SpirvShader
{
    for resource in logical.resources where resource.set == 0 and resource.binding == 2
    {
        if resource.kind != .ReadBuffer and resource.kind != .Buffer and resource.kind != .CoherentBuffer
        {
            return {}
        }
    }

    var writer: SpirvWriter
    var physical = writer.run(module, index, parameterBuffer: true)
    if physical.failure.count != 0
    {
        return physical
    }

    physical.constantSize = 4
    physical.specializationSize = logical.specializationSize
    physical.specializationLayout = logical.specializationLayout

    // The logical resources are now indirect. Only the buffer holding the
    // arguments has a descriptor offset in the physical push block.
    physical.hasResourceInfo      = false
    physical.hasResourceTableInfo = false
    physical.resources.clear()
    physical.resources.add({set: 0, binding: 2, descriptorOffset: 0, stride: 4, kind: .ReadBuffer, access: .Read})
    return physical
}

// Records the interface locations from the same layout the writer uses for the stage variables.
private func addVaryings(result: *Array!{SpirvVarying}, module: *const IrModule, parameter: IrShaderParameter)
{
    let layout = module.device.layouts[parameter.layout]
    let fields = layout.kind == .Structure ? layout.count : 1
    for i in fields
    {
        let field = module.device.fields[parameter.first + i]
        if not hasLocation(field.role)
        {
            continue
        }

        let part   = layout.kind == .Structure ? module.device.layouts[module.device.members[layout.first + i].layout] : layout
        let scalar = part.kind == .Array ? module.device.layouts[part.element] : part
        result.add({location: field.location,
                    arrayLength: part.kind == .Array ? part.count : 0,
                    width: cast(u8, sizeOf(scalar.type) * 8),
                    lanes: scalar.kind == .Vector ? cast(u8, scalar.count) : 1,
                    kind: scalar.type == .F32 ? 0_u8 : 1_u8,
                    role: field.role})
    }
}

// Describes the structures that the program fills for an entry point: its constants, its specialization, and the elements
// of the buffers that its code reaches.
private func addStructures(result: *SpirvShader, module: *const IrModule, index: u32)
{
    let shader = ref module.device.shaders[index]
    for memory in [IrShaderMemory.Constants, .Specialization]
    {
        addStructure(result, module, shader.layoutOf(memory))
    }

    for ref inst in module.functions[shader.function].code where inst.op == .ResourceAddress
    {
        let resource = ref module.device.resources[inst.detail]
        if resource.kind == .Buffer or resource.kind == .ReadBuffer or resource.kind == .CoherentBuffer
        {
            addStructure(result, module, resource.layout)
        }
    }
}

private func addStructure(result: *SpirvShader, module: *const IrModule, layout: u32)
{
    if layout == NoValue or module.device.layouts[layout].kind != .Structure
    {
        return
    }

    let name  = Hash.xxHash64(cast([..] const u8, module.device.layouts[layout].name.toString()))
    let added = name & 0xFFFFFFFF_00000000 | hashOfLayout(module, layout) >> 32
    if Slice.findLinear(result.structures.toSlice(), added) == Swag.U64.Max
    {
        result.structures.add(added)
    }
}

// A root block is identified by its role. Changing a structure name does not change how it is packed.
private func fingerprint(module: *const IrModule, layout: u32)->u64
{
    if layout == NoValue
    {
        return 0
    }

    let hash = hashOfLayout(module, layout)
    return hash != 0 ? hash : 1
}

// Hashes the shapes and member names of a layout independently of its type and layout identifiers.
private func hashOfLayout(module: *const IrModule, layout: u32)->u64
{
    let shape  = ref module.device.layouts[layout]
    var result = mixHash(cast(u64, shape.kind), cast(u64, shape.type))
    result = mixHash(result, cast(u64, shape.size) << 32 | shape.stride)
    result = mixHash(result, shape.count)
    if shape.kind == .Structure
    {
        for i in shape.count
        {
            let member = ref module.device.members[shape.first + i]
            result = mixHash(result, Hash.xxHash64(cast([..] const u8, member.name.toString()), member.offset))
            result = mixHash(result, hashOfLayout(module, member.layout))
        }
    }
    else if shape.kind == .Array
    {
        result = mixHash(result, hashOfLayout(module, shape.element))
    }

    return result
}

// Returns the size of a memory of an entry point, in bytes, or zero when it has none.
private func sizeOfMemory(module: *const IrModule, index: u32, memory: IrShaderMemory)->u32
{
    let layout = module.device.shaders[index].layoutOf(memory)
    return layout == NoValue ? 0 : module.device.layouts[layout].size
}
