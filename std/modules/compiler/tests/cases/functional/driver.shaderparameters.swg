#global private

using Core

// The byte field and the gap before bias force an indexed read through a nested host layout.
private const Source = """
    struct Pair { flag: u8, bias: u32 }
    struct Large { count, target: u32, values: [33] Pair }
    struct Settings { mask: u32 }

    #[Swag.Shader.StrictFloat32, Swag.Shader.Compute(8)]
    func large(push: Large, #[Swag.Shader.Specialize] config: Settings)
    {
        let i = Swag.Shader.globalInvocationId().x
        if i < push.count
        {
            Swag.Shader.buffer!{u32}(0, 2, push.target)[i] = push.values[i].bias + cast(u32, push.values[i].flag) + config.mask
        }
    }
    """

#test
{
    var work: DriverWorkspace
    work.add("large.swg", String.join(Source, """

    struct Limit { target: u32, table: [31] u32 }
    #[Swag.Shader.Compute(4)]
    func limit(push: Limit)
    {
        Swag.Shader.buffer!{u32}(0, 2, push.target)[0] = push.table[30]
    }

    #main
    {
        let ordinary = Swag.Shader.of!{Limit}(limit)
        Swag.require(ordinary.constantSize == 128 and ordinary.parameterVariant == null)

        let code = Swag.Shader.of!{Large}(large)
        Swag.require(code.constantSize == #sizeof(Large) and code.constantSize == 272)
        Swag.require(code.hasResourceInfo and code.hasResourceTableInfo and code.resources[0].descriptorOffset == #offsetof(Large.target))
        let physical = unwrap code.parameterVariant
        Swag.require(physical.parameterVariant == null and physical.constantSize == 4)
        Swag.require(physical.name == code.name and physical.workgroup == code.workgroup)
        Swag.require(physical.constantLayout == 0 and code.constantLayout != 0)
        Swag.require(physical.specializationSize == code.specializationSize)
        Swag.require(physical.specializationLayout == code.specializationLayout)
        Swag.require(physical.sourceFile == code.sourceFile and physical.sourceLine == code.sourceLine)
        Swag.require(not physical.hasResourceInfo and not physical.hasResourceTableInfo and physical.resources.count == 1)
        let data = physical.resources[0]
        Swag.require(data.kind == .ReadBuffer and data.access == .Read and data.stride == 4)
        Swag.require(data.set == 0 and data.binding == 2 and data.descriptorOffset == 0)
        let external = Swag.ShaderCode{name: "raw", words: code.words, constantSize: 272}
        Swag.require(external.parameterVariant == null and not external.hasResourceTableInfo)
    }
    """).toString())
    let actual = work.run("run -f large.swg")
    Swag.require(Utf8.contains(actual, "exit 0"), actual.toString())
}

#test
{
    var parsed  = ParsedSources.from([Source])
    var program = lowerSources(parsed.sources.toSlice(), {arch: .SpirV})
    Swag.require(program.errorCount == 0)
    optimizeModule(ref program.module, .Full)
    let logical = compileShader(ref program.module, 0)
    Swag.require(logical.failure.isEmpty())
    requireValidSpirv(ref logical)
    let physical = compileParameterShader(ref program.module, 0, ref logical)
    Swag.require(physical.failure.isEmpty() and not physical.words.isEmpty())
    requireValidSpirv(ref physical)
    var report: ShaderReport
    report.shaders.add(physical)
    Swag.require(report.count(.ExecutionMode) == 4)
}
