#global private

// Work owns what its closure took with '#move': it is released once, after the closure has run and before the work reads as done.

struct Item
{
    drops: maybe *Swag.AtomicValue!{s32}
    value: s32
}

impl Item
{
    mtd opDrop()
    {
        if .drops
        {
            discard .drops.add(1)
        }
    }
}

struct Refused {}

func refuse(value: s32) fail
{
    if value < 0
    {
        fail Refused{}
    }
}

#test
{
    var drops: Swag.AtomicValue!{s32}
    var total: Swag.AtomicValue!{s32}
    var group: Swag.TaskGroup

    // More children than the group holds in itself.
    for i in 300_s32
    {
        var item = Item{ref drops, i}
        if i % 2 == 0
        {
            group.spawn(func|#move item, ref total|()
            {
                item.value += 1
                discard total.add(item.value)
            })
        }
        else
        {
            group.spawn(func|#move item, ref total|() fail
            {
                try refuse(item.value)
                discard total.add(item.value)
            })
        }
    }

    assume group.join()
    Swag.require(total.load() == 300 * 299 / 2 + 150)
    Swag.require(drops.load() == 300)
}

// A child that fails releases what it owns.
#test
{
    var drops: Swag.AtomicValue!{s32}
    var group: Swag.TaskGroup
    var item     = Item{ref drops, -1}
    var isFailed = false
    group.spawn(func|#move item|() fail { try refuse(item.value) })
    catch group.join() { isFailed = true }
    Swag.require(isFailed)
    Swag.require(drops.load() == 1)
}

#test
{
    var drops: Swag.AtomicValue!{s32}
    var task:  Swag.Task!{s32}
    for i in 1_s32 to 3
    {
        var plain = Item{ref drops, i}
        task.submit(func|#move plain|()->s32
        {
            plain.value += 1
            return plain.value
        })
        Swag.require(assume task.take() == i + 1)
        var failing = Item{ref drops, i}
        task.submit(func|#move failing|()->s32 fail
        {
            try refuse(failing.value)
            return failing.value
        })
        Swag.require(assume task.take() == i)
        Swag.require(drops.load() == i * 2)

        // The next submission owns nothing.
        task.submit(func() => 4)
        Swag.require(assume task.take() == 4)
    }
}

#test
{
    var drops: Swag.AtomicValue!{s32}
    var work:  Swag.Work
    var runs:  Swag.AtomicValue!{s32}
    for i in 1_s32 to 3
    {
        var item = Item{ref drops, i}
        work.submit(func|#move item|() { item.value += 1 })
        work.wait()
        Swag.require(drops.load() == i)

        // Reusing the same unit for a borrowed closure must not release the previous capture again.
        work.submit(func|ref runs|() { discard runs.add(1) })
        work.wait()
        Swag.require(drops.load() == i and runs.load() == i)
    }
}

// The body moves what the work owns: this is released with its new owner, and not again with the work.
#test
{
    var drops: Swag.AtomicValue!{s32}
    var total: Swag.AtomicValue!{s32}
    var group: Swag.TaskGroup
    for i in 40_s32
    {
        var item = Item{ref drops, i}
        group.spawn(func|#move item, ref total|()
        {
            let taken = #move item
            discard total.add(taken.value)
        })
    }

    assume group.join()
    Swag.require(total.load() == 40 * 39 / 2)
    Swag.require(drops.load() == 40)
}
