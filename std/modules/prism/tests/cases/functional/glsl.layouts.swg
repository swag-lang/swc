#global private

using Core

// Returns the reflection of `text`.
func reflect(text: string, stage: Vulkan.Shader.Stage, dialect: Vulkan.Shader.Dialect = .Vulkan, optimization: Vulkan.Shader.OptimizationLevel = .None)->Vulkan.Shader.Reflection
{
    let words = expect compileGlsl(text, stage, optimization, dialect)
    return expect Vulkan.Shader.Reflection.parse(words.toSlice())
}

// Returns the byte offsets of the members of the only block of a module, in order.
func offsetsOf(words: [..] const u32)->Array!{u32}
{
    const OpMemberDecorate = 72_u32
    const DecorationOffset = 35_u32
    var result: #returntype
    var at = 5_u64
    while at < words.count
    {
        if (words[at] & 0xFFFF) == OpMemberDecorate and words[at + 3] == DecorationOffset
        {
            Swag.require(words[at + 2] == result.count)
            result.add(words[at + 4])
        }

        at += words[at] >> 16
    }

    return result
}

// The std140, std430 and scalar layouts place the members of a block as the specification does.
#test
{
    const Text = """
                 #version 450
                 #extension GL_EXT_scalar_block_layout : require
                 layout(local_size_x = 1) in;
                 layout(%) % Block
                 {
                     float a; vec3 b; float c; vec2 d; mat3 e; float f[3]; mat2x3 g; vec4 h; uint i;
                 };
                 shared float used;
                 void main() { used = a; }
                 """

    func requireOffsets(rules, storage: string, expected: [..] const u32)
    {
        let words = expect compileGlsl(Format.toString(Text, rules, storage))
        SoftGpu.requireWords(offsetsOf(words.toSlice()).toSlice(), expected)
    }

    requireOffsets("std140, set = 0, binding = 0", "uniform", [0, 16, 28, 32, 48, 96, 144, 176, 192])
    requireOffsets("std430, set = 0, binding = 0", "buffer", [0, 16, 28, 32, 48, 96, 112, 144, 160])
    requireOffsets("scalar, set = 0, binding = 0", "buffer", [0, 4, 16, 20, 28, 64, 76, 100, 116])
}

// A member goes where its `offset` or its `align` puts it, and the next one follows.
#test
{
    let words = expect compileGlsl("""
                                   #version 450
                                   layout(local_size_x = 1) in;
                                   layout(set = 0, binding = 0) buffer Block
                                   {
                                       layout(offset = 32) vec2 x;
                                       layout(align = 64) float y;
                                       float z;
                                   };
                                   void main() { z = y; }
                                   """)
    SoftGpu.requireWords(offsetsOf(words.toSlice()).toSlice(), [32, 64, 68])
}

// Every kind of resource is reflected with its set, binding, array size and dimension, whatever
// the optimization.
#test
{
    const Text = """
                 #version 450
                 layout(set = 0, binding = 0) uniform Frame { vec4 color; };
                 layout(set = 0, binding = 1) readonly buffer Data { uint data[]; };
                 layout(set = 1, binding = 0) uniform sampler2D combined[4];
                 layout(set = 1, binding = 1) uniform textureCube cube;
                 layout(set = 1, binding = 2) uniform sampler alone;
                 layout(set = 1, binding = 3, rgba8) uniform writeonly image3D volume;
                 layout(set = 2, binding = 5) uniform samplerBuffer texels;
                 layout(push_constant) uniform Push { layout(offset = 16) vec4 tint; uint index; };
                 layout(location = 2) in vec2 uv;
                 layout(location = 1) out vec4 result;
                 void main()
                 {
                     imageStore(volume, ivec3(0), color);
                     result = tint + float(data[index]) + texture(combined[2], uv) + texture(samplerCube(cube, alone), vec3(uv, 1.0)) + texelFetch(texels, 3);
                 }
                 """
    let kinds:  [7] Vulkan.Shader.ResourceKind      = [.UniformBuffer, .StorageBuffer, .CombinedImageSampler, .SampledImage, .Sampler, .StorageImage, .UniformTexelBuffer]
    let levels: [2] Vulkan.Shader.OptimizationLevel = [.None, .Performance]
    for level in levels
    {
        let stage = reflect(Text, .Fragment, optimization: level)
        Swag.require(stage.stage == .Fragment and stage.entryPoint == "main")
        Swag.require(stage.bindings.count == kinds.count)
        for binding, index in stage.bindings
        {
            Swag.require(binding.kind == kinds[index] and binding.count == (index == 2 ? 4 : 1))
        }

        Swag.require(stage.bindings[3].dimension == .Cube and stage.bindings[5].dimension == .Image3D)
        Swag.require(stage.bindings[6].set == 2 and
                     stage.bindings[6].binding == 5 and
                     stage.bindings[6].dimension == .Buffer)
        Swag.require(stage.pushConstants.offset == 16 and stage.pushConstants.size == 20)
        Swag.require(stage.inputs.count == 1 and stage.inputs[0].location == 2)
        Swag.require(stage.outputs.count == 1 and stage.outputs[0].location == 1)
    }
}

