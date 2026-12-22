#global namespace Fbx

using Core, Core.Math

// Builders for the failures the importer reports, and reads of numbers stored low byte first, or
// high byte first when `swapped`.

func invalidError(format: string, values: ...)->Errors.InvalidFormatError
    => Errors.InvalidFormatError{Errors.mkString(Format.toString(format, values))}

func unsupportedError(format: string, values: ...)->Errors.UnsupportedFormatError
    => Errors.UnsupportedFormatError{Errors.mkString(Format.toString(format, values))}

func limitError(format: string, values: ...)->Errors.OverflowError
    => Errors.OverflowError{Errors.mkString(Format.toString(format, values))}

func readU16(bytes: [..] const u8, offset: u64, swapped = false)->u16
{
    let result = Math.make16(bytes[offset + 1], bytes[offset])
    return swapped ? Swag.byteSwap(result) : result
}

func readU32(bytes: [..] const u8, offset: u64, swapped = false)->u32
{
    let result = Math.make32(bytes[offset + 3], bytes[offset + 2], bytes[offset + 1], bytes[offset])
    return swapped ? Swag.byteSwap(result) : result
}

func readU64(bytes: [..] const u8, offset: u64, swapped = false)->u64
{
    let result = Math.make64(readU32(bytes, offset + 4), readU32(bytes, offset))
    return swapped ? Swag.byteSwap(result) : result
}

func readF32(bytes: [..] const u8, offset: u64, swapped = false)->f32 => cast #bit(f32, readU32(bytes, offset, swapped))
func readF64(bytes: [..] const u8, offset: u64, swapped = false)->f64 => cast #bit(f64, readU64(bytes, offset, swapped))
