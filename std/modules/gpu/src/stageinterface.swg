#global #[Swag.StrictSafety]
#global internal

using Core

// Validates the user locations shared by a known vertex and fragment stage.
func checkGraphicsVaryings(vertex, fragment: maybe *const Swag.Shader.Code, name: string) fail
{
    if not vertex or not fragment or not vertex.hasVaryingInfo or not fragment.hasVaryingInfo
    {
        return
    }

    for input in fragment.inputs
    {
        if input.interpolation == .PerPrimitive or (input.kind == .Integer and input.interpolation != .Flat)
        {
            let message = Format.toString("Pipeline '%' has invalid fragment interpolation at location %", name, input.location)
            fail Errors.BadParameterError{Errors.mkString(message)}
        }

        var matched = false
        for output in vertex.outputs where output.location == input.location
        {
            matched = true
            if output.kind != input.kind or output.width != input.width or output.lanes != input.lanes or output.arrayLength != input.arrayLength
            {
                let message = Format.toString("Pipeline '%' has incompatible vertex and fragment values at location %", name, input.location)
                fail Errors.BadParameterError{Errors.mkString(message)}
            }

            break
        }

        if not matched
        {
            let message = Format.toString("Pipeline '%' has no vertex output for fragment location %", name, input.location)
            fail Errors.BadParameterError{Errors.mkString(message)}
        }
    }
}
