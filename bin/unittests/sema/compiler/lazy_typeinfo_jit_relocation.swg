#global private
using Swag

struct LazySignal!{T}
{
    arr:      maybe [..] T
    disabled: s32
}

impl LazySignal
{
    mtd call(params: ...)
    {
        if .disabled
        {
            return
        }

        for fn in .arr
        {
            #ast
            {
                let ts = #typeof(T)
                return #stringof("fn(assume cast(", ts.parameters[0].pointedType.fullname, ", params[0]))")
            }
        }
    }
}

struct LazyMovie
{
    sigFrameChanged: LazySignal!{func||(*LazyMovie)}
}

impl LazyMovie
{
    mtd nextFrame()
    {
        .sigFrameChanged.call(me)
    }
}

#run
{
    var movie: LazyMovie
    movie.nextFrame()
}
