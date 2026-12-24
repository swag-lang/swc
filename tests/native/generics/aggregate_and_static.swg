#global private

struct Pair!{T}
{
    first:  T
    second: T
}

func pairFirst!{T}(value: Pair!{T})->T
{
    return value.first
}

struct Vector3!{T}
{
    x: T
    y: T
    z: T
}

impl Vector3
{
    func dot(a: Vector3!{T}, b: Vector3!{T})->T
    {
        return a.x * b.x + a.y * b.y + a.z * b.z
    }
}

#test
{
    let value = pairFirst({second: 2_u16, first: 1_u16})

    #assert(#typeof(value) == u16)
    Swag.require(value == 1_u16)
}

#test
{
    var a: Vector3!{s32} = {x: 1, y: 2, z: 3}
    var b: Vector3!{s32} = {x: 4, y: 5, z: 6}
    let d = Vector3!{s32}.dot(ref a, ref b)

    #assert(#typeof(d) == s32)
    Swag.require(d == 32)
}
