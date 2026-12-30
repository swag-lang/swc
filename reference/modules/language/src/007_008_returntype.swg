#global #[Swag.StrictSafety]
#global private

/**
# The `#returntype` Type
`#returntype` names the current function's return type. It lets you declare the value a
function builds without repeating that type, which matters most for long, generic, or unnamed
return types such as tuples.
*/
#test
{
    func toto()->s32
    {
        var result: #returntype     // '#returntype' resolves to 's32' in this context.
        result = 10
        return result
    }

    Swag.require(toto() == 10)
}

/**
# Building the Result in Place
A local that every return in its scope returns is built directly in the caller's memory: filling
it field by field costs no copy at the end of the function, and returning it runs no hook. The
compiler decides this on its own, for any local of the return type; nothing in the program has
to ask for it.

Returning an aggregate literal is built in the caller's memory as well, so
`return RGB{0.5, 0.1, 1.0}` needs no local at all. Reach for a local when the value is filled in
step by step.
*/
#test
{
    struct RGB
    {
        x, y, z: f64
    }

    func getWhite()->RGB
    {
        var result: #returntype
        result.x = 0.5
        result.y = 0.1
        result.z = 1.0
        return result
    }

    let {x: r, y: g, z: b} = getWhite()
    Swag.require(r == 0.5)
    Swag.require(g == 0.1)
    Swag.require(b == 1.0)
}

/**
# Returning Arrays Efficiently
Large values such as arrays benefit the most: the array below is filled where the caller keeps
it, without an intermediate copy.
*/
#test
{
    func toto()->[255] s32
    {
        var result: #returntype
        for i in 255
        {
            result[i] = i
        }

        return result
    }

    var arr = toto()
    Swag.require(arr[0] == 0)
    Swag.require(arr[100] == 100)
    Swag.require(arr[254] == 254)
}

/**
# An Ordinary Local
A `#returntype` local is an ordinary local: it can be read by the value a `return` gives back,
and a function can still return something else. Building in place never changes what a program
observes. A return captures its value first, so a `defer` that runs afterwards neither sees the
local change under it nor changes what was returned.
*/
#test
{
    func clampedDouble(value: s32)->s32
    {
        var result: #returntype = value * 2
        if result < 0
        {
            return 0
        }

        return Swag.min(result, 100)
    }

    Swag.require(clampedDouble(-4) == 0)
    Swag.require(clampedDouble(4) == 8)
    Swag.require(clampedDouble(80) == 100)

    func counted()->s32
    {
        var result: #returntype = 1
        defer result += 1
        return result
    }

    Swag.require(counted() == 1)
}

/**
# A Returned Value Is a Copy
A function that returns a struct or an array gives the caller its own copy, and that copy lives
only until the end of the statement that called the function. Writing a field or an element of
it would change nothing anyone can read, so `makePoint().x = 1` is rejected, like a call to a
method that changes its receiver. Return a pointer when the caller must change the original, or
store the copy in a 'var' to work on it. A pointer or a slice reached through the copy still
designates other storage, so writing through it stays legal.
*/
struct Point
{
    x, y: s32
}

func pointPtr(point: *Point)->*Point
    where result from point => point
func makePoint()->Point => {1, 2}

#test
{
    var origin: Point
    pointPtr(ref origin).x = 3     // Writes 'origin' through the returned pointer.
    Swag.require(origin.x == 3)

    var point = makePoint()     // Keeps the copy in storage the program can read.
    point.y = 4
    Swag.require(point.y == 4)
}
