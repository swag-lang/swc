#global #[Swag.StrictSafety]
#global namespace Gltf

using Core, Core.Math

// Builders for the failures the importer reports, and little-endian reads.

func invalidError(format: string, values: ...)->Errors.InvalidFormatError
    where result from nothing
{
    return Errors.InvalidFormatError{Errors.mkString(Format.toString(format, values))}
}

func unsupportedError(format: string, values: ...)->Errors.UnsupportedFormatError
    where result from nothing
{
    return Errors.UnsupportedFormatError{Errors.mkString(Format.toString(format, values))}
}

func limitError(format: string, values: ...)->Errors.OverflowError
    where result from nothing
{
    return Errors.OverflowError{Errors.mkString(Format.toString(format, values))}
}
