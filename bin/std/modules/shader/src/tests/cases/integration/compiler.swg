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

// Implicit GLSL omits bindings and locations: each stage numbers its blocks, samplers and
// varyings on its own, and a remap by name gives both stages the numbers of one pipeline.
#[Swag.TestTag("integration.shader.compiler")]
#test
{
    var compiler = expect Shader.Compiler.load()
    const Vertex = """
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

    var vertex   = expect compiler.compile({text: Vertex, stage: .Vertex, dialect: .Implicit})
    var fragment = expect compiler.compile({text: Fragment, stage: .Fragment, dialect: .Implicit})
    let bindings: [4] Shader.BindingAssignment = [{"Frame", 0, 0}, {"Material", 0, 1}, {"Draw", 0, 2}, {"colorMap", 0, 16}]
    let vertexStage = expect Shader.Reflection.parse(vertex.toSlice())
    var locations: Array!{Shader.LocationAssignment}
    for output in vertexStage.outputs
    {
        locations.add({output.name, output.location})
    }

    expect Shader.Remap{bindings: bindings, outputs: locations.toSlice()}.apply(vertex.toSlice())
    expect Shader.Remap{bindings: bindings, inputs: locations.toSlice()}.apply(fragment.toSlice())

    let vertexLayout   = expect Shader.Reflection.parse(vertex.toSlice())
    let fragmentLayout = expect Shader.Reflection.parse(fragment.toSlice())
    let layout = expect Shader.Layout.merge([vertexLayout, fragmentLayout])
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

    // The dialect is part of the cache key.
    let vulkanKey = Shader.Source{text: Vertex, stage: .Vertex}.key("")
    let implicitKey = Shader.Source{text: Vertex, stage: .Vertex, dialect: .Implicit}.key("")
    Swag.require(vulkanKey != implicitKey)
}