// The implicit dialect numbers what the source leaves out and keeps every name. A matrix takes a
// location for each column.
#test
{
    const Text = """
                 #version 450
                 uniform Draw { mat4 model; };
                 uniform sampler2D colorMap;
                 in mat3 frame;
                 in vec3 position;
                 out vec3 normal;
                 out vec2 uv;
                 void main() { normal = frame[2]; uv = texture(colorMap, position.xy).xy; gl_Position = model * vec4(position, 1.0); }
                 """
    let stage = reflect(Text, .Vertex, .Implicit)
    Swag.require(stage.bindings.count == 2 and stage.inputs.count == 2 and stage.outputs.count == 2)
    Swag.require(stage.bindings[0].name == "Draw" and stage.bindings[1].name == "colorMap")
    Swag.require(stage.bindings[0].binding != stage.bindings[1].binding)
    Swag.require(stage.inputs[0].name == "frame" and stage.inputs[0].location == 0)
    Swag.require(stage.inputs[1].name == "position" and stage.inputs[1].location == 3)
    Swag.require(stage.outputs[0].name == "normal" and stage.outputs[1].name == "uv")
}

// `#pragma STDGL invariant(all)` marks the outputs declared after it, each member of a block, and
// the built-in ones.
#test
{
    const OpDecorate          = 71_u32
    const OpMemberDecorate    = 72_u32
    const DecorationInvariant = 18_u32

    func requireInvariant(text: string, outputs, members: u32)
    {
        let words = expect compileGlsl(text, .Vertex)
        var outputCount, memberCount: u32
        var at    = 5_u64
        while at < words.count
        {
            switch words[at] & 0xFFFF
            {
            case OpDecorate where words[at + 2] == DecorationInvariant:       outputCount += 1
            case OpMemberDecorate where words[at + 3] == DecorationInvariant: memberCount += 1
            }

            at += words[at] >> 16
        }

        Swag.require(outputCount == outputs, Format.toString("% outputs", outputCount))
        Swag.require(memberCount >= members, Format.toString("% members", memberCount))
    }

    requireInvariant("""
                     #version 450
                     layout(location = 0) in vec4 i;
                     layout(location = 0) out vec4 before;
                     #pragma STDGL invariant ( all )
                     layout(location = 1) out vec4 after;
                     void main() { before = i; after = i; gl_Position = i; }
                     """,
                     1,
                     1)
    requireInvariant("""
                     #version 450
                     #pragma STDGL invariant(all)
                     layout(location = 0) out Varyings { vec4 a; vec4 b; } varyings;
                     void main() { varyings.a = vec4(1); varyings.b = vec4(2); gl_Position = vec4(1); }
                     """,
                     0,
                     3)
    requireInvariant("#version 450\nlayout(location = 0) out vec4 o;\nvoid main() { o = vec4(1); }\n", 0, 0)
    Swag.require(Utf8.contains(glslFailure("#version 450\n#pragma STDGL invariant(some)\nvoid main() {}\n").toString(), "test.glsl:2: error: '#pragma STDGL'"))
}
