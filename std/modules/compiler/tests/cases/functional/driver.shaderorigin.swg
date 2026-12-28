#global private

using Core

// The trace describes the source declaration or parallel statement even when the
// application obtains the record elsewhere. A module loaded as words has neither.
#test
{
    var work: DriverWorkspace
    work.add("effects/source.swg",
             """
             #[Swag.Shader.Compute(4)]
             func named()
             {
                 discard Swag.Shader.globalInvocationId()
             }
             func inspect(shader: *const Swag.ShaderCode, _: [..] u32, _: u32) fail
             {
                 Swag.require(shader.sourceFile == "effects/source.swg")
                 Swag.require(shader.sourceLine == 18 and shader.sourceColumn == 12)
             }
             #main
             {
                 let code = Swag.Shader.of(named)
                 Swag.require(code.sourceFile == "effects/source.swg")
                 Swag.require(code.sourceLine == 2 and code.sourceColumn == 6)
                 Swag.registerParallelKernelProvider(ref inspect)
                 var a: [5] u32
                 expect parallel for #gpu |ref a| i in 5
                 {
                     a[i] = cast(u32, i) ^ 1
                 }
                 let external = Swag.ShaderCode{name: "dynamic", words: code.words}
                 Swag.require(external.sourceFile == "" and external.sourceLine == 0 and external.sourceColumn == 0)
             }
             """)
    let actual = work.run("run -f effects/source.swg")
    Swag.require(Utf8.contains(actual, "exit 0"), actual.toString())
}
