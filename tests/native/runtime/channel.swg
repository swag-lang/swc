#global private

// A channel carries values from a task to another one, in their order, and waits when it is full.

struct Noted
{
    count: maybe *Swag.AtomicValue!{u32}
}

impl Noted
{
    mtd opDrop()
    {
        if let count = .count { count.add(1) }
        .count = null
    }
}

#test
{
    let (sender, receiver) = Swag.channel!{u32}(2)
    Swag.require(sender.isReady() and not receiver.isReady())
    expect sender.send(1)
    expect sender.send(2)
    Swag.require(not sender.isReady() and receiver.isReady())
    Swag.require((expect receiver.receive()) == 1)
    expect sender.send(3)
    Swag.require((expect receiver.receive()) == 2)
    Swag.require((expect receiver.receive()) == 3)
    Swag.require(not receiver.isReady())
}

// Each end waits for the other one. An executor has no thread of its own while the compiler runs the code.
#test
{
    if Swag.jit()
    {
        return
    }

    for places in 1 until 4
    {
        var (sender, receiver) = Swag.channel!{u64}(places)
        var task:     Swag.Task
        var executor: Swag.Executor
        executor.start()
        defer executor.close()
        task.submit(func|#move sender|() { for i in 5000_u32 { expect sender.send(i) } }, executor: ref executor)
        for i in 5000_u32
        {
            Swag.require((expect receiver.receive()) == i)
        }

        task.wait()
    }
}

// The end that sends closes the channel, once all was received.
#test
{
    var (sender, receiver) = Swag.channel!{u32}(4)
    scope
    {
        var own = #move sender
        expect own.send(1)
        expect own.send(2)
    }

    var sum      = 0_u32
    var isClosed = false
    while not isClosed
    {
        catch { sum += try receiver.receive() } as e { isClosed = e is Swag.ChannelClosed }
    }

    Swag.require(sum == 3 and receiver.isReady())
}

// The end that receives closes it too, even for who waits.
#test
{
    var (sender, receiver) = Swag.channel!{u32}(1)
    expect sender.send(1)
    var group: Swag.TaskGroup
    group.spawn(func|#move receiver|() { discard receiver.state })
    var isClosed = false
    while not isClosed
    {
        catch { try sender.send(2) } as e { isClosed = e is Swag.ChannelClosed }
    }

    expect group.join()
}

// Each value that nobody takes is released once.
#test
{
    var count: Swag.AtomicValue!{u32}
    scope
    {
        let (sender, receiver) = Swag.channel!{Noted}(3)
        expect sender.send({ref count})
        expect sender.send({ref count})
        discard expect receiver.receive()
        Swag.require(count.load() == 1)
        expect sender.send({ref count})
        expect sender.send({ref count})
        Swag.require(count.load() == 1)
    }

    Swag.require(count.load() == 4)
}
