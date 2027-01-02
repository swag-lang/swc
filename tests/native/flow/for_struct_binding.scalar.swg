#global private
#global #[Swag.StrictSafety]

// Scalar elements bind by copy: changing the source does not change the current value.
#test
{
    var values: [3] s32 = [10, 20, 30]
    var sum = 0
    for value, index in values
    {
        #assert(#typeof(value) == s32)
        values[index] = 100
        sum += value
    }

    Swag.require(sum == 60)
}
