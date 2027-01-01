#global #[Swag.StrictSafety]

// A share is a part of the machine, and the least that the caller asks for when the part is smaller.
#test
{
    Swag.require(Hardware.processorShare(1) == Hardware.processorCount())
    Swag.require(Hardware.processorShare(1, 2) == Math.max(Hardware.processorCount() / 2, 1))
    Swag.require(Hardware.processorShare(100_000) == 100_000)

    let host = Swag.workPressure()
    Swag.require(Hardware.memoryShare(1, 4) == (host.memoryValid ? host.physicalBytes / 4 : 1))
    Swag.require(Hardware.memoryShare(Swag.U64.Max) == Swag.U64.Max)
    Swag.require(Hardware.memoryShare(1) == Hardware.memoryShare(1))
    Swag.require(Hardware.freeMemoryShare(1, 1) <= Hardware.memoryShare(1, 1))
    Swag.require(Hardware.freeMemoryShare(Swag.U64.Max) == Swag.U64.Max)
}

// Items stay within an index of 32 bits, whatever the memory.
#test
{
    Swag.require(Hardware.itemShare(1, 1, 1) <= Swag.U32.Max)
    Swag.require(Hardware.itemShare(7, Swag.U64.Max) == 7)
}
