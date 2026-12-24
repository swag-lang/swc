#global private
#global if #os == Swag.TargetOs.Linux

using Swag

// The Linux host records its reservations in a treap ordered by address. Releasing them oldest
// first used to walk a list of every live reservation, which made freeing N blocks quadratic. The
// treap must stay shallow whatever the order, and every lookup must still name its reservation.

const ReservationCount = 4096_u64
const ReservationSize  = 2 * AllocatorHostCommitGranularity

// A list or an unbalanced tree would be thousands of records deep here; a treap of this size is
// about 25 deep, and this bound is far out of reach of its random variation.
const HeightBound = 64_u32

func requireShallow(baseHeight: u32)
{
    Swag.require(allocatorHostRegistryHeight() <= baseHeight + HeightBound)
}

#test
{
    let baseHeight = allocatorHostRegistryHeight()
    var reservations: [ReservationCount] u64
    for index in ReservationCount
    {
        let reservation = allocatorOsReserve(ReservationSize)
        Swag.require(reservation != null)
        let address = cast(u64, reservation)
        Swag.require(allocatorOsCommit(address, AllocatorHostCommitGranularity))
        reservations[index] = address
    }

    requireShallow(baseHeight)

    // A reservation is named from its first and last byte while its first page is committed, and
    // from nowhere once that page is decommitted.
    for address in reservations
    {
        Swag.require(allocatorHostAllocationBase(address) == address)
        Swag.require(allocatorHostAllocationBase(address + ReservationSize - 1) == address)
        allocatorOsDecommit(address, AllocatorHostCommitGranularity)
        Swag.require(allocatorHostAllocationBase(address) == 0)
    }

    // Oldest first, the order that walked the whole list on every release.
    let survivor = reservations[ReservationCount - 1]
    Swag.require(allocatorOsCommit(survivor, AllocatorHostCommitGranularity))
    for index in ReservationCount - 1
    {
        allocatorHostPageRelease(cast(*void, reservations[index]), ReservationSize, 0)
        if index % 512 == 0
        {
            requireShallow(baseHeight)
            Swag.require(allocatorHostAllocationBase(survivor + AllocatorHostCommitGranularity) == survivor)
        }
    }

    allocatorOsDecommit(survivor, AllocatorHostCommitGranularity)
    allocatorHostPageRelease(cast(*void, survivor), ReservationSize, 0)
    Swag.require(allocatorHostRegistryHeight() <= baseHeight + 1)
}
