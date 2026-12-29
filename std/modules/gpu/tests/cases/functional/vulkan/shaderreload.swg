#global private
#global #[Swag.StrictSafety]

using Core

const CommonText = "#global internal\nfunc shared() {}\n"

// Constructs the source that a pipeline receives from the shader store.
func tracedStage(trace: string)->String
{
    return String.join("//@swag trace 3\n//@file a.swg\n", CommonText, "\n//@file trace.swg\n", trace,
                       "\n//@file ", SwagGeneratedFilePrefix, "options.swg\nconst UsePages = true\n")
}

// A file is found by its text, whatever its name, then by the end of its name and the lines that did not change.
#test
{
    let files: [4] ShaderFile = [{"/x/shaders/trace.swg", "one\ntwo\nthree\n"},
                                 {"/y/shaders/reflections.trace.swg", "one\nfour\nfive\n"},
                                 {"/y/shaders/sample.swg", "six\n"},
                                 {"/y/shaders/retrace.swg", "one\nfour\nfive\nseven\n"}]
    Swag.require(shaderFileOf(files, "trace.swg", "one\ntwo\nthree\n") == 0)
    Swag.require(shaderFileOf(files, "trace.swg", "one\nfour\nfive\n") == 1)
    Swag.require(shaderFileOf(files, "other.swg", "six\n") == 2)
    Swag.require(shaderFileOf(files, "trace.swg", "one\nfour\nfive\nseven\neight\n") == 1)
    Swag.require(shaderFileOf(files, "trace.swg", "one\ntwo\neight\n") == 0)
    Swag.require(shaderFileOf(files, "scatter.sample.swg", "six\nseven\n") == 2)
    Swag.require(shaderFileOf(files, "trace.swg", "nine\n") == Swag.U32.Max)
    Swag.require(shaderFileOf(files, "test.swg", "one\ntwo\n") == Swag.U32.Max)
    let generated = String.join(SwagGeneratedFilePrefix, "trace.swg")
    Swag.require(shaderFileOf(files, generated.toString(), "one\ntwo\nthree\n") == Swag.U32.Max)
}

// The texts of a pipeline come from the folder, and only a changed file makes it wait.
#test
{
    let Traced = tracedStage("func trace() {}\n")
    const Other  = "//@swag shared\n//@file a.swg\n#global internal\nfunc shared() {}\n\n"
    var reload: VulkanShaderReload
    reload.files.add({"/x/shaders/a.swg", String.join(CommonText, "\n"), false})
    reload.files.add({"/x/shaders/long.trace.swg", "func trace() {}\n\n", false})
    reload.files.add({"/x/shaders/options.swg", "const UsePages = false\n", false})
    reload.track(2, {compute: Traced.toString(), name: "traced"})
    reload.track(3, {compute: Other, name: "other"})
    reload.track(4, {compute: "not a stage", name: "unknown"})
    Swag.require(not reload.hasWaiting and reload.embedded.count == 3)
    Swag.require(reload.pipelines[0].stages.isEmpty() and reload.pipelines[3].stages.isEmpty())
    Swag.require(reload.textOf(ref reload.pipelines[1].stages[0], fromFolder: true) == Traced.toString())

    reload.files[1].text    = "func trace() { shared(); }\n\n"
    reload.files[1].changed = true
    reload.takeChanges()
    Swag.require(reload.pipelines[1].waiting and not reload.pipelines[2].waiting)
    Swag.require(reload.textOf(ref reload.pipelines[1].stages[0], fromFolder: true) == tracedStage("func trace() { shared(); }\n"))
    Swag.require(reload.textOf(ref reload.pipelines[1].stages[0], fromFolder: false) == Traced.toString())

    // A pipeline created after the change waits at once, and a destroyed one never does.
    reload.track(5, {compute: Traced.toString(), name: "traced"})
    Swag.require(reload.hasWaiting and reload.pipelines[4].waiting)
    reload.forget(3)
    reload.files[0].changed = true
    reload.takeChanges()
    Swag.require(not reload.pipelines[2].waiting)
}

// A structure that the renderer fills is compared field by field, whatever moved around it.
#test
{
    const Before = "struct Push\n{\na: u32\nb: f32\n}\nfunc f() {}\nstruct Local\n{\nc: u32\n}\n"
    Swag.require(changedStructure(Before, "\n\nstruct Local\n{\nc: u32\n}\nstruct Push\n{\na: u32\nb: f32\n}\n") == "")
    Swag.require(changedStructure(Before, "struct Push\n{\nb: f32\na: u32\n}\n") == "Push")
    Swag.require(changedStructure(Before, "struct Push\n{\na: u32\n}\n") == "Push")
    Swag.require(changedStructure(Before, "struct Local\n{\nc: u32\nd: u32\n}\n") == "Local")
    Swag.require(changedStructure(Before, "struct Added\n{\nc: u32\n}\n") == "")
}

// Scalar types match regardless of their result ids. Only maintenance4 may drop output components.
#test
{
    const Float = [Vulkan.Shader.Spv.OpTypeFloat, 32_u32]
    const Wide  = [Vulkan.Shader.Spv.OpTypeVector, 4_u32, Vulkan.Shader.Spv.OpTypeFloat, 32_u32]
    const Pair  = [Vulkan.Shader.Spv.OpTypeVector, 2_u32, Vulkan.Shader.Spv.OpTypeFloat, 32_u32]
    const Ints  = [Vulkan.Shader.Spv.OpTypeVector, 4_u32, Vulkan.Shader.Spv.OpTypeInt, 32_u32, 0_u32]
    Swag.require(matchesVaryingType(Wide, Wide, maintenance4: false))
    Swag.require(not matchesVaryingType(Wide, Ints, maintenance4: true))
    Swag.require(not matchesVaryingType(Wide, Pair, maintenance4: false))
    Swag.require(matchesVaryingType(Wide, Pair, maintenance4: true))
    Swag.require(matchesVaryingType(Wide, Float, maintenance4: true))
    Swag.require(not matchesVaryingType(Pair, Wide, maintenance4: true))

    var missing: Vulkan.Shader.InterfaceVariable
    missing.location = 2
    missing.typeLayout.add(Float)
    requireError(try checkReloadedVaryings([], [missing], maintenance4: true),
                 Errors.BadParameterError, message: "the fragment stage reads varying location 2 without a vertex output")
}
