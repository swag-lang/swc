#global public

using Core

// Tells what a shader costs beside its instructions, for a person to look where one is slower than expected.
struct SpirvStatistics
{
    public instructions: u32     // Instructions of the module
    public wordAccesses: u32     // Accesses that see a buffer as words, since they do not follow the types of the source
    public splitVectors: u32     // Vectors that are read or written one lane at a time
    public earlyExits:   u32     // Scopes that are left early
    public exitFlags:    u32     // Variables that tell where an exit through several loops goes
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
    public statistics:         SpirvStatistics     // What it costs
}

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
    return result
}

// Returns the size of a memory of an entry point, in bytes, or zero when it has none.
private func sizeOfMemory(module: *const IrModule, index: u32, memory: IrShaderMemory)->u32
{
    let layout = module.device.shaders[index].layoutOf(memory)
    return layout == NoValue ? 0 : module.device.layouts[layout].size
}
