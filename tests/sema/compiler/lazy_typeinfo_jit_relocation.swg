#global private
using Swag

#[ConstExpr]
func lazySignalParameterType!{F}()->typeinfo => cast(typeinfo, unwrap (#typeof(F).parameters)![0].pointedType)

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
            fn(assume cast(#decltype(lazySignalParameterType!{T}()), params[0]))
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
