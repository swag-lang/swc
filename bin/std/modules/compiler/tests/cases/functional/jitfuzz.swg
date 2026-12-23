#global #[Swag.Safety(.Math | .Overflow | .NaN, false)]     // The IR defines these results

// Compares random programs with their interpretation, in every register and calling variant.
#test
{
    for seed in 200_u64
    {
        Swag.require(checkFuzz(seed))
    }
}
