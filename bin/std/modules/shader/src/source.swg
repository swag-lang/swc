#global public

using Core

// A preprocessor definition that selects a shader variant.
struct Define
{
    public
    {
        name:  string          // Macro name.
        value: string = ""     // Macro body; empty defines the name without a value.
    }
}

// The rules a GLSL source is written to.
enum Dialect
{
    // GLSL for Vulkan: every resource has a set and a binding, every stage interface variable a
    // location, and push constants and separate images and samplers are available.
    Vulkan

    // GLSL written for OpenGL: uniform blocks and samplers without bindings, interface variables
    // without locations, and `gl_VertexID`. The compiler applies the relaxed Vulkan rules of
    // glslang, numbers resources and locations itself in each stage, and leaves them to
    // [[Shader.Remap]], which matches stages by name as an OpenGL program link does.
    OpenGl
}

// The input of one shader compilation: GLSL text, its stage and its variant definitions.
//
// Every field is borrowed for the duration of a call.
struct Source
{
    public
    {
        text:       string                     // GLSL source text.
        stage:      Stage                      // Stage the text implements.
        entryPoint: string = "main"            // Name of the entry point function.
        fileName:   string = "shader"          // Name reported in diagnostics.
        defines:    [..] const Define = []     // Variant definitions, in any order.
        dialect:    Dialect = .Vulkan          // Rules the text follows.
    }
}

// Version of the cache key format; changing the format changes every key.
const KeyFormat = "swag.shader.key.1"

// Target environment every key and compilation assumes.
const TargetEnvironment = "vulkan1.3"

impl Source
{
    // Returns the cache key of this source compiled by the compiler named `compilerIdentity`.
    //
    // The key is the lower-case hexadecimal SHA-256 of a text that names the key format, the
    // stage, the entry point, the target environment, the dialect when it is not Vulkan, the
    // definitions sorted by name, the SHA-256 of the source text with line endings normalized to
    // `\n`, and the compiler. An empty `compilerIdentity` gives the key of a precompiled shader,
    // which any compiler may have produced. `tools/shaders.py` computes the same keys.
    mtd const key(compilerIdentity: string)->String
    {
        var sorted: Array!{Define}
        sorted.add(.defines)
        sorted.sort(func(a, b: Define)->s32 => Utf8.compare(a.name, b.name, .Latin1))

        var text: String
        text.append(KeyFormat)
        text.append("\nstage=")
        text.append(.stage.name())
        text.append("\nentry=")
        text.append(.entryPoint)
        text.append("\ntarget=")
        text.append(TargetEnvironment)
        if .dialect == .OpenGl
        {
            text.append("\ndialect=opengl")
        }

        for define in sorted
        {
            text.append("\ndefine=")
            text.append(define.name)
            text.append("=")
            text.append(define.value)
        }

        text.append("\nsource=")
        appendHex(ref text, sourceDigest(.text))
        text.append("\ncompiler=")
        text.append(compilerIdentity)
        text.append("\n")

        var result: String
        appendHex(ref result, Hash.Sha256.compute(text.toSlice()))
        return result
    }
}

// Hashes `text` with every `\r\n` read as `\n`, so that a checkout's line endings do not change a key.
private func sourceDigest(text: string)->Hash.Sha256.Digest
{
    var hash: Hash.Sha256
    var start = 0_u64
    for byte, index in text where byte == 13 and index + 1 < text.count and text[index + 1] == 10
    {
        hash.update(text[start until index])
        start = index + 1
    }

    hash.update(text[start to])
    return hash.finalize()
}

// Appends the digest words as big-endian lower-case hexadecimal.
private func appendHex(text: *String, digest: Hash.Sha256.Digest)
{
    const Digits = "0123456789abcdef"
    for word in digest
    {
        for shift in 0 to 7
        {
            text.append(Digits[(word >> (28 - shift * 4)) & 0xF])
        }
    }
}
