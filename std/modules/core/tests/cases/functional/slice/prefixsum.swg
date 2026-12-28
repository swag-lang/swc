#global private

#test
{
    const Input: [4] u32 = [2, 0, 3, 5]
    var output: [4] u32
    var trace: Slice.PrefixSumTrace
    Swag.require((expect Slice.prefixSum(Input, output, trace: ref trace)) == 10)
    Swag.require(output[0] == 2 and output[1] == 2 and output[2] == 5 and output[3] == 10)
    Swag.require(trace.placement == .Cpu and trace.dispatches == 0)
    Swag.require((expect Slice.prefixSum(Input, output, .Exclusive, .Cpu)) == 10)
    Swag.require(output[0] == 0 and output[1] == 2 and output[2] == 2 and output[3] == 5)

    var inplace = Input
    Swag.require((expect Slice.prefixSum(inplace, inplace, .Exclusive)) == 10)
    Swag.require(inplace[0] == 0 and inplace[1] == 2 and inplace[2] == 2 and inplace[3] == 5)
    Swag.require((expect Slice.prefixSum(output[until 0], output[until 0], placement: .Gpu)) == 0)
}

#test
{
    var output: [3] u32 = [90, 91, 92]
    let overflow: [3] u32 = [Swag.U32.Max, 1, 0]
    for mode in [Slice.PrefixSumMode.Inclusive, .Exclusive]
    {
        requireError(try Slice.prefixSum(overflow, output, mode), Swag.ParallelComputeRangeError, "The prefix sum exceeds u32")
        Swag.require(output[0] == 90 and output[1] == 91 and output[2] == 92)
    }

    requireError(try Slice.prefixSum(output[until 2], output[1 to]), Errors.BadParameterError, "Prefix sum input and output partially overlap")
    requireError(try Slice.prefixSum(output[1 to], output[until 2]), Errors.BadParameterError, "Prefix sum input and output partially overlap")
    requireError(try Slice.prefixSum(overflow, output[until 2]), Errors.BadParameterError, "Prefix sum input and output lengths differ")
    requireError(try Slice.prefixSum(overflow, output, placement: .Gpu), Swag.ParallelComputeUnavailable,
                 "The program has no hardware prefix sum provider")
    Swag.require(output[0] == 90 and output[1] == 91 and output[2] == 92)
}
