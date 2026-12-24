#global private

using Core

// Requires that the shader `text` is refused at `line`, counted from one, with a message that
// contains `subject`.
func requireRefused(line: u32, subject, text: string, stage: Vulkan.Shader.Stage = .Fragment, loc: Swag.SourceCodeLocation = #callerlocation)
{
    let message = glslFailure(text, stage, loc)
    let place   = Format.toString("test.glsl:%: error: ", line)
    Swag.require(Utf8.contains(message.toString(), place.toString()) and Utf8.contains(message.toString(), subject), Format.toString("got '%'", message), loc)
}

// Syntax errors name the token found; the first error of the source is the one reported.
#test
{
    requireRefused(4, "unexpected", "#version 450\nvoid main()\n{\n    int x = 1 int y = 2;\n}\n")
    requireRefused(3, "undeclared", "#version 450\nvoid main() {\n    missing = 1;\n    also = 2;\n}\n")
    requireRefused(2, "class", "#version 450\nint class = 1;\nvoid main() {}\n")
}

// Semantic errors name the symbol or the types at fault.
#test
{
    requireRefused(2, "vec3", "#version 450\nvoid main() { vec3 v = vec4(1.0); }\n")
    requireRefused(2, "redefinition", "#version 450\nvoid main() { int x; float x; }\n")
    requireRefused(2, "l-value", "#version 450\nvoid main() { const int x = 1; x = 2; }\n")
    requireRefused(3, "'shade'", "#version 450\nfloat shade(float x) { return x; }\nvoid main() { shade(vec2(1.0)); }\n")
    requireRefused(2, "'max'", "#version 450\nvoid main() { max(1.0, vec2(1.0), 2.0); }\n")
    requireRefused(2, "break", "#version 450\nvoid main() { break; }\n")
    requireRefused(2, "swizzle", "#version 450\nvoid main() { vec2 v; v.z = 1.0; }\n")
    requireRefused(3, "duplicate", "#version 450\nvoid main() { switch (1) { case 1: break;\ncase 1: break; } }\n")
    requireRefused(2, "binding", "#version 450\nuniform sampler2D picture;\nvoid main() {}\n")
    requireRefused(2, "location", "#version 450\nin vec2 uv;\nvoid main() {}\n")
}

// A stage refuses what only another stage offers.
#test
{
    requireRefused(2, "gl_FragCoord", "#version 450\nvoid main() { gl_Position = gl_FragCoord; }\n", stage: .Vertex)
    requireRefused(2, "discard", "#version 450\nvoid main() { discard; }\n", stage: .Compute)
    requireRefused(2, "gl_GlobalInvocationID", "#version 450\nvoid main() { uint x = gl_GlobalInvocationID.x; }\n")
    Swag.require(Utf8.contains(glslFailure("#version 450\nvoid helper() {}\n").toString(), "entry point"))
}

// `#line` moves the place a diagnostic names, and the tokens of a macro stand where it is called.
#test
{
    requireRefused(40, "missing", "#version 450\n#line 40\nvoid main() { missing = 1; }\n")
    requireRefused(4, "missing", "#version 450\n#define USE(x) x = 1\nvoid main() {\nUSE(missing); }\n")
}

// A mesh shader may list a member of a built-in block that no extension it asks for brings. Only
// a use of that member is an error.
#test
{
    const Text = """
                 #version 460
                 #extension GL_EXT_mesh_shader : require
                 layout(local_size_x = 1) in;
                 layout(triangles, max_vertices = 3, max_primitives = 1) out;
                 perprimitiveEXT out gl_MeshPerPrimitiveEXT
                 {
                     int gl_PrimitiveID;
                     int gl_PrimitiveShadingRateEXT;
                 } gl_MeshPrimitivesEXT[];
                 void main()
                 {
                     SetMeshOutputsEXT(3, 1);
                     gl_MeshPrimitivesEXT[0].%
                 }

                 """
    discard expect compileGlsl(Format.toString(Text, "gl_PrimitiveID = 1;"), .Mesh)
    requireRefused(14, "gl_PrimitiveShadingRateEXT", Format.toString(Text, "gl_PrimitiveShadingRateEXT = 1;"), stage: .Mesh)
}
