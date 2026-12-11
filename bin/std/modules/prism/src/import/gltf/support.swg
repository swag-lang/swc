#global namespace Gltf

using Core, Core.Math

// Builders for the failures the importer reports, and little-endian reads.

func invalidError(format: string, values: ...)->Errors.InvalidFormatError
{
    return Errors.InvalidFormatError{Errors.mkString(Format.toString(format, values))}
}

func unsupportedError(format: string, values: ...)->Errors.UnsupportedFormatError
{
    return Errors.UnsupportedFormatError{Errors.mkString(Format.toString(format, values))}
}

func limitError(format: string, values: ...)->Errors.OverflowError
{
    return Errors.OverflowError{Errors.mkString(Format.toString(format, values))}
}

func readU16(bytes: [..] const u8, offset: u64)->u16 => Math.make16(bytes[offset + 1], bytes[offset])
func readU32(bytes: [..] const u8, offset: u64)->u32 => Math.make32(bytes[offset + 3], bytes[offset + 2], bytes[offset + 1], bytes[offset])
