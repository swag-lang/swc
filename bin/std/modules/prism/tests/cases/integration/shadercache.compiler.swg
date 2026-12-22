#global private

using Core

// A rejected visibility pixel has no material index. With SPIR-V 1.6 discard can leave a
// helper running, so the reject block must exit before the shader reads the material table.
#[Swag.TestTag("integration.shader.compiler")]
#test
{
    let cpu = expect openCpuTestDevice()
    defer closeCpuTestDevice(cpu)
    var renderer = expect Renderer.create(cpu, {quality: .Reference, cook: {enabled: false}})
    let key      = ShaderKey.forPass(1, .VisibilityResolve, false, false)
    let shaders  = renderer.forwardShaders(key)
    let prelude  = Format.toString("#version 450\n%\n", VulkanPrelude)
    let text     = vulkanSource(shaders.fragment, prelude)
    var compiler = expect Vulkan.Shader.Compiler.load()
    let words    = expect compiler.compile({text: text, stage: .Fragment, compileOptions: {optimization: .None}})

    // Inspect the structured control flow before optimization merges the return blocks.
    // Older compilers end the invocation instead of demoting it, which leaves no helper running.
    const OpDemoteToHelperInvocation = 5380_u32
    const OpTerminateInvocation      = 4416_u32
    const OpKill                     = 252_u32
    const OpReturn                   = 253_u32
    var offset   = 5_u64
    var rejected = false
    while offset < words.count
    {
        let header = words[offset]
        offset += header >> 16
        switch header & 0xFFFF
        {
        case OpDemoteToHelperInvocation:
            Swag.require(words[offset] & 0xFFFF == OpReturn)
            rejected = true

        case OpKill, OpTerminateInvocation:
            rejected = true
        }
    }

    Swag.require(rejected)
}

#[Swag.TestTag("integration.shader.compiler")]
#test
{
    const Fragment = """
                     layout(location = 0) out vec4 color;
                     void main()
                     {
                         uvec2 entry = uvec2(gl_FragCoord.xy);
                         color = textureGrad(prismTexture2D(none, entry.x, entry.y), gl_FragCoord.xy, vec2(0.01), vec2(0.02));
                     }
                     """
    let text     = Format.toString("#version 450\n%\n%", VulkanPrelude, Fragment)
    var compiler = expect Vulkan.Shader.Compiler.load()
    let words    = expect compiler.compile({text: text, stage: .Fragment})

    // The sample consumes the combined image and sampler. Marking only the descriptor loads
    // does not allow the hardware to shade lanes that resolve different materials together.
    const OpDecorate = 71_u32
    const OpImageSampleExplicitLod = 88_u32
    const DecorationNonUniform     = 5300_u32
    var decorated: Array!{u32}
    var sampledImage = 0_u32
    var offset       = 5_u64
    while offset < words.count
    {
        let header = words[offset]
        switch header & 0xFFFF
        {
        case OpDecorate where words[offset + 2] == DecorationNonUniform: decorated.add(words[offset + 1])
        case OpImageSampleExplicitLod: sampledImage = words[offset + 3]
        }

        offset += header >> 16
    }

    Swag.require(sampledImage != 0 and Slice.contains(decorated.toSlice(), sampledImage))
}

