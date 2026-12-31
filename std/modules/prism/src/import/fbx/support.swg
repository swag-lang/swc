#global #[Swag.StrictSafety]
#global namespace Fbx

using Core, Core.Math

// Reads the integer of type `T` at `offset`, stored big-endian when the document is `swapped`.
func readInteger!{T}(bytes: [..] const u8, offset: u64, swapped: bool)->T
    => swapped ? readBigEndian!{T}(bytes, offset) : readLittleEndian!{T}(bytes, offset)

func readF32(bytes: [..] const u8, offset: u64, swapped: bool)->f32 => cast #bit(f32, readInteger!{u32}(bytes, offset, swapped))
func readF64(bytes: [..] const u8, offset: u64, swapped: bool)->f64 => cast #bit(f64, readInteger!{u64}(bytes, offset, swapped))
