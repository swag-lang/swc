// The operations of the vectors that take an address: the caller answers for the elements that are there, so that their
// bodies are trusted. Strict code reads and writes a vector of a slice with [[Core.Slice.loadAt]] and [[Core.Slice.storeAt]].
#global export
#global namespace Math
#global #[Swag.StrictSafety]

using Swag

namespace Simd
{
    #[Swag.Inline, Swag.NeedsTrust("nothing says how many elements the address has"), Swag.Trusted("The caller answers for the elements at the address, which 'NeedsTrust' makes it say")]
    {
        // Reads one vector from memory; the pointer needs no particular alignment.
        //
        // The lane type of the pointer selects the vector shape, so a byte pointer
        // reads a [[Simd.U8x16]], a `s16` pointer a [[Simd.S16x8]], and so on.
        func load(source: [*] const u8)->U8x16  => cast([*] const U8x16, source)[0]
        func load(source: [*] const s8)->S8x16  => cast([*] const S8x16, source)[0]
        func load(source: [*] const u16)->U16x8 => cast([*] const U16x8, source)[0]
        func load(source: [*] const s16)->S16x8 => cast([*] const S16x8, source)[0]
        func load(source: [*] const u32)->U32x4 => cast([*] const U32x4, source)[0]
        func load(source: [*] const s32)->S32x4 => cast([*] const S32x4, source)[0]
        func load(source: [*] const u64)->U64x2 => cast([*] const U64x2, source)[0]
        func load(source: [*] const s64)->S64x2 => cast([*] const S64x2, source)[0]
        func load(source: [*] const f32)->F32x4 => cast([*] const F32x4, source)[0]
        func load(source: [*] const f64)->F64x2 => cast([*] const F64x2, source)[0]

        // Writes one vector to memory; the pointer needs no particular alignment.
        func store(destination: [*] u8, value: U8x16) { cast([*] U8x16, destination)[0] = value }
        func store(destination: [*] s8, value: S8x16) { cast([*] S8x16, destination)[0] = value }
        func store(destination: [*] u16, value: U16x8) { cast([*] U16x8, destination)[0] = value }
        func store(destination: [*] s16, value: S16x8) { cast([*] S16x8, destination)[0] = value }
        func store(destination: [*] u32, value: U32x4) { cast([*] U32x4, destination)[0] = value }
        func store(destination: [*] s32, value: S32x4) { cast([*] S32x4, destination)[0] = value }
        func store(destination: [*] u64, value: U64x2) { cast([*] U64x2, destination)[0] = value }
        func store(destination: [*] s64, value: S64x2) { cast([*] S64x2, destination)[0] = value }
        func store(destination: [*] f32, value: F32x4) { cast([*] F32x4, destination)[0] = value }
        func store(destination: [*] f64, value: F64x2) { cast([*] F64x2, destination)[0] = value }

        // Writes the low eight bytes of a byte vector to memory, as one 64-bit move.
        func storeLow8(destination: [*] u8, value: U8x16)
        {
            cast([*] u64, destination)[0] = cast #bit(U64x2, value)[0]
        }

        // Writes the low four bytes of a byte vector to memory, as one 32-bit move.
        func storeLow4(destination: [*] u8, value: U8x16)
        {
            cast([*] u32, destination)[0] = cast #bit(U32x4, value)[0]
        }

        // Reads one 32-byte vector from memory; the pointer needs no particular alignment.
        //
        // The lane type of the pointer selects the vector shape, as with [[Core.Math.Simd.load]].
        func loadWide(source: [*] const u8)->U8x32   => cast([*] const U8x32, source)[0]
        func loadWide(source: [*] const s8)->S8x32   => cast([*] const S8x32, source)[0]
        func loadWide(source: [*] const u16)->U16x16 => cast([*] const U16x16, source)[0]
        func loadWide(source: [*] const s16)->S16x16 => cast([*] const S16x16, source)[0]
        func loadWide(source: [*] const u32)->U32x8  => cast([*] const U32x8, source)[0]
        func loadWide(source: [*] const s32)->S32x8  => cast([*] const S32x8, source)[0]
        func loadWide(source: [*] const u64)->U64x4  => cast([*] const U64x4, source)[0]
        func loadWide(source: [*] const s64)->S64x4  => cast([*] const S64x4, source)[0]
        func loadWide(source: [*] const f32)->F32x8  => cast([*] const F32x8, source)[0]
        func loadWide(source: [*] const f64)->F64x4  => cast([*] const F64x4, source)[0]

        // Writes one 32-byte vector to memory; the pointer needs no particular alignment.
        func store(destination: [*] u8, value: U8x32) { cast([*] U8x32, destination)[0] = value }
        func store(destination: [*] s8, value: S8x32) { cast([*] S8x32, destination)[0] = value }
        func store(destination: [*] u16, value: U16x16) { cast([*] U16x16, destination)[0] = value }
        func store(destination: [*] s16, value: S16x16) { cast([*] S16x16, destination)[0] = value }
        func store(destination: [*] u32, value: U32x8) { cast([*] U32x8, destination)[0] = value }
        func store(destination: [*] s32, value: S32x8) { cast([*] S32x8, destination)[0] = value }
        func store(destination: [*] u64, value: U64x4) { cast([*] U64x4, destination)[0] = value }
        func store(destination: [*] s64, value: S64x4) { cast([*] S64x4, destination)[0] = value }
        func store(destination: [*] f32, value: F32x8) { cast([*] F32x8, destination)[0] = value }
        func store(destination: [*] f64, value: F64x4) { cast([*] F64x4, destination)[0] = value }

        // Reads four signed 32-bit values through four unsigned indices.
        //
        // Result lane `i` is `base[indices[i]]`. The caller owns the bounds contract:
        // every index must be at most `s32.Max` and designate a readable element of
        // `base`. The supported x86-64-v3 baseline uses an AVX2 hardware gather.
        func gather(base: [*] const s32, indices: U32x4)->S32x4 => Swag.vecGather(base, indices)

        // Reads eight signed 32-bit values through eight unsigned indices.
        //
        // Result lane `i` is `base[indices[i]]`. The caller owns the bounds contract:
        // every index must be at most `s32.Max` and designate a readable element of
        // `base`. The supported x86-64-v3 baseline uses an AVX2 hardware gather.
        func gather(base: [*] const s32, indices: U32x8)->S32x8 => Swag.vecGather(base, indices)
    }
}
