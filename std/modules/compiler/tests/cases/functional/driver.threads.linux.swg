#global if #os == Swag.TargetOs.Linux
#global private

using Core

// Runs a source in memory, then as a program of its own, in both configurations.
//
// One program after another also shows that the runtime of the first one leaves nothing in the process.
private func expectEverywhere(source, expected: string)
{
    // The programs inherit this limit, which would change what they print.
    const Limit = "SWAG_RUNTIME_THREADS"
    let limit = Env.variable(Limit)
    expect Env.removeVariable(Limit)
    defer if not limit.isEmpty()
    {
        expect Env.setVariable(Limit, limit)
    }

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

// What stops a program goes to who catches it, with its text and its place, and the program goes on.
#test
{
    const Source = #raw """
        #[Swag.NoInline, Swag.Safety(.BoundCheck, true)]
        func at(values: [..] const s32, i: u64)->s32 => values[i]
        #[Swag.NoInline, Swag.Safety(.Math, true)]
        func divide(a, b: s32)->s32 => a / b
        #[Swag.NoInline, Swag.Safety(.Overflow, true)]
        func add(a, b: s32)->s32 => a + b

        func say(caught: Swag.CaughtPanic)
        {
            Swag.print(caught.raised, " ", caught.message(), " ", caught.loc.lineStart, "\n")
        }

        #[Swag.Safety(.Assert, true)]
        #main
        {
            say(Swag.catchPanic(func() { Swag.assert(false, "known text") }))
            say(Swag.catchPanic(func() { Swag.assert(false) }))
            say(Swag.catchPanic(func() { discard at([1, 2], 7) }))
            say(Swag.catchPanic(func() { discard divide(1, 0) }))
            say(Swag.catchPanic(func() { discard add(Swag.S32.Max, 1) }))
            var count = 0
            say(Swag.catchPanic(func|ref count|()
            {
                let texts = ["zero", "one"]
                count = 1
                Swag.assert(false, texts[count])
            }))
            say(Swag.catchPanic(func|ref count|() { count = 5 }))
            Swag.print(count, "\n")
        }
        """
    const Expected = "true known text 17\ntrue assertion does not hold 18\ntrue index 7 is outside the collection of length 2 3\ntrue division by zero 5\ntrue integer overflow 7\ntrue one 27\nfalse  0\n5\n"
    expectEverywhere(Source, Expected)
}

// Each text is found in its own record, and each place in its own source.
#test
{
    const Source = #raw """
        #[Swag.NoInline] func first(k: s32) { Swag.require(k < 5, "first text") }
        #[Swag.NoInline] func second(k: s32) { Swag.require(k < 5, "second text") }
        #[Swag.NoInline] func third(k: s32) { Swag.require(k < 5, "third text") }

        #main
        {
            for item in [ref third, ref first, ref second]
            {
                let caught = Swag.catchPanic(func|item|() { item(33) })
                Swag.print(caught.message(), " ", caught.loc.lineStart, "\n")
            }
        }
        """
    expectEverywhere(Source, "third text 4\nfirst text 2\nsecond text 3\n")
}

// An error that leaves a thread, or that is kept for later, has its texts with it.
#test
{
    const Source = #raw """
        struct Bad
        {
            using base: Swag.BaseError
            k: s32
        }

        // Every worker writes the same text here.
        var g_Text: [40] u8

        #[Swag.NoInline]
        func work() fail
        {
            let source = "the text of the worker"
            for c, i in source { g_Text[i] = c }
            fail Bad{{Swag.makeString(ref g_Text[0], source.count)}, 7}
        }

        #main
        {
            catch parallel for 300 { try work() } as e
            {
                let bad = expect cast(Bad, e)
                Swag.print(bad.message, " ", bad.k, "\n")
            }

            var saved: Swag.Error
            catch work() as e { saved.capture(e) }
            g_Text[0] = 'x'
            catch { fail Bad{{"another one"}, 1} }
            let error = saved.value()
            Swag.print((expect cast(Bad, error)).message, "\n")
        }
        """
    expectEverywhere(Source, "the text of the worker 7\nthe text of the worker\n")
}

// The copies of a captured error share it: it is dropped once, by the last owner.
#test
{
    const Source = #raw """
        var g_Drops: u32

        struct Failure
        {
            using base: Swag.BaseError
            copies:     u32
        }

        impl Failure
        {
            mtd opPostCopy() { .copies += 1 }
            mtd opDrop() { g_Drops += 1 }
        }

        func stop(text: string) fail { fail Failure{base: Swag.BaseError{text}} }

        #main
        {
            var first, second: Swag.Error
            catch stop("kept") as e { first.capture(e) }
            let before = g_Drops
            second = first
            first.reset()
            Swag.print(first.isEmpty(), " ", g_Drops == before, " ")
            if second.value() is Failure as found
            {
                Swag.print(found.message, " ", found.copies, " ")
            }

            catch second.raise() as again
            {
                Swag.print((expect cast(Failure, again)).message, " ")
            }

            let last = g_Drops
            second.reset()
            Swag.print(g_Drops - last, "\n")
        }
        """
    expectEverywhere(Source, "true true kept 2 kept 1\n")
}

// The runtime does not call the macros and the methods of a program that have the names of its own functions.
#test
{
    const Source = #raw """
        #[Swag.Mixin] func unlinkReady(a: s32) { }

        struct Mine { shards: s32 }
        impl Mine
        {
            mtd sub(n: s32)   { .shards -= n }
            mtd store(n: s32) { .shards = n }
            mtd lock()        { .shards = 0 }
        }

        #main
        {
            var total: Swag.AtomicValue!{u64}
            var mine:  Mine
            mine.sub(1)
            mine.store(2)
            mine.lock()
            parallel for|ref total| i in 100 { discard total.add(i) }
            Swag.print(total.load(), "\n")
        }
        """
    var work: DriverWorkspace
    work.add("names.swg", Source)
    work.require("run -f names.swg --silent", "4950\nexit 0\n")
}
