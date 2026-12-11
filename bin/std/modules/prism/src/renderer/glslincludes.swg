#global internal

using Core

// A header a GLSL source for Vulkan names with `#include "name"`.
struct GlslInclude
{
    name: string     // Name the source writes between the quotes.
    text: string     // Text of the header.
}

// The headers of the GLSL sources for Vulkan: the bindless tables, the forward prelude and the
// punctual lights, which `tools/prism-shaders.py` finds in the same directories.
const BindlessGlsl = #include("shaders/bindless.glsl")
const PreludeGlsl  = #include("shaders/prelude.glsl")
const LightsGlsl   = #include("../lighting/shaders/lights.glsl")

// Returns the headers every GLSL source for Vulkan of Prism may include.
func glslIncludes()->[3] GlslInclude
{
    return [{"bindless.glsl", cast(string, BindlessGlsl)},
            {"prelude.glsl", cast(string, PreludeGlsl)},
            {"lights.glsl", cast(string, LightsGlsl)}]
}

// Returns `source` with each `#include "name"` line replaced by the text of the header of that
// name, recursively, and the line that enables `GL_GOOGLE_include_directive` dropped.
//
// This is the text a pass gives to [[Prism.ShaderSources.glslVulkanCompute]] and its siblings:
// the same text `tools/prism-shaders.py` compiles from the files, whose includes `glslangValidator`
// expands, so what that tool checks is what the device compiles. Fails when a source includes a
// header `includes` does not hold, or includes headers more than eight deep.
func expandGlslIncludes(source: string, includes: [..] const GlslInclude)->String fail
{
    var result: String
    try expandInto(ref result, source, includes, 0)
    return result
}

// Appends `source` to `result`, expanding its includes, `depth` includes deep.
private func expandInto(result: *String, source: string, includes: [..] const GlslInclude, depth: u32) fail
{
    const Keyword = "#include"
    if depth > 8
    {
        fail Errors.BadParameterError{"GLSL includes nest more than eight deep"}
    }

    for line in Tokenize.splitLines(source)
    {
        let trimmed = Latin1.trim(line)
        if Utf8.startsWith(trimmed, "#extension GL_GOOGLE_include_directive")
        {
            continue
        }

        if not Utf8.startsWith(trimmed, Keyword)
        {
            result.append(line)
            result.append("\n")
            continue
        }

        let name  = Tokenize.eatQuotes(Latin1.trim(trimmed[Keyword.count to]))
        var found = false
        for include in includes where include.name == name
        {
            try expandInto(result, include.text, includes, depth + 1)
            found = true
            break
        }

        if not found
        {
            fail Errors.BadParameterError{Errors.mkString(Format.toString("a GLSL source includes '%', which is not a Prism header", name))}
        }
    }
}
