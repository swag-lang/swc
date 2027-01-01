#global private
#global #[Swag.StrictSafety]

#test
{
    let complete = Swag.testProcCpuPressure(" 100 20 30 40 50 60 70 80 90000 80000")
    Swag.require(complete.cpuValid and complete.totalTicks == 450 and complete.idleTicks == 90)

    let partial = Swag.testProcCpuPressure("10\t20 30 40 50")
    Swag.require(not partial.cpuValid and partial.totalTicks == 150 and partial.idleTicks == 90)

    // Individually valid counters can still overflow when added together.
    let overflow = Swag.testProcCpuPressure("18446744073709551615 1 0 0 0 0 0 0")
    Swag.require(not overflow.cpuValid)
    let maximum = Swag.testProcCpuPressure("18446744073709551615 0 0 0 0 0 0 0")
    Swag.require(maximum.cpuValid and maximum.totalTicks == Swag.U64.Max)

    let malformed = Swag.testProcCpuPressure("1 2 3 4 5 6 7 8garbage")
    Swag.require(not malformed.cpuValid)
}

#test
{
    let complete = Swag.testProcMemoryPressure("MemAvailable: 256 kB\nMemTotal: 1024 kB\nCommitted_AS: 600 kB\nIgnored: 12 kB\nCommitLimit: 2048 kB")
    Swag.require(complete.memoryValid and
                 complete.physicalBytes == 1024 * 1024 and
                 complete.availableBytes == 256 * 1024)
    Swag.require(complete.commitBytes == 2048 * 1024 and complete.availableCommitBytes == 1448 * 1024)

    let invalid = Swag.testProcMemoryPressure("MemTotal: 18446744073709551616 kB\nMemAvailable:\n 256 kB\nCommitLimit: 2048 kB\nCommitted_AS: 4096 kB")
    Swag.require(not invalid.memoryValid and invalid.physicalBytes == 0 and invalid.availableBytes == 0)
    Swag.require(invalid.commitBytes == 2048 * 1024 and invalid.availableCommitBytes == 0)

    let malformed = Swag.testProcMemoryPressure("MemTotal: 1024oops kB\nMemAvailable: 256 kB\nCommitLimit: 2048 kB\nCommitted_AS: 600 kB")
    Swag.require(not malformed.memoryValid)
}
