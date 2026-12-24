#global private

#[Swag.Strict]
alias ForeachStrictArray = [3] s32

#[Swag.Strict]
alias ForeachStrictSlice = [..] s32

struct ForeachAliasBuffer
{
    data: [3] u8
}

impl ForeachAliasBuffer
{
    #[Macro, Swag.CalleeReturn]
    mtd const opVisit!{ptr: bool}(stmt: #code(item, index: u64))
    {
        for idx in (.data).count
        {
            #static if ptr
            {
                #inject(stmt, item = ref me.data[idx], index = idx)
            }
            else
            {
                #inject(stmt, item = me.data[idx], index = idx)
            }
        }
    }
}

func semaTest001()
{
    var arr: [3] s32 = [1, 2, 3]
    for v in arr
    {
        #assert(#typeof(v) == s32)
        var x = v
        discard x
    }
}

func semaTest002()
{
    var arr: ForeachStrictArray = cast(ForeachStrictArray, [4, 5, 6])
    for v, i in arr
    {
        #assert(#typeof(v) == s32)
        #assert(#typeof(i) == u64)
        var x = v
        discard x
        var y = i
        discard y
    }
}

func semaTest003()
{
    var arr: [2] s32 = [1, 2]
    for v in arr where v > 0
    {
        var x = v
        discard x
    }
}

func semaTest004()
{
    var arr: [2] u32 = [10_u32, 20]
    for ref v in arr
    {
        var x = v
        discard x
    }
}

func semaTest005()
{
    var text: string = "AB"
    for v, i in text
    {
        #assert(#typeof(v) == u8)
        #assert(#typeof(i) == u64)
        var x = v
        discard x
        var y = i
        discard y
    }
}

func semaTest006()
{
    var arr: [2] s32 = [3, 4]
    var sl = cast([..] s32, arr)
    for v, i in sl
    {
        #assert(#typeof(v) == s32)
        #assert(#typeof(i) == u64)
        var x = v
        discard x
        var y = i
        discard y
    }
}

func semaTest007()
{
    var arr: [2] s32 = [5, 6]
    var rawSl        = cast([..] s32, arr)
    var sl:  ForeachStrictSlice = cast(ForeachStrictSlice, rawSl)
    for v, i in sl
    {
        #assert(#typeof(v) == s32)
        #assert(#typeof(i) == u64)
        var x = v
        discard x
        var y = i
        discard y
    }
}

func semaTest008()
{
    func foreachVariadicAny(values: ...)
    {
        for v, i in values
        {
            #assert(#typeof(v) == any)
            #assert(#typeof(i) == u64)
            var x = v
            discard x
            var y = i
            discard y
        }
    }
}

func semaTest009()
{
    func foreachVariadicTyped(values: s32...)
    {
        for v, i in values
        {
            #assert(#typeof(v) == s32)
            #assert(#typeof(i) == u64)
            var x = v
            discard x
            var y = i
            discard y
        }
    }
}

func semaTest010()
{
    enum Priority: u32
    {
        Low    = 1
        Normal = 5
        High   = 10
    }

    for value, idx in Priority
    {
        #assert(#typeof(value) == Priority)
        #assert(#typeof(idx) == u64)
        var x = value
        discard x
        var y = idx
        discard y
    }
}

func semaTest011()
{
    let text: ForeachAliasBuffer = ForeachAliasBuffer{data: ['a'_u8, 'b'_u8, 'c'_u8]}
    var freq: [3, 26] u32

    for c, i in text
    {
        var cell: *u32 = ref freq[i, c - 'a']
        deref cell += 1_u32
    }
}

enum ForeachIndexedSlot: u8
{
    Third  = 2
    First  = 0
    Second = 1
}

func semaTest012()
{
    var values: [ForeachIndexedSlot] s32 = [10, 20, 30]

    for _, slot in values
    {
        #assert(#typeof(slot) == ForeachIndexedSlot)
        var value = values[slot]
        discard value
    }

    for value, slot in values
    {
        #assert(#typeof(value) == s32)
        #assert(#typeof(slot) == ForeachIndexedSlot)
        var sameValue = value == values[slot]
        discard sameValue
    }
}

func semaTest013()
{
    let values: ForeachAliasBuffer = ForeachAliasBuffer{data: ['a'_u8, 'b'_u8, 'c'_u8]}

    for _, index in values
    {
        #assert(#typeof(index) == u64)
        var x = index
        discard x
    }
}
