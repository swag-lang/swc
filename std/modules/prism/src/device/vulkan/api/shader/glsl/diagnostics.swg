#global internal
#global namespace Vulkan.Shader.Glsl

using Core

// Returns the error of a shader that does not compile, as `file:line: error: message`.
func shaderError(source: *const Source, line: u32, message: string)->CompileError
    where result from nothing
{
    return {Errors.mkString(Format.toString("%:%: error: %", source.fileName, line, message))}
}

// Returns the error of a definition of the source, which has no line.
func definitionError(source: *const Source, define: *const Define, message: string)->CompileError
    where result from nothing
{
    return {Errors.mkString(Format.toString("%: error: in the definition of '%': %", source.fileName, define.name, message))}
}
