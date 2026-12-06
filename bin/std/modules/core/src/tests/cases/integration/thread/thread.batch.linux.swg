#global if #command == Swag.CompilerCommand.Test and #os == Swag.TargetOs.Linux
#global private

const LinuxBatchThreadCount = 65_u64

func linuxBatchThreadBody(thread: *const Threading.Thread)
{
    let completed = cast(*Swag.AtomicValue!{u32}, unwrap thread.userParam)
    discard completed.add(1)
}

func linuxBatchDelayedThreadBody(thread: *const Threading.Thread)
{
    Threading.Thread.sleep(100_ms)
    linuxBatchThreadBody(thread)
}

#[Swag.TestTag("stress.thread")]
#test
{
    Swag.require(not Swag.jit(), "run the native wait batch with --no-test-jit")
    var completed: Swag.AtomicValue!{u32}
    var threads:   [LinuxBatchThreadCount] Threading.Thread
    for i in LinuxBatchThreadCount
    {
        let body = i + 1 == LinuxBatchThreadCount ? ref linuxBatchDelayedThreadBody : ref linuxBatchThreadBody
        expect threads[i].init(body, ref completed)
    }

    for ref thread in threads
    {
        expect thread.start()
    }

    // The last thread lies beyond the 64-handle native batch and finishes after the first batch.
    Threading.wait(ref threads[0], ref threads[1], ref threads[2], ref threads[3], ref threads[4], ref threads[5], ref threads[6], ref threads[7], ref threads[8], ref threads[9], ref threads[10], ref threads[11], ref threads[12], ref threads[13], ref threads[14], ref threads[15], ref threads[16], ref threads[17], ref threads[18], ref threads[19], ref threads[20], ref threads[21], ref threads[22], ref threads[23], ref threads[24], ref threads[25], ref threads[26], ref threads[27], ref threads[28], ref threads[29], ref threads[30], ref threads[31], ref threads[32], ref threads[33], ref threads[34], ref threads[35], ref threads[36], ref threads[37], ref threads[38], ref threads[39], ref threads[40], ref threads[41], ref threads[42], ref threads[43], ref threads[44], ref threads[45], ref threads[46], ref threads[47], ref threads[48], ref threads[49], ref threads[50], ref threads[51], ref threads[52], ref threads[53], ref threads[54], ref threads[55], ref threads[56], ref threads[57], ref threads[58], ref threads[59], ref threads[60], ref threads[61], ref threads[62], ref threads[63], ref threads[64])
    Swag.require(completed.load() == LinuxBatchThreadCount)
    for ref thread in threads
    {
        Swag.require(not thread.isValid())
    }
}
