#global internal

// Chooses between the CPU and the GPU for one block encode, from the durations measured on this machine.
//
// Neither side is faster at every size, and the size where they meet depends on the adapter, on the
// processor and on what else runs: an integrated adapter may never win. Durations are kept per block
// and per size class, a power of two of the block count. Each side of a class is measured once, then
// the faster one takes it, and the other one is measured again from time to time.
//
// The owner serializes the calls.
struct EncodeChooser
{
    // Encoding time spent on the CPU before a device is worth opening. A device beside the one of a
    // renderer opens in about 100 ms; the first one of a process takes over a second, in the
    // background.
    const OpenAfterNs = 100_000_000_u64

    const RemeasureEvery = 32_u32
    const ClassCount     = 32

    cpuNs:   [ClassCount] f64   // Nanoseconds per block, zero until measured.
    gpuNs:   [ClassCount] f64
    choices: [ClassCount] u32

    cpuSpent: u64    // Nanoseconds of CPU encoding reported so far.
    queuedNs: u64    // Predicted time of the encodes the GPU has accepted and not finished.
    warm:     bool   // Whether the first GPU encode, which also creates its buffers, is behind.
}

impl EncodeChooser
{
    func classOf(blocks: u64)->u32
    {
        var result = 0_u32
        var left   = blocks
        while left > 1 and result < ClassCount - 1
        {
            left >>= 1
            result += 1
        }

        return result
    }

    mtd const shouldOpen()->bool => .cpuSpent >= OpenAfterNs

    // Whether the GPU should encode `blocks`. A true answer is followed by [[endGpu]].
    mtd beginGpu(blocks: u64)->struct {accepted: bool, predicted: u64}
    {
        let slot = classOf(blocks)
        .choices[slot] += 1
        let predicted = cast(u64, .gpuNs[slot] * cast(f64, blocks))

        var accepted = false
        if not .gpuNs[slot]
        {
            // Measure an unknown size while nothing waits for the device.
            accepted = not .queuedNs
        }
        else if .cpuNs[slot]
        {
            // The encodes ahead of this one count: a busy device can lose to an idle processor.
            accepted = cast(f64, .queuedNs + predicted) < .cpuNs[slot] * cast(f64, blocks)
            if not (.choices[slot] % RemeasureEvery)
            {
                accepted = not accepted and not .queuedNs
            }
        }

        if not accepted
        {
            return {false, 0}
        }

        .queuedNs += predicted
        return {true, predicted}
    }

    // Ends an encode accepted by [[beginGpu]]. A failed one passes no duration.
    mtd endGpu(blocks, predicted: u64, ns: u64 = 0)
    {
        .queuedNs -= predicted
        if not ns
        {
            return
        }

        if not .warm
        {
            .warm = true
            return
        }

        blend(ref .gpuNs[classOf(blocks)], cast(f64, ns) / cast(f64, blocks))
    }

    mtd addCpu(blocks, ns: u64)
    {
        .cpuSpent += ns
        blend(ref .cpuNs[classOf(blocks)], cast(f64, ns) / cast(f64, blocks))
    }

    private func blend(kept: *f64, sample: f64)
    {
        deref kept = deref kept ? deref kept + (sample - deref kept) / 4 : sample
    }
}
