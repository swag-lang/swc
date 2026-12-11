#global if #command == Swag.CompilerCommand.Test
#global private

using Core

// shaderc compiles a variant at run time; its reflection matches the source, the cache stores
// it under the compiler's identity, and diagnostics come back as a compile error.
#[Swag.TestTag("integration.shader.compiler")]
#test
{
    var compiler = expect Shader.Compiler.load()
    Swag.require(compiler.identity.count > 0)

    const Text = """
                 #version 450
                 layout(local_size_x = GROUP) in;
                 layout(set = 1, binding = 3) buffer Data { uint data[]; };
                 void main() { data[gl_GlobalInvocationID.x] = gl_GlobalInvocationID.x; }
                 """
    let defines: [1] Shader.Define = [{"GROUP", "32"}]
    let source = Shader.Source{text: Text, stage: .Compute, defines: defines}
    let words  = expect compiler.compile(source)
    let stage  = expect Shader.Reflection.parse(words.toSlice())
    Swag.require(stage.workgroupSize[0] == 32 and stage.bindings.count == 1)
    Swag.require(stage.bindings[0].set == 1 and stage.bindings[0].binding == 3 and stage.bindings[0].kind == .StorageBuffer)

    let directory = emptyTestDirectory("compiler")
    defer discard catch Directory.delete(directory, recurse: true)
    let cache  = expect Shader.Cache.open(directory)
    let stored = expect cache.load(source, ref compiler)
    Swag.require(stored.count == words.count)
    let entry = Path.combine(directory, Format.toString("%.spv", source.key(compiler.identity)))
    Swag.require(File.exists(entry))
    let reloaded = expect cache.load(source, ref compiler)
    Swag.require(reloaded.count == words.count and reloaded[words.count - 1] == words[words.count - 1])

    var failure: Swag.Error
    discard catch compiler.compile({text: "#version 450\nvoid main() { undeclared = 1; }\n", stage: .Compute, fileName: "broken.comp"}) into failure
    let error = failure.value()
    Swag.require(error != null)
}
