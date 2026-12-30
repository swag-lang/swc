#global internal

using Core

// Holds what the shaders of a text became.
struct ShaderReport
{
    shaders: Array!{SpirvShader}
    message: String     // First message of the compiler, or nothing
}

impl ShaderReport
{
    // Returns the number of instructions `op` in the first shader.
    mtd const count(op: SpvOp)->u32
    {
        var count = 0_u32
        var at    = 5_u64
        let words = ref .shaders[0].words
        while at < words.count
        {
            count += words[at] & 0xFFFF == cast(u32, op) ? 1_u32 : 0
            at    += words[at] >> 16
        }

        return count
    }

    // Returns how many results of the first shader have a decoration without arguments.
    mtd const countDecorated(decoration: SpvDecoration)->u32
    {
        var count = 0_u32
        let words = ref .shaders[0].words
        var at    = 5_u64
        while at < words.count
        {
            let isDecorate = words[at] & 0xFFFF == cast(u32, SpvOp.Decorate)
            count += isDecorate and words[at + 2] == cast(u32, decoration) ? 1_u32 : 0
            at    += words[at] >> 16
        }

        return count
    }

    // Returns the place of each instruction `op` in the first shader.
    mtd const placesOf(op: SpvOp)->Array!{u32}
    {
        var result: Array!{u32}
        var place = 0_u32
        var at    = 5_u64
        let words = ref .shaders[0].words
        while at < words.count
        {
            if words[at] & 0xFFFF == cast(u32, op)
            {
                result.add(place)
            }

            place += 1
            at    += words[at] >> 16
        }

        return result
    }

    // Returns the number of words of each instruction `op` in the first shader.
    mtd const lengthsOf(op: SpvOp)->Array!{u32}
    {
        var result: Array!{u32}
        var at    = 5_u64
        let words = ref .shaders[0].words
        while at < words.count
        {
            let length = words[at] >> 16
            if words[at] & 0xFFFF == cast(u32, op)
            {
                result.add(length)
            }

            at += length
        }

        return result
    }
}

// Compiles the shaders of a text, which must be right, and gives each module to `spirv-val` where it is installed.
func compileShaders(text: string)->ShaderReport
{
    let result = lowerShaderText(text)
    if result.message.count != 0
    {
        Swag.assert(false, result.message.toString())
    }

    for ref shader in result.shaders
    {
        if shader.failure.count != 0
        {
            Swag.assert(false, shader.failure.toString())
        }

        requireValidSpirv(shader)
    }

    return result
}

// Does the same for a text that can be wrong.
func lowerShaderText(text: string)->ShaderReport
{
    var result: ShaderReport
    var parsed  = ParsedSources.from([text])
    var program = lowerSources(parsed.sources.toSlice(), {arch: .SpirV})
    if program.errorCount != 0
    {
        result.message = parsed.units[0].diagnostics.items[0].message
        return result
    }

    optimizeModule(ref program.module, .Full)
    for i in program.module.device.shaders.count
    {
        result.shaders.add(compileShader(ref program.module, cast(u32, i)))
    }

    return result
}

// Compiles a program that must be right, and returns its `count` shaders, which are valid.
func lowerShaders(text: string, count: u64)->Array!{SpirvShader}
{
    let parsed  = ParsedSources.from([text])
    let program = lowerSources(parsed.sources.toSlice())
    Swag.require(program.errorCount == 0 and program.shaders.count == count, Format.toString("% shaders", program.shaders.count).toString())
    for ref shader in program.shaders
    {
        requireValidSpirv(shader)
    }

    return program.shaders
}

func requireValidSpirv(shader: *const SpirvShader)
{
    let configured = Env.variable("SWAG_SPIRV_VAL")
    let validator  = configured.count ? configured.toString() : "/usr/bin/spirv-val"
    if not File.exists(validator)
    {
        return
    }

    let root = Env.getSpecialDirectory(Env.SpecialDirectory.Temp)
    let file = Path.combine(root.toString(), Format.toString("swag_shader_%.spv", Guid64.random()).toString())
    discard expect File.writeAllBytes(file.toString(), Swag.makeSlice(cast(*const u8, shader.words.storage()), shader.words.count * 4))
    let process = expect Env.runProcess(validator, ["--target-env", "vulkan1.3", file.toString()])
    expect File.delete(file.toString())
    Swag.require(process.exitCode() == 0, shader.name.toString())
}
