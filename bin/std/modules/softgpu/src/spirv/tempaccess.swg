#global public
#global namespace Spirv

using Swag, Core

// TEMP: removed when the hardening branch brings the public interface accessors.
//
// What a fragment shader asks of the rasterizer.
struct FragmentTraits
{
    public
    {
        varyingCount:       u32
        flatMask:           u32
        noPerspectiveMask:  u32
        centroidMask:       u32
        writesDepth:        bool
        writesSampleMask:   bool
        discards:           bool
        earlyFragmentTests: bool
        perSample:          bool
    }
}

// TEMP: returns the traits of a fragment entry point.
func fragmentTraits(entry: *const EntryPoint)->FragmentTraits
{
    var result: FragmentTraits
    result.writesDepth        = entry.writesDepth
    result.writesSampleMask   = entry.usesSampleMask
    result.discards           = entry.discards
    result.earlyFragmentTests = entry.earlyFragmentTests
    for ref leaf in entry.leaves where not leaf.output and leaf.builtIn == NoValue
    {
        if leaf.location >= 16
        {
            continue
        }

        result.varyingCount = Math.max(result.varyingCount, leaf.location + 1)
        let bit = 1_u32 << leaf.location
        if leaf.flat { result.flatMask |= bit }
        if leaf.noPerspective { result.noPerspectiveMask |= bit }
        if leaf.centroid { result.centroidMask |= bit }
    }

    return result
}
