#global private

func genericIdentity!{T}(value: T)->T => value

#test
{
    let payload = genericIdentity({values: [9, 4, 1], bias: 1})
    let idx     = 1

    #assert(#typeof(payload.values) == #type [3] s32)
    Swag.require(payload.values[idx] + payload.bias == 5)
}
