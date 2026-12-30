#global private

func genericArrayIdentity!{T, N: s32}(values: [N] T)->[N] T => values

#test
{
    let values = genericArrayIdentity([1, 2.5])
    let idx    = 1

    #assert(#typeof(values) == #type [2] f32)
    Swag.require(values[0] == 1.0_f32)
    Swag.require(values[idx] == 2.5_f32)
}
