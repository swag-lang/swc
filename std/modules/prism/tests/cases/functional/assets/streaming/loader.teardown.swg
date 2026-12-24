#global private

using Core, Swag

// Waits for the closer while an outstanding read or decode still owns the loader.
func waitForClosing(loader: *Streaming.Loader)->bool
{
    var timer: Time.Stopwatch
    timer.start()
    while timer.elapsedMilliseconds() < 5000
    {
        if loader.mutex.tryLock()
        {
            let closing = loader.closing
            loader.mutex.unlock()
            if closing
            {
                return true
            }
        }

        Threading.Thread.sleep(Time.Duration.fromMilliseconds(1))
    }

    return false
}

// The last decode still owns a borrowed dependency during publication. Closing the loader,
// including the abandon path used by scene replacement, must wait for that dependency to unwind.
#test
{
    if Swag.jit()
    {
        return
    }

    for abandon in [false, true]
    {
        var source: Streaming.MemorySource
        source.add("data", "data")
        var earlier, input: [4] u8
        var decoding, resumeDecode, publishing, resumePublish, closed: Sync.Event
        decoding.init()
        resumeDecode.init()
        publishing.init()
        resumePublish.init()
        closed.init()

        let loader = Memory.new!{Streaming.Loader}()
        deref loader = Streaming.Loader.create({})
        var closer: Threading.Thread
        var started = false
        defer
        {
            resumeDecode.signal()
            resumePublish.signal()
            if not started
            {
                Memory.delete(loader)
            }
            else if closer.isValid()
            {
                closer.wait()
            }
        }

        var published:    AtomicFlag
        var earlyCleanup: AtomicFlag
        let publishDone = ref published
        let freedEarly  = ref earlyCleanup
        let desc        = Streaming.RequestDesc{source: ref source, resource: "data", size: 4}
        discard loader.requestInto(desc, earlier, func|publishDone, freedEarly, abandon|()
        {
            if not abandon and not publishDone.isRaised()
            {
                freedEarly.raise()
            }
        })

        let publishingNow = ref publishing
        let finishPublish = ref resumePublish
        let dependency    = loader.requestInto(desc, input, func|loader, publishingNow, finishPublish, publishDone, freedEarly|()
        {
            if loader.isDrained()
            {
                freedEarly.raise()
            }

            publishingNow.signal()
            if expect finishPublish.waitFor(Time.Duration.fromMilliseconds(5000))
            {
                publishDone.raise()
            }
        })

        let decodingNow  = ref decoding
        let finishDecode = ref resumeDecode
        discard loader.request({after: [dependency], decode: func|decodingNow, finishDecode|(context: *Streaming.DecodeContext)
        {
            decodingNow.signal()
            let resumed = expect finishDecode.waitFor(Time.Duration.fromMilliseconds(5000))
            Swag.require(resumed and cast(string, context.dependency(0)) == "data")
        }})
        loader.release(dependency)
        let entered = expect decoding.waitFor(Time.Duration.fromMilliseconds(5000))
        Swag.require(entered)

        let finished = ref closed
        expect closer.init(func|loader, finished, abandon|(_: *const Threading.Thread)
        {
            if abandon
            {
                loader.abandon()
            }

            Memory.delete(loader)
            finished.signal()
        })
        expect closer.start()
        started = true
        let closing = waitForClosing(loader)
        resumeDecode.signal()
        let inPublication = expect publishing.waitFor(Time.Duration.fromMilliseconds(5000))
        let stoppedEarly  = expect closed.waitFor(Time.Duration.fromMilliseconds(50))
        resumePublish.signal()
        closer.wait()

        Swag.require(closing and inPublication and not stoppedEarly)
        Swag.require(published.isRaised() and not earlyCleanup.isRaised())
    }
}

// Manual I/O can finish after the closer starts waiting. It still reaches the borrowed destination
// and is harvested and released exactly once.
#test
{
    if Swag.jit()
    {
        return
    }

    var source: FakeSource
    source.add("data", "data")
    let loader = Memory.new!{Streaming.Loader}()
    deref loader = Streaming.Loader.create({manual: true})
    var closer:   Threading.Thread
    var started  = false
    var output:   [4] u8
    var releases: AtomicValue!{u32}
    let released = ref releases
    defer
    {
        source.flush()
        if not started
        {
            Memory.delete(loader)
        }
        else if closer.isValid()
        {
            closer.wait()
        }
    }

    discard loader.requestInto({source: ref source, resource: "data", size: 4}, output, func|released|() { released.add(1) })
    var delivered: Array!{Streaming.Request}
    loader.pump(ref delivered)
    Swag.require(source.heldCount() == 1)
    expect closer.init(func|loader|(_: *const Threading.Thread) { Memory.delete(loader) })
    expect closer.start()
    started = true
    let closing = waitForClosing(loader)
    source.advance()
    closer.wait()
    Swag.require(closing and releases.load() == 1 and cast(string, output[0 until output.count]) == "data")
}