// shaderc compiles a variant at run time; its reflection matches the source, the cache cooks it
// once under the compiler's identity and finds it after, and diagnostics come back as a compile
// error.
#[Swag.TestTag("integration.shader.compiler")]
#test
{
    var compiler = expect Vulkan.Shader.Compiler.load()
    Swag.require(compiler.identity.count > 0)

    const Text = """
                 #version 450
                 layout(local_size_x = GROUP) in;
                 layout(set = 1, binding = 3) buffer Data { uint data[]; };
                 void main() { data[gl_GlobalInvocationID.x] = gl_GlobalInvocationID.x; }
                 """
    let defines: [1] Vulkan.Shader.Define = [{"GROUP", "32"}]
    let source = Vulkan.Shader.Source{text: Text, stage: .Compute, defines: defines}
    let words  = expect compiler.compile(source)
    let stage  = expect Vulkan.Shader.Reflection.parse(words.toSlice())
    Swag.require(stage.workgroupSize[0] == 32 and stage.bindings.count == 1)
    Swag.require(stage.bindings[0].set == 1 and
                 stage.bindings[0].binding == 3 and
                 stage.bindings[0].kind == .StorageBuffer)

    let directory = emptyTestDirectory("compiler")
    defer discard catch Directory.delete(directory, recurse: true)
    let tiers: [1] Cook.Tier = [{path: directory}]
    var cache: ShaderCache
    cache.open({cook: {tiers: tiers}, compiler: ref compiler})
    Swag.require(cache.canCompile() and cache.toolchain() == compiler.identity)
    Swag.require(cache.find(source).origin == .Missing)
    let stored = expect cache.load(source)
    Swag.require(stored.count == words.count)
    let reloaded = cache.find(source)
    Swag.require(reloaded.origin == .Found and
                 reloaded.words.count == words.count and
                 reloaded.words[words.count - 1] == words[words.count - 1])
    Swag.require(cache.stats().compiled == 1)

    // Another definition or another order of the same definitions.
    let other: [1] Vulkan.Shader.Define = [{"GROUP", "64"}]
    Swag.require(cache.find({text: Text, stage: .Compute, defines: other}).origin == .Missing)
    var crlf: String = Text
    crlf.replace("\n", "\r\n")
    Swag.require(cache.find({text: crlf, stage: .Compute, defines: defines}).origin == .Found)

    var failure: Swag.Error
    discard catch compiler.compile({text: "#version 450\nvoid main() { undeclared = 1; }\n", stage: .Compute, fileName: "broken.comp"}) into failure
    let error = failure.value()
    Swag.require(error != null)
}

// Implicit GLSL omits bindings and locations: each stage numbers its blocks, samplers and
// varyings on its own, and a remap by name gives both stages the numbers of one pipeline.
#[Swag.TestTag("integration.shader.compiler")]
#test
{
    var compiler = expect Vulkan.Shader.Compiler.load()
    const Vertex   = """
                   #version 450
                   layout(std140) uniform Draw { mat4 model; };
                   layout(std140) uniform Frame { mat4 viewProjection; };
                   out vec2 uv;
                   out vec3 normal;
                   void main()
                   {
                       uv          = vec2(gl_VertexIndex & 1, gl_VertexIndex >> 1);
                       normal      = vec3(0.0, 0.0, 1.0);
                       gl_Position = viewProjection * model * vec4(uv, 0.0, 1.0);
                   }
                   """
    const Fragment = """
                     #version 450
                     layout(std140) uniform Frame { mat4 viewProjection; };
                     layout(std140) uniform Material { vec4 color; };
                     uniform sampler2D colorMap;
                     in vec3 normal;
                     in vec2 uv;
                     out vec4 fragment;
                     void main() { fragment = color * texture(colorMap, uv) * viewProjection[0] * normal.z; }
                     """

    var vertex      = expect compiler.compile({text: Vertex, stage: .Vertex, dialect: .Implicit})
    var fragment    = expect compiler.compile({text: Fragment, stage: .Fragment, dialect: .Implicit})
    let bindings:  [4] Vulkan.Shader.BindingAssignment = [{"Frame", 0, 0}, {"Material", 0, 1}, {"Draw", 0, 2}, {"colorMap", 0, 16}]
    let vertexStage = expect Vulkan.Shader.Reflection.parse(vertex.toSlice())
    var locations: Array!{Vulkan.Shader.LocationAssignment}
    for output in vertexStage.outputs
    {
        locations.add({output.name, output.location})
    }

    expect Vulkan.Shader.Remap{bindings: bindings, outputs: locations.toSlice()}.apply(vertex.toSlice())
    expect Vulkan.Shader.Remap{bindings: bindings, inputs: locations.toSlice()}.apply(fragment.toSlice())

    let vertexLayout   = expect Vulkan.Shader.Reflection.parse(vertex.toSlice())
    let fragmentLayout = expect Vulkan.Shader.Reflection.parse(fragment.toSlice())
    let layout         = expect Vulkan.Shader.Layout.merge([vertexLayout, fragmentLayout])
    Swag.require(layout.setCount == 1 and layout.bindings.count == 4)
    Swag.require(layout.bindings[0].name == "Frame" and layout.bindings[0].stages == (.Vertex | .Fragment))
    Swag.require(layout.bindings[1].name == "Material" and layout.bindings[2].name == "Draw")
    Swag.require(layout.bindings[3].binding == 16 and layout.bindings[3].kind == .CombinedImageSampler)
    Swag.require(layout.bindings[3].dimension == .Image2D and layout.bindings[0].dimension == .None)
    for input in fragmentLayout.inputs
    {
        for output in vertexLayout.outputs where output.name == input.name
        {
            Swag.require(output.location == input.location)
        }
    }

    // The dialect and the device features are part of the key.
    let directory = emptyTestDirectory("dialect")
    defer discard catch Directory.delete(directory, recurse: true)
    let tiers: [1] Cook.Tier = [{path: directory}]
    var cache: ShaderCache
    cache.open({cook: {tiers: tiers}})
    discard expect cache.load({text: Vertex, stage: .Vertex, dialect: .Implicit})
    Swag.require(cache.find({text: Vertex, stage: .Vertex, dialect: .Implicit}).origin == .Found)
    Swag.require(cache.find({text: Vertex, stage: .Vertex}).origin == .Missing)
    Swag.require(cache.find({text: Vertex, stage: .Vertex, dialect: .Implicit, features: "rayQuery"}).origin == .Missing)
}

