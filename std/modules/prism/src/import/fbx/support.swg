#global #[Swag.StrictSafety]
#global namespace Fbx

using Core, Core.Math

// Builders for the failures the importer reports, and reads of numbers stored low byte first, or
// high byte first when `swapped`.

func invalidError(format: string, values: ...)->Errors.InvalidFormatError
    where result from nothing
        => Errors.InvalidFormatError{Errors.mkString(Format.toString(format, values))}

func unsupportedError(format: string, values: ...)->Errors.UnsupportedFormatError
    where result from nothing
        => Errors.UnsupportedFormatError{Errors.mkString(Format.toString(format, values))}

func limitError(format: string, values: ...)->Errors.OverflowError
    where result from nothing
        => Errors.OverflowError{Errors.mkString(Format.toString(format, values))}

// Reads the integer of type `T` at `offset`, stored big-endian when the document is `swapped`.
func readInteger!{T}(bytes: [..] const u8, offset: u64, swapped: bool)->T
    => swapped ? readBigEndian!{T}(bytes, offset) : readLittleEndian!{T}(bytes, offset)

func readF32(bytes: [..] const u8, offset: u64, swapped: bool)->f32 => cast #bit(f32, readInteger!{u32}(bytes, offset, swapped))
func readF64(bytes: [..] const u8, offset: u64, swapped: bool)->f64 => cast #bit(f64, readInteger!{u64}(bytes, offset, swapped))
