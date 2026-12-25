#global private

#test
{
    var polls = 0_u32
    Threading.waitUntil("the third poll", func|ref polls|()->bool
    {
        polls += 1
        return polls == 3
    })

    Swag.require(polls == 3)
}

#test
{
    var done:   Swag.AtomicFlag
    var thread: Threading.Thread
    expect thread.init(func|ref done|(_) { discard done.raise() })
    expect thread.start()
    Threading.waitUntil("the thread setting the flag", func|ref done|()->bool => done.isRaised())
    Threading.wait(ref thread)
}