// Writes `text` to `name` in `directory`.
func writeShaderFile(directory: string, name: string, text: string)
{
    discard expect File.writeAllText(Path.combine(directory, name), text)
}

// Loads each of `sources` through `cache` and returns how many shaders it compiled.
func loadAll(cache: *ShaderCache, sources: [..] const Vulkan.Shader.Source)->u64
{
    let before = cache.stats().compiled
    for source in sources
    {
        let words = expect cache.load(deref source)
        Swag.require(words.count > 5 and words[0] == Vulkan.Shader.SpirvMagic)
    }

    return cache.stats().compiled - before
}

// Included files are discovered dependencies: three shaders share a nested include, cooked once
// each; a warm cache compiles nothing; a changed include cooks again exactly the shaders above
// it, those the reverse index of the manifests names.
#[Swag.TestTag("integration.shader.compiler")]
#test
{
    let directory = emptyTestDirectory("includes")
    defer discard catch Directory.delete(directory, recurse: true)
    let headers = Path.combine(directory, "headers")
    expect Directory.create(headers, recurse: true)
    writeShaderFile(headers, "common.glsl", "#ifndef COMMON\n#define COMMON\nfloat baseValue() { return 1.0; }\n#endif\n")
    writeShaderFile(headers, "lighting.glsl", "#include \"common.glsl\"\nfloat lighting() { return baseValue() * 2.0; }\n")
    writeShaderFile(headers, "other.glsl", "float other() { return 3.0; }\n")

    const Main = "\nlayout(local_size_x = 1) in;\nlayout(set = 0, binding = 0) buffer Data { float data[]; };\nvoid main() { data[0] = %; }\n"
    let textA = Format.toString("#version 450\n#include \"lighting.glsl\"%", Format.toString(Main, "lighting()"))
    let textB = Format.toString("#version 450\n#include \"common.glsl\"%", Format.toString(Main, "baseValue()"))
    let textC = Format.toString("#version 450\n#include \"other.glsl\"%", Format.toString(Main, "other()"))
    let sources: [3] Vulkan.Shader.Source = [{text: textA, stage: .Compute, fileName: "a"},
                                             {text: textB, stage: .Compute, fileName: "b"},
                                             {text: textC, stage: .Compute, fileName: "c"}]
    let roots: [1] string    = [headers]
    let local = Path.combine(directory, "cache")
    let tiers: [1] Cook.Tier = [{path: local}]

    scope
    {
        var cold: ShaderCache
        cold.open({cook: {tiers: tiers, racyWindow: 0}, includeDirectories: roots})
        Swag.require(loadAll(ref cold, sources) == 3 and cold.stats().includes == 3)
    }

    // Warm: every shader found, from the manifests, without reading a source or compiling.
    var cache: ShaderCache
    cache.open({cook: {tiers: tiers, racyWindow: 0}, includeDirectories: roots})
    for source in sources
    {
        Swag.require(cache.find(deref source).origin == .Found)
    }

    Swag.require(loadAll(ref cache, sources) == 0 and cache.stats().includes == 0)

    // What a change of each file affects, from the manifests alone.
    let reverse = Cook.ReverseIndex.build(cache.cookCache().manifests().toSlice())
    let common  = reverse.affectedBy(Path.combine(headers, "common.glsl"))
    var shaders = 0
    for name in common where Utf8.startsWith(deref name, "shader:")
    {
        shaders += 1
        Swag.require(Utf8.startsWith(deref name, "shader:a:") or Utf8.startsWith(deref name, "shader:b:"))
    }

    Swag.require(shaders == 2 and common.count == 4)

    writeShaderFile(headers, "lighting.glsl", "#include \"common.glsl\"\nfloat lighting() { return baseValue() * 4.0; }\n")
    Swag.require(cache.find(sources[0]).origin == .Missing and cache.find(sources[1]).origin == .Found)
    Swag.require(loadAll(ref cache, sources) == 1 and cache.stats().includes == 1)

    writeShaderFile(headers, "common.glsl", "#ifndef COMMON\n#define COMMON\nfloat baseValue() { return 0.5; }\n#endif\n")
    Swag.require(loadAll(ref cache, sources) == 2 and cache.stats().includes == 3)
    Swag.require(loadAll(ref cache, sources) == 0)

    // A missing include fails the shader with the name it looked for.
    var failure: Swag.Error
    discard catch cache.load({text: "#version 450\n#include \"absent.glsl\"\nvoid main() {}\n", stage: .Compute}) into failure
    Swag.require(failure.value() != null and Utf8.contains(Errors.message(failure.value()), "absent.glsl"))
}

