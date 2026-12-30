#global #[Swag.StrictSafety]
#global #[Swag.Safety(.Math | .Overflow | .NaN, false)]     // The IR defines these results

using Core

// Compares random programs with their interpretation, in every register and calling variant.
#test
{
    const Sizes = [60, 30, 120, 60, 250]
    for seed in seedCount(200)
    {
        let size = Sizes[seed % Sizes.count]
        Swag.require(checkFuzz(seed, size), Format.toString("seed %, size %", seed, size).toString())
    }

    Swag.require(checkFuzz(5640, 60))
}
