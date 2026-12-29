#global private
#global #[Swag.StrictSafety]

using Core

// A tighter table must leave its unused share available for the others. All capacities
// include the reserved zero, and unavailable tables receive no capacity.
#test
{
    let limits: [DescriptorTableCount] u32 = [8, 2, 8, 0, 0]
    let sizes = chooseVulkanDescriptorTableSizes(limits, 14)
    Console.printf("asymmetric table sizes: % / % / %\n", sizes[0], sizes[1], sizes[2])
    Swag.require(sizes[0] == 6 and sizes[1] == 2 and sizes[2] == 6 and not sizes[3] and not sizes[4])
}

// Keep the total and individual caps with both optional tables enabled or absent.
#test
{
    const Cap = 16_384_u32
    let four: [DescriptorTableCount] u32 = [Cap, Cap, Cap, Cap, 0]
    let five: [DescriptorTableCount] u32 = [Cap, Cap, Cap, Cap, Cap]
    let limited: [DescriptorTableCount] u32 = [Cap, 1024, Cap, Cap, Cap]
    let sizedFour = chooseVulkanDescriptorTableSizes(four, 65_536)
    let sizedFive = chooseVulkanDescriptorTableSizes(five, 65_536)
    let sizedLimited = chooseVulkanDescriptorTableSizes(limited, 65_536)
    let small = chooseVulkanDescriptorTableSizes(limited, 5)
    Swag.require(sizedFour[0] == Cap and sizedFour[1] == Cap and sizedFour[2] == Cap and sizedFour[3] == Cap and not sizedFour[4])
    Swag.require(sizedFive[0] == 13_108 and sizedFive[4] == 13_107)
    Swag.require(sizedLimited[0] == 16_128 and sizedLimited[1] == 1024 and sizedLimited[4] == 16_128)
    for size in small
    {
        Swag.require(size == 1)
    }
}