// One machine publishes to a shared tier; a second one with an empty local tier finds the
// shader there and compiles nothing; a third one without any compiler finds it through the
// compiler its baked set lists.
#[Swag.TestTag("integration.shader.compiler")]
#test
{
    let directory = emptyTestDirectory("shared")
    defer discard catch Directory.delete(directory, recurse: true)
    let shared = Path.combine(directory, "shared")
    let source = Vulkan.Shader.Source{text: "#version 450\nlayout(local_size_x = 8) in;\nvoid main() {}\n", stage: .Compute}

    var toolchain: String
    scope
    {
        let local = Path.combine(directory, "first")
        let tiers: [2] Cook.Tier = [{path: local}, {path: shared, shared: true}]
        var first: ShaderCache
        first.open({cook: {tiers: tiers}})
        discard expect first.load(source)
        Swag.require(first.stats().compiled == 1)
        toolchain = first.toolchain()
    }

    scope
    {
        let local = Path.combine(directory, "second")
        let tiers:  [2] Cook.Tier = [{path: local}, {path: shared, shared: true}]
        var second: ShaderCache
        second.open({cook: {tiers: tiers}})
        Swag.require(second.find(source).origin == .Found)
        Swag.require(second.stats().compiled == 0 and second.stats().cook.sharedHits == 1)
    }

    let baked = Path.combine(directory, "baked")
    expect Directory.create(baked, recurse: true)
    writeShaderFile(baked, ShaderToolchainFileName, Format.toString("%\n", toolchain))
    let local = Path.combine(directory, "third")
    let tiers: [3] Cook.Tier = [{path: local}, {path: baked, access: .Read}, {path: shared, shared: true}]
    var third: ShaderCache
    third.open({cook: {tiers: tiers}, compile: false})
    Swag.require(not third.canCompile() and third.toolchain() == toolchain)
    let words = expect third.load(source)
    Swag.require(words[0] == Vulkan.Shader.SpirvMagic and third.stats().compiled == 0)
}
