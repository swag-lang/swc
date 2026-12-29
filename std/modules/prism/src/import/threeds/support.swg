#global #[Swag.StrictSafety]
#global namespace ThreeDs

using Core

// Builders for the failures the importer reports.

func invalidError(format: string, values: ...)->Errors.InvalidFormatError
    where result from nothing
        => Errors.InvalidFormatError{Errors.mkString(Format.toString(format, values))}

func unsupportedError(format: string, values: ...)->Errors.UnsupportedFormatError
    where result from nothing
        => Errors.UnsupportedFormatError{Errors.mkString(Format.toString(format, values))}

func limitError(format: string, values: ...)->Errors.OverflowError
    where result from nothing
        => Errors.OverflowError{Errors.mkString(Format.toString(format, values))}
