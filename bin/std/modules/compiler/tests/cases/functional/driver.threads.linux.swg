#global if #os == Swag.TargetOs.Linux
#global private

using Core

// Runs a source in memory, then as a program of its own, in both configurations.
//
// One program after another also shows that the runtime of the first one leaves nothing in the process.
private func expectEverywhere(source, expected: string)
{
    var work: DriverWorkspace
    work.add("a.swg", source)
    for configuration in ["devmode", "release"]
    {
        let ended = String.join("", expected, "exit 0\n")
        work.require(Format.toString("run -f a.swg -bc % -e jit -s", configuration), ended.toString())
        work.require(Format.toString("run -f a.swg -bc % -e native -od out -s", configuration), ended.toString())
    }
}

// The scheduler of the runtime spreads a loop over threads, which each have their own context.
#test
{
    const Source = #raw """
        var g_Lock:  Swag.Mutex
        var g_Seen:  [64] u64
        var g_Count: u32

        #[Swag.NoInline]
        func work(start: u64)->u64
        {
            var x = start
            for 200_000
            {
                x = x * #wrap 6364136223846793005_u64 + #wrap 1442695040888963407_u64
            }

            return x
        }

        #main
        {
            var sum, made: Swag.AtomicValue!{u64}
            Swag.setWorkerCount(3)
            parallel for|ref sum, ref made| i in 1_000
            {
                discard sum.add(i)
                discard made.add(work(i) & 1)
                let here = cast(u64, Swag.getContext())
                Swag.scopedLock(ref g_Lock)
                var isKnown = false
                for k in g_Count
                {
                    isKnown = isKnown or g_Seen[k] == here
                }

                if not isKnown and g_Count < 64
                {
                    g_Seen[g_Count] =  here
                    g_Count         += 1
                }
            }

            Swag.print(sum.load(), " ", made.load() <= 1000, " ", g_Count > 1, " ", g_Count <= 4, "\n")
        }
        """
    expectEverywhere(Source, "499500 true true true\n")
}

// Tasks, groups, executors and conditions, with an error that crosses threads.
#test
{
    const Source = #raw """
        struct Wrong { code: u32 }

        struct Signal
        {
            mutex:  Swag.Mutex
            ready:  Swag.Condition
            raised: bool
        }

        #main
        {
            var task: Swag.Task!{u64}
            task.submit(func()->u64 => 6 * 7)
            Swag.print(expect task.take(), " ")

            var bad: Swag.Task!{u64}
            bad.submit(func()->u64 fail { fail Wrong{3} })
            var failure: Swag.Error
            discard catch bad.take() into failure
            Swag.print(failure.value() is Wrong, " ")

            var count: Swag.AtomicValue!{u32}
            var group: Swag.TaskGroup
            for 20
            {
                group.spawn(func|ref count|() { discard count.add(1) })
            }

            expect group.join()
            Swag.print(count.load(), " ")

            var signal: Signal
            var single: Swag.Task
            var runner: Swag.Executor
            runner.start()
            single.submit(func|ref signal|()
            {
                signal.mutex.lock()
                signal.raised = true
                signal.mutex.unlock()
                signal.ready.wakeAll()
            }, executor: ref runner)
            signal.mutex.lock()
            while not signal.raised
            {
                signal.ready.wait(ref signal.mutex)
            }

            signal.mutex.unlock()
            single.wait()
            runner.close()
            Swag.print(signal.raised, "\n")
        }
        """
    expectEverywhere(Source, "42 true 20 true\n")
}

// A panic goes back to who catches it, and the runtime gives its views over a range.
#test
{
    const Source = #raw """
        #[Swag.NoInline]
        func check(x: u64)->u64
        {
            if x == 3
            {
                Swag.panic("three", #curlocation)
            }

            return x
        }

        #main
        {
            let caught = Swag.catchPanic(func() { discard check(3) })
            Swag.print(caught.raised, " ", caught.message(), " ")
            let values = [1, 2, 3]
            for value, index in (Swag.makeSlice(ref values[0], 3)).reversed()
            {
                Swag.print(value, index, " ")
            }

            Swag.print("\n")
        }
        """
    expectEverywhere(Source, "true three 32 21 10 \n")
}
