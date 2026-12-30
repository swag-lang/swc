#global private

// A promise gives one value from a task to another one, and its end closes it.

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
    let (giver, receiver) = Swag.promise!{u32}()
    Swag.require(not receiver.isReady())
    giver.give(1)
    giver.give(2)
    Swag.require(receiver.isReady())
    Swag.require((expect receiver.wait()) == 1)
    Swag.require((catch receiver.wait() orelse 7) == 7)
}

// Another task gives it.
#test
{
    for i in 200_u32
    {
        let (giver, receiver) = Swag.promise!{u64}()
        var group: Swag.TaskGroup
        group.spawn(func|#move giver, i|() { giver.give(i) })
        Swag.require((expect receiver.wait()) == i)
        expect group.join()
    }
}

// A task that ends without giving it closes it.
#test
{
    let (giver, receiver) = Swag.promise!{u32}()
    var group: Swag.TaskGroup
    group.spawn(func|#move giver|() { discard giver.state })
    var isClosed = false
    catch { discard try receiver.wait() } as e { isClosed = e is Swag.PromiseClosed }
    Swag.require(isClosed)
    expect group.join()
}

// A value that nobody takes is released once.
#test
{
    var count: Swag.AtomicValue!{u32}
    scope
    {
        let (giver, receiver) = Swag.promise!{Noted}()
        giver.give({ref count})
    }

    Swag.require(count.load() == 1)
    scope
    {
        let (giver, receiver) = Swag.promise!{Noted}()
        giver.give({ref count})
        scope
        {
            let noted = expect receiver.wait()
            Swag.require(count.load() == 1)
        }

        Swag.require(count.load() == 2)
    }

    Swag.require(count.load() == 2)
}
