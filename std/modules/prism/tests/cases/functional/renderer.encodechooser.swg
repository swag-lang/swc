#global private

using Core

const Large = 262144_u64    // A 2048 texture.
const Small = 1024_u64      // A 128 texture.

// Runs one decision and gives it the duration of the side it chose.
func run(chooser: *EncodeChooser, blocks, cpuNs, gpuNs: u64)->bool
{
    let choice = chooser.beginGpu(blocks)
    if choice.accepted
    {
        chooser.endGpu(blocks, choice.predicted, gpuNs)
        return true
    }

    chooser.addCpu(blocks, cpuNs)
    return false
}

#test
{
    var chooser: EncodeChooser
    Swag.require(not chooser.shouldOpen())
    chooser.addCpu(Large, 600_000_000)
    Swag.require(chooser.shouldOpen())
}

// Each size settles on its own faster side.
#test
{
    var chooser: EncodeChooser
    for _ in 8
    {
        discard run(ref chooser, Large, 10_000_000, 5_000_000)
        discard run(ref chooser, Small, 250_000, 500_000)
    }

    var large, small = 0
    for _ in 100
    {
        large += run(ref chooser, Large, 10_000_000, 5_000_000) ? 1 : 0
        small += run(ref chooser, Small, 250_000, 500_000) ? 1 : 0
    }

    // The slower side is only measured again.
    Swag.require(large >= 96)
    Swag.require(small <= 4)
}

// A side that becomes faster is found again.
#test
{
    var chooser: EncodeChooser
    for _ in 16
    {
        discard run(ref chooser, Large, 10_000_000, 20_000_000)
    }

    for _ in 600
    {
        discard run(ref chooser, Large, 10_000_000, 2_000_000)
    }

    Swag.require(run(ref chooser, Large, 10_000_000, 2_000_000))
}

// Encodes waiting for the device send the next one to the processor.
#test
{
    var chooser: EncodeChooser
    for _ in 8
    {
        discard run(ref chooser, Large, 10_000_000, 4_000_000)
    }

    let first  = chooser.beginGpu(Large)
    let second = chooser.beginGpu(Large)
    let third  = chooser.beginGpu(Large)
    Swag.require(first.accepted and second.accepted and not third.accepted)
    chooser.endGpu(Large, first.predicted)
    chooser.endGpu(Large, second.predicted)
    Swag.require(not chooser.queuedNs)
}
