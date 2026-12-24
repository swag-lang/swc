#global namespace ThreeDs

using Core

// Builders for the failures the importer reports.

func invalidError(format: string, values: ...)->Errors.InvalidFormatError
    => Errors.InvalidFormatError{Errors.mkString(Format.toString(format, values))}

func unsupportedError(format: string, values: ...)->Errors.UnsupportedFormatError
    => Errors.UnsupportedFormatError{Errors.mkString(Format.toString(format, values))}

func limitError(format: string, values: ...)->Errors.OverflowError
    => Errors.OverflowError{Errors.mkString(Format.toString(format, values))}
