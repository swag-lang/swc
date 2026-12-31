#global #[Swag.StrictSafety]
#global private

using Core

struct ShaderStageFile
{
    public name: string
    public text: string
}

const CommonText = "#global internal\nfunc shared() {}\n"

// Returns the text of a stage with the files `a.swg` and `trace.swg`.
func tracedStage(trace: string)->String => swagStage("trace", [swagFile("a.swg", CommonText), swagFile("trace.swg", trace)], [3])

// A stage is cut into its first line and its files, and made again of them.
#test
{
    const Stage = #run kept(tracedStage("func trace() {}\n// A comment.\n"))
    let split = Gpu.splitStage!{ShaderStageFile}(Stage)
    Swag.require(split.entry == "//@swag trace 3\n")
    Swag.require(split.files.count == 2)
    Swag.require(split.files[0].name == "a.swg" and split.files[0].text == String.join(CommonText, "\n"))
    Swag.require(split.files[1].name == "trace.swg" and split.files[1].text == "func trace() {}\n\n\n")
}
