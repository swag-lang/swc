#global internal

using Core

// The declarations every compute test of the GLSL compiler starts with: `i` is the input, `o` the
// output, and `f` reads the output of a float test.
const GlslComputeHeader = """
                          #version 450
                          layout(local_size_x = 1) in;
                          layout(std430, set = 0, binding = 0) readonly buffer Input { uint i[]; };
                          layout(std430, set = 0, binding = 1) buffer Output { uint o[]; };
                          float f(int at) { return uintBitsToFloat(i[at]); }
                          void put(int at, float value) { o[at] = floatBitsToUint(value); }

                          """

// Compiles `text` and returns its words.
func compileGlsl(text: string, stage: Vulkan.Shader.Stage = .Compute, optimization: Vulkan.Shader.OptimizationLevel = .None, dialect: Vulkan.Shader.Dialect = .Vulkan)->Array!{u32} fail
{
    var compiler: Vulkan.Shader.Compiler
    return try compiler.compile({text: text, stage: stage, fileName: "test.glsl", dialect: dialect, compileOptions: {optimization: optimization}})
}

// Returns the diagnostics of a source that must not compile.
func glslFailure(text: string, stage: Vulkan.Shader.Stage = .Fragment, loc: Swag.SourceCodeLocation = #callerlocation)->String
{
    discard catch compileGlsl(text, stage) as error
    {
        return String.from(Errors.message(error))
    }

    Swag.panic(Format.toString("the source compiles:\n%", text), loc)
}

// Runs `words`, a compute shader with the resources of [[GlslComputeHeader]], for one workgroup and
// returns the first `count` words of its output.
func runGlslWords(words: [..] const u32, input: [..] const u32, count: u32, loc: Swag.SourceCodeLocation = #callerlocation)->Array!{u32}
{
    var module = catch SoftGpu.Spirv.Module.parse(words) as error
    {
        Swag.panic(Errors.message(error), loc)
    }

    let entry = unwrap module.entry("main")
    var binds: SoftGpu.TestBindings
    discard binds.addBuffer(0, 0, 0, input)
    let output = binds.addZeroBuffer(0, 1, 0, count)
    let itf: SoftGpu.Spirv.IBindings = ref binds
    module.runCompute(entry, itf, [1, 1, 1])
    var result: #returntype
    for at in count
    {
        result.add(binds.word(output, at))
    }

    return result
}

// Requires that the program made of [[GlslComputeHeader]] and `text` writes the words `expected`
// for `input`, whatever the optimization.
func requireGlsl(text: string, input, expected: [..] const u32, loc: Swag.SourceCodeLocation = #callerlocation)
{
    var source: String = GlslComputeHeader
    source += text
    let levels: [2] Vulkan.Shader.OptimizationLevel = [.None, .Performance]
    for level in levels
    {
        let words = catch compileGlsl(source, optimization: level) as error
        {
            Swag.panic(Errors.message(error), loc)
        }

        let actual = runGlslWords(words.toSlice(), input, cast(u32, expected.count), loc)
        for value, at in expected
        {
            Swag.require(actual[at] == value, Format.toString("%: word % is %{X}, not %{X}", level, at, actual[at], value), loc)
        }
    }
}

// Requires that the program made of [[GlslComputeHeader]] and `text` writes the floats `expected`
// for `input`, each within the relative `tolerance`, and the same bits at every optimization.
func requireGlslFloats(text: string, input, expected: [..] const f32, tolerance: f32 = 0, loc: Swag.SourceCodeLocation = #callerlocation)
{
    var source: String = GlslComputeHeader
    source += text
    var bits: Array!{u32}
    for value in input
    {
        bits.add(cast #bit (u32, value))
    }

    var plain:  Array!{u32}
    let levels: [2] Vulkan.Shader.OptimizationLevel = [.None, .Performance]
    for level in levels
    {
        let words = catch compileGlsl(source, optimization: level) as error
        {
            Swag.panic(Errors.message(error), loc)
        }

        var actual = runGlslWords(words.toSlice(), bits.toSlice(), cast(u32, expected.count), loc)
        for value, at in expected
        {
            let found = cast #bit (f32, actual[at])
            let slack = tolerance * Math.max(1.0, Math.abs(value))
            Swag.require(Math.abs(found - value) <= slack, Format.toString("%: value % is %, not %", level, at, found, value), loc)
        }

        Swag.require(plain.isEmpty() or plain.toSlice() == actual.toSlice(), "the optimization changes the bits", loc)
        plain = #move actual
    }
}
