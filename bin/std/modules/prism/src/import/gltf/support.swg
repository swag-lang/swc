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

func readU16(bytes: [..] const u8, offset: u64)->u16 => Math.readLittleEndian!{u16}(bytes[offset until offset + 2].buffer)
func readU32(bytes: [..] const u8, offset: u64)->u32 => Math.readLittleEndian!{u32}(bytes[offset until offset + 4].buffer)
