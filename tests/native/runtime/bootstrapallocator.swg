#global private

using Swag

// Invalid alignments and sizes that overflow must be rejected before the host is called.
#test
{
    Swag.require(testBootstrapRoundedSize(1, 0) == 0)
    Swag.require(testBootstrapRoundedSize(1, 3) == 0)
    Swag.require(testBootstrapRoundedSize(Swag.U64.Max, 16) == 0)
    Swag.require(testBootstrapRoundedSize(Swag.U64.Max - 16, 16) == 0)
    Swag.require(testBootstrapRoundedSize(0, 1) == AllocatorHostCommitGranularity)
    Swag.require(testBootstrapRoundedSize(AllocatorHostCommitGranularity, 16) == 2 * AllocatorHostCommitGranularity)
}

// A real reservation honors alignments on both sides of the host commit granularity.
#test
{
    if Swag.jit()
    {
        return
    }

    for alignment in [1_u32, 16, 4096, 131072]
    {
        let block = testBootstrapAllocAligned(33, alignment)
        Swag.require(block != null)
        let bytes = cast([*] u8, block)
        Swag.require((cast(u64, bytes) & (alignment - 1)) == 0)
        bytes[0]  = 0x31
        bytes[32] = 0xA7
        Swag.require(bytes[0] == 0x31 and bytes[32] == 0xA7)
        testBootstrapFree(block)
    }
}
