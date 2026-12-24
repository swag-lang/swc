#global private

func semaTest001()
{
    var buf1: [4] s32
    var a1 = buf1[0]
    #assert(#typeof(a1) == s32)

    var ptr1 = ref buf1[0]
    #assert(#typeof(ptr1) == *s32)
}

func semaTest002()
{
    var a4: [2, 3] s32
    #assert(#typeof(a4[0]) == #type [3] s32)
}

func semaTest003()
{
    var arr6: [2] s32
    var a6:   [..] s32 = arr6
    var b6 = a6[0]
    #assert(#typeof(b6) == s32)
}

func semaTest004()
{
    var arr2: [2] s32
    var a2:   [..] s32 = arr2
    var b2 = a2[0]
    #assert(#typeof(b2) == s32)
}

func semaTest005()
{
    var A = "titi"
    var B = A[1]
    discard B
}

func semaTest006()
{
    var text = "hello"
    var textRef: *string = ref text
    var ch   = (deref textRef)[1]
    #assert(#typeof(ch) == u8)

    var grid:    [2, 3] s32
    var gridRef: *[2, 3] s32 = ref grid
    #assert(#typeof((deref gridRef)[0]) == #type [3] s32)
    #assert(#typeof((deref gridRef)[0, 0]) == s32)

    var backing:  [2] s32
    var slice:    [..] s32  = backing
    var sliceRef: *[..] s32 = ref slice
    var elem = (deref sliceRef)[0]
    #assert(#typeof(elem) == s32)
}
