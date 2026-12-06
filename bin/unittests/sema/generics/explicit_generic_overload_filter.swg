#global private

func choose(_: bool, _: f32)->s32
{
    return 1
}

func choose!{T, U}(value: T, other: U)->bool
{
    return #typeof(value) == T and #typeof(other) == U
}

func semaTest001()
{
    #assert(#typeof(choose!{bool}(true, 0.0_f32)) == bool)
}
