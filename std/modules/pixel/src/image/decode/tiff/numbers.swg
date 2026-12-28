//! Format: Tagged Image File Format (TIFF) decoder component.
//! Role: This file reads the numbers of a file from a slice, in the byte order that the file has.
//
#global #[Swag.StrictSafety, Swag.NeverLocks]
#global namespace Tiff

using Core

// Returns the 16-bit number at `offset` of `bytes`, which must hold all of it.
#[Swag.Inline]
func rd16(bytes: [..] const u8, offset: u64, le: bool)->u32
    where never writes
{
    let value = Slice.loadAt!{u16}(bytes, offset)
    return le ? Math.littleEndianToNative(value) : Math.bigEndianToNative(value)
}

// Returns the 32-bit number at `offset` of `bytes`, which must hold all of it.
#[Swag.Inline]
func rd32(bytes: [..] const u8, offset: u64, le: bool)->u32
    where never writes
{
    let value = Slice.loadAt!{u32}(bytes, offset)
    return le ? Math.littleEndianToNative(value) : Math.bigEndianToNative(value)
}

// Returns the 64-bit number at `offset` of `bytes`, which must hold all of it.
#[Swag.Inline]
func rd64(bytes: [..] const u8, offset: u64, le: bool)->u64
    where never writes
{
    let value = Slice.loadAt!{u64}(bytes, offset)
    return le ? Math.littleEndianToNative(value) : Math.bigEndianToNative(value)
}
