#global if #command == Swag.CompilerCommand.Test
#global private

using Core

// The GLSL source for Vulkan a pass compiles is its file with the Prism headers expanded, as
// `tools/prism-shaders.py` compiles it: nothing is left to include, the tables of bindless.glsl and
// the lights are in place, and the stage keeps its version first.
#test
{
    let includes = glslIncludes()
    let fragment = expect File.readAllText(testFixturePath("bindless.frag"))
    let expanded = expect expandGlslIncludes(fragment, includes)
    Swag.require(Utf8.startsWith(expanded, "#version 460\n"))
    for line in Tokenize.splitLines(expanded)
    {
        let trimmed = Latin1.trim(line)
        Swag.require(not Utf8.startsWith(trimmed, "#include") and not Utf8.startsWith(trimmed, "#extension GL_GOOGLE_include_directive"))
    }

    Swag.require(expanded.contains("uniform texture2D      prismTextures2D[];"))
    Swag.require(expanded.contains("#define PRISM_LIGHT_DATA_INDEX push.lights") and expanded.contains("PunctualLight lightRecord(uint index)"))
    Swag.require(expanded.contains("uniform Frame") and expanded.contains("void main()"))

    var error: Swag.Error
    discard catch expandGlslIncludes("#version 460\n#include \"missing.glsl\"\n", includes) into error
    Swag.require(Errors.message(error.value()) == "a GLSL source includes 'missing.glsl', which is not a Prism header")
}
