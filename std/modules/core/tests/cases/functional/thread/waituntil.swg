#global private

#test
{
    var done:   Swag.AtomicFlag
    var thread: Threading.Thread
    expect thread.init(func|ref done|(_) { discard done.raise() })
    expect thread.start()
    Threading.waitUntil("the thread setting the flag", func|ref done|()->bool => done.isRaised())
    Threading.wait(ref thread)
}
