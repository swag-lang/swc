#global private

#assert(#sizeof(u8) == 1)
#assert(#sizeof(u16) == 2)
#assert(#sizeof(u32) == 4)
#assert(#sizeof(u64) == 8)
#assert(#sizeof(s8) == 1)
#assert(#sizeof(s16) == 2)
#assert(#sizeof(s32) == 4)
#assert(#sizeof(s64) == 8)
#assert(#sizeof(f32) == 4)
#assert(#sizeof(f64) == 8)
#assert(#sizeof(bool) == 1)
#assert(#sizeof(rune) == 4)
#assert(#sizeof(any) == 16)

#assert(#sizeof('r') == 4)
#assert(#sizeof("r") == 16)

#assert(#sizeof(*u8) == 8)
#assert(#sizeof(#type [4] u32) == 16)
#assert(#sizeof(#type [4, 2] u32) == 32)
#assert(#sizeof(#type [..] const u32) == 16)

namespace NS {}

struct LayoutPair { first, second: u64 }

func queryOverload(_: s32)->s32 => 32
func queryOverload(_: u64)->u64 => 64

#assert(#typeof(#sizeof(LayoutPair)) == u64)
#assert(#typeof(#alignof(LayoutPair)) == u64)
#assert(#typeof(#offsetof(LayoutPair.second)) == u64)
#assert(#typeof(queryOverload(#sizeof(LayoutPair))) == u64)
#assert(#typeof(queryOverload(#alignof(LayoutPair))) == u64)
#assert(#typeof(queryOverload(#offsetof(LayoutPair.second))) == u64)

#test
{
    var size      = #sizeof(LayoutPair)
    let alignment = #alignof(LayoutPair)
    let offset    = #offsetof(LayoutPair.second)
    #assert(#typeof(size) == u64 and #typeof(alignment) == u64 and #typeof(offset) == u64)

    size += 4_u64
    Swag.require(size == 20 and alignment == 8 and offset == 8)
}
