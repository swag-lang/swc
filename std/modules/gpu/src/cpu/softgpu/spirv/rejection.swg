#global #[Swag.StrictSafety]
#global namespace SoftGpu.Spirv

using Swag, Core

// Copies a formatted rejection into the storage retained by the raised error.
func rejection(message: String)->SpirvError
    where result from nothing
{
    return SpirvError{Errors.mkString(message)}
}

// Builds the error that rejects a module.
func reject(message: string)->SpirvError
    where result from message
{
    return SpirvError{message}
}
