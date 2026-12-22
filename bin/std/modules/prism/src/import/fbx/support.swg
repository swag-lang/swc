#global namespace Fbx

using Core, Core.Math

// Builders for the failures the importer reports, and little-endian reads.

func invalidError(format: string, values: ...)->Errors.InvalidFormatError
    => Errors.InvalidFormatError{Errors.mkString(Format.toString(format, values))}

func unsupportedError(format: string, values: ...)->Errors.UnsupportedFormatError
    => Errors.UnsupportedFormatError{Errors.mkString(Format.toString(format, values))}

func limitError(format: string, values: ...)->Errors.OverflowError
    => Errors.OverflowError{Errors.mkString(Format.toString(format, values))}

func readU16(bytes: [..] const u8, offset: u64)->u16 => Math.make16(bytes[offset + 1], bytes[offset])

func readU32(bytes: [..] const u8, offset: u64)->u32
    => Math.make32(bytes[offset + 3], bytes[offset + 2], bytes[offset + 1], bytes[offset])

func readU64(bytes: [..] const u8, offset: u64)->u64 => Math.make64(readU32(bytes, offset + 4), readU32(bytes, offset))

func readF32(bytes: [..] const u8, offset: u64)->f32 => cast #bit(f32, readU32(bytes, offset))
func readF64(bytes: [..] const u8, offset: u64)->f64 => cast #bit(f64, readU64(bytes, offset))
