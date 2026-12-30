#global #[Swag.StrictSafety]
#global namespace SoftGpu.SoftGpuTests

using Swag, Core, Gpu.SoftGpu.Spirv

// A retained formatted rejection keeps its type and text while another shader is parsed.
#test
{
    let narrow = loadWords("narrow-refused.spv")
    let wide   = loadWords("double-refused.spv")
    var first, second: Swag.Error

    discard catch Gpu.SoftGpu.Spirv.Module.parse(narrow.toSlice()) into first
    discard catch Gpu.SoftGpu.Spirv.Module.parse(wide.toSlice()) into second
    Swag.require(first.value() is SpirvError)
    Swag.require(second.value() is SpirvError)
    Swag.require(Errors.message(first.value()) == "unsupported 16-bit integer instruction BitReverse")
    Swag.require(Errors.message(second.value()) == "unsupported GLSL.std.450 instruction Sin on 64-bit floats")

    let rounding = loadWords("half-rounding.spv")
    var literal: Swag.Error
    discard catch Gpu.SoftGpu.Spirv.Module.parse(rounding.toSlice()) into literal
    Swag.require(literal.value() is SpirvError)
    Swag.require(Errors.message(literal.value()) == "unsupported rounding mode of a conversion (only to nearest even is executed)")
    Swag.require(Errors.message(first.value()) == "unsupported 16-bit integer instruction BitReverse")
}
