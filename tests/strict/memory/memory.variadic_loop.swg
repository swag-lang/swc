#global #[Swag.StrictSafety]
#global private

// The next iteration fills a new argument pack even though its storage is reused.
func sum(values: ...)->u64
{
    var result = 0_u64
    for value in values
    {
        result += assume cast(u64, value)
    }

    return result
}

#test
{
    var total = 0_u64
    for index in 5_u64
    {
        total += sum(index, 2_u64, 3_u64, 4_u64, 5_u64)
    }

    Swag.require(total == 80)
}
