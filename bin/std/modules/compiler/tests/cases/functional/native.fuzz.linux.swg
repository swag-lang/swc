#global if #os == Swag.TargetOs.Linux
#global private

using Core

// Runs random programs as one native process, and those that trap one by one.
func checkBatch(batch: *ElfBatch, isPositionIndependent: bool)
{
    let directory = ElfDirectory.create()
    var options   = batch.finish()
    options.isPositionIndependent = isPositionIndependent
    let check = verifyModule(ref batch.module)
    Swag.require(check.isValid(), check.message.toString())
    let bytes   = expect buildNative(ref batch.module, options)
    let file    = directory.add("batch", bytes.toSlice())
    let process = expect Env.runProcess(file.toString())
    Swag.require(process.exitCode() == 0)

    // One more argument for each program that traps.
    var arguments: Array!{string}
    for i in Math.min(batch.traps.count, 8_u64)
    {
        arguments.add("x")
        let stopped = expect Env.runProcess(file.toString(), arguments.toSlice())
        Swag.require(stopped.exitCode() == cast(s32, TrapExit + batch.traps[i]))
    }
}

#test
{
    var batch: ElfBatch
    batch.begin()
    for seed in 60_u64
    {
        batch.addFuzz(seed, seed & 1 ? .Full : .None)
    }

    // Few programs trap, and these ones do.
    for seed in [114_u64, 151, 170]
    {
        batch.addFuzz(seed, seed & 1 ? .Full : .None)
    }

    Swag.require(batch.cases.count > 100 and batch.traps.count > 0)
    checkBatch(ref batch, false)
}

#test
{
    var batch: ElfBatch
    batch.begin()
    for seed in 60_u64
    {
        batch.addRandom(seed, seed & 1 ? .Full : .None)
    }

    Swag.require(batch.cases.count > 30)
    checkBatch(ref batch, true)
}

#test
{
    // The optimized program, its file and its image do not depend on the number of threads.
    var batch: ElfBatch
    batch.begin()
    for seed in 120_u64
    {
        batch.addFuzz(seed, .None)
        batch.addRandom(seed, .None)
    }

    let options = batch.finish()
    var alone   = batch.module
    optimizeModule(ref alone, .Full, workers: 1)
    let wanted = expect buildNative(ref alone, options, workers: 1)
    let placed = expect JitImage.make(ref alone, {guardsMemory: true})
    for workers in [2_u32, 3, 8]
    {
        var shared = batch.module
        optimizeModule(ref shared, .Full, workers)
        Swag.require(printModule(ref shared) == printModule(ref alone))
        let bytes = expect buildNative(ref shared, options, workers)
        Swag.require(bytes.toSlice() == wanted.toSlice())

        let image = expect JitImage.make(ref shared, {guardsMemory: true, workers: workers})
        Swag.require(image.code.toSlice() == placed.code.toSlice() and image.pool.toSlice() == placed.pool.toSlice())
        Swag.require(image.entries.toSlice() == placed.entries.toSlice() and image.sites.count == placed.sites.count)
    }
}
