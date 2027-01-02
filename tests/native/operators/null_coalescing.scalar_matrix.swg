#global private
#global #[Swag.StrictSafety]
using Swag

func falseBoolFallback(value: bool)->bool
{
    return value ? value : true
}

func nullStringFallback()->bool
{
    var value: maybe string = null
    let fallback = "fallback"
    let resolved = value orelse fallback
    return resolved == fallback
}

func nonNullStringWins()->bool
{
    let value    = "ok"
    let fallback = "fallback"
    let resolved = value orelse fallback
    return resolved == value
}

#test
{
    Swag.require(falseBoolFallback(false))
    Swag.require(falseBoolFallback(true))
    Swag.require(nullStringFallback())
    Swag.require(nonNullStringWins())
}
