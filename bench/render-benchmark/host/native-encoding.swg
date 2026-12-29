// Replays native command translation with a fixed number of available runtime workers.
#global private

using Core

const EncodingWarmup = 16_u32
const EncodingSamples = 100_u32
const EncodingThresholds: [3] u64 = [Swag.U64.Max, 1024, 0]

func replayEncoding(device: *Gpu.VulkanDevice, targets: [..] const Gpu.TargetHandle, commands: u32, reverse: bool) fail
{
    let gpu: Gpu.IDevice = device
    let count = cast(u32, targets.count)
    var records: [16] Gpu.CommandList
    var lists: Array!{*const Gpu.CommandList}
    var timings: [16] Gpu.ListTiming
    lists.reserve(count)
    for target, index in targets
    {
        let list = ref records[index]
        lists.add(list)
        list.beginPass(target, {})
        let share = commands / count + (index < commands % count ? 1 : 0)
        for command in share - 2
        {
            let edge = 1 + command % 4
            list.setScissor({width: edge, height: edge})
        }
        list.endPass()
    }

    for variant in EncodingThresholds.count
    {
        let mode = reverse ? EncodingThresholds.count - 1 - variant : variant
        let limit = EncodingThresholds[mode]
        Gpu.Diagnostics.setParallelEncodingThreshold(device, limit)
        let parallelCount = count > 1 and commands >= limit ? count : 0
        var previousParallel = device.stats().parallelLists
        for tick in EncodingWarmup + EncodingSamples
        {
            let start = Time.monotonicTicks()
            let ticket = try gpu.submit({lists: lists.toSlice(), timings: timings[0 until count]})
            let finish = Time.monotonicTicks()
            try gpu.wait(ticket)
            let translated = device.stats().parallelLists
            Swag.require(translated - previousParallel == parallelCount)
            previousParallel = translated
            if tick < EncodingWarmup
            {
                continue
            }

            var first = finish
            var last = start
            var longest = 0_u64
            for timing in timings[0 until count]
            {
                Swag.require(timing.begin >= start and timing.end >= timing.begin and timing.end <= finish)
                first = Math.min(first, timing.begin)
                last = Math.max(last, timing.end)
                longest = Math.max(longest, timing.ticks())
            }

            Console.printf("encoding sample % % % % % % % % %\n", count, commands, mode,
                           tick - EncodingWarmup, finish - start, first - start, last - first, longest, parallelCount)
        }
    }
}

#test
{
    let available = Swag.workerCount()
    let occupancy = Env.variable("PRISM_HOST_WORKER_OCCUPANCY")
    var held: u32
    switch occupancy.toString()
    {
    case "50": held = available / 2
    case "90": held = available * 9 / 10
    }

    var workers: Array!{*Swag.Work}
    var occupied: Swag.AtomicValue!{u32}
    var release: Sync.Event
    release.init(manual: true)
    var ready = Sync.Event.create()
    defer
    {
        release.signal()
        for work in workers
        {
            work.wait()
            Memory.delete(work)
        }
    }

    for _ in held
    {
        let work = Memory.new!{Swag.Work}()
        workers.add(work)
        work.submit(func|ref occupied, ref ready, ref release, held|()
        {
            if occupied.add(1) + 1 == held
            {
                ready.signal()
            }

            release.wait()
        })
    }

    if held
    {
        ready.wait()
    }

    let validation = Env.variable("SWAG_PRISM_VALIDATION") == "1"
    let device = expect Gpu.VulkanDevice.open({validation: validation, compileShaders: false, shaderFallbacks: false})
    defer Gpu.VulkanDevice.close(device)
    let gpu: Gpu.IDevice = device
    Console.printf("encoding adapter %\n", gpu.features().identity)
    Console.printf("encoding clock % workers % held % software % validation %\n", Time.monotonicFrequency(),
                   available, occupied.load(), cast(u32, device.usesSoftwareAdapter()), cast(u32, validation))
    var targets: [16] Gpu.TargetHandle
    defer for target in targets where target.isValid()
    {
        gpu.destroyTarget(target)
    }

    for ref target in targets
    {
        deref target = expect gpu.createTarget({width: 4, height: 4})
    }

    let reverse = Env.variable("PRISM_HOST_REPLAY_REVERSE") == "1"
    for lists in [1_u32, 4, 16]
    {
        for commands in [1023_u32, 1024, 1025, 8192]
        {
            expect replayEncoding(device, targets[0 until lists], commands, reverse)
        }
    }

    let stats = device.stats()
    Swag.require(not stats.validationMessages and not stats.stateMismatches and not stats.draws)
}
