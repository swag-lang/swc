#global private

using Core

const CommonText = "#global internal\nfunc shared() {}\n"

// Returns the text of a stage with the files `a.swg` and `trace.swg`.
func tracedStage(trace: string)->String => swagStage("trace", [swagFile("a.swg", CommonText), swagFile("trace.swg", trace)], [3])

// A stage is cut into its first line and its files, and made again of them.
#test
{
    const Stage = #run kept(tracedStage("func trace() {}\n// A comment.\n"))
    let split = splitStage!{ShaderStageFile}(Stage)
    Swag.require(split.entry == "//@swag trace 3\n")
    Swag.require(split.files.count == 2)
    Swag.require(split.files[0].name == "a.swg" and split.files[0].text == String.join(CommonText, "\n"))
    Swag.require(split.files[1].name == "trace.swg" and split.files[1].text == "func trace() {}\n\n\n")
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
}

// The texts of a pipeline come from the folder, and only a changed file makes it wait.
#test
{
    const Traced = #run kept(tracedStage("func trace() {}\n"))
    const Other  = #run kept(swagStage("shared", [swagFile("a.swg", CommonText)]))
    var reload: VulkanShaderReload
    reload.files.add({"/x/shaders/a.swg", String.join(CommonText, "\n"), false})
    reload.files.add({"/x/shaders/long.trace.swg", "func trace() {}\n\n", false})
    reload.track(2, {compute: Traced, name: "traced"})
    reload.track(3, {compute: Other, name: "other"})
    reload.track(4, {compute: "not a stage", name: "unknown"})
    Swag.require(not reload.hasWaiting and reload.embedded.count == 2)
    Swag.require(reload.pipelines[0].stages.isEmpty() and reload.pipelines[3].stages.isEmpty())
    Swag.require(reload.textOf(ref reload.pipelines[1].stages[0], fromFolder: true) == Traced)

    reload.files[1].text    = "func trace() { shared(); }\n\n"
    reload.files[1].changed = true
    reload.takeChanges()
    Swag.require(reload.pipelines[1].waiting and not reload.pipelines[2].waiting)
    Swag.require(reload.textOf(ref reload.pipelines[1].stages[0], fromFolder: true) == tracedStage("func trace() { shared(); }\n"))
    Swag.require(reload.textOf(ref reload.pipelines[1].stages[0], fromFolder: false) == Traced)

    // A pipeline created after the change waits at once, and a destroyed one never does.
    reload.track(5, {compute: Traced, name: "traced"})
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
