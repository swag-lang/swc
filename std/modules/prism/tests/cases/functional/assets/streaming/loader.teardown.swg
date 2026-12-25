#global private

using Core, Swag

// Waits for the closer while an outstanding read or decode still owns the loader.
func waitForClosing(loader: *Streaming.Loader)
{
    Threading.waitUntil("the closer starts closing the loader", func|loader|()->bool
    {
        if not loader.mutex.tryLock()
        {
            return false
        }

        defer loader.mutex.unlock()
        return loader.closing
    })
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
        let finished      = ref closed
        let dependency    = loader.requestInto(desc, input, func|loader, publishingNow, finishPublish, publishDone, freedEarly, finished|()
        {
            if loader.isDrained()
            {
                freedEarly.raise()
            }

            publishingNow.signal()
            finishPublish.wait()

            // The closer cannot have finished while this publication runs.
            if expect finished.waitFor(0_ms)
            {
                freedEarly.raise()
            }

            publishDone.raise()
        })

        let decodingNow  = ref decoding
        let finishDecode = ref resumeDecode
        discard loader.request({after: [dependency], decode: func|decodingNow, finishDecode|(context: *Streaming.DecodeContext)
        {
            decodingNow.signal()
            finishDecode.wait()
            Swag.require(cast(string, context.dependency(0)) == "data")
        }})
        loader.release(dependency)
        decoding.wait()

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
        waitForClosing(loader)
        resumeDecode.signal()
        publishing.wait()
        resumePublish.signal()
        closer.wait()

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
    waitForClosing(loader)
    source.advance()
    closer.wait()
    Swag.require(releases.load() == 1 and cast(string, output[0 until output.count]) == "data")
}
