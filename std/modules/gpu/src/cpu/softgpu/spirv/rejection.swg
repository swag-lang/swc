#global namespace SoftGpu.Spirv

using Swag, Core

// The text of the last rejection. An error carries a view of its message, so a message that is
// built at run time lives here until the next rejection replaces it.
var g_rejection: String

// Keeps `message` alive past the function that built it and returns the error that rejects a module.
func rejection(message: String)->SpirvError
{
    g_rejection = message
    return SpirvError{g_rejection.toString()}
}

// Builds the error that rejects a module.
func reject(message: string)->SpirvError
{
    return SpirvError{message}
}
