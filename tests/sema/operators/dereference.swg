#global private

func semaTest001()
{
    struct AA
    {
        x: s32
    }

    var st: AA
    var v:  *AA = ref st
    var v1      = deref v
    #assert(#typeof(v1) == AA)
}

func semaTest002()
{
    struct AA
    {
        x: s32
    }

    var st: AA
    var v:  *const AA = ref st
    var v1 = deref v
    #assert(#typeof(v1) == AA)
}

func semaTest003()
{
    struct AA
    {
        x: s32
    }

    var st: AA
    var v  = ref st
    var v1 = deref v
    #assert(#typeof(v) == *AA)
    #assert(#typeof(v1) == AA)
}

func semaTest004()
{
    struct AA
    {
        x: s32
    }

    var st: AA
    var v:  *AA = ref st
    var pp      = ref v
    var v1      = deref pp
    #assert(#typeof(pp) == **AA)
    #assert(#typeof(v1) == *AA)
}

func semaTest005()
{
    struct AA
    {
        x: s32
    }

    var st: AA
    var v1 = deref (ref st)
    #assert(#typeof(v1) == AA)
}
