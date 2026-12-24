#global private

// A closure owns what '#move' gives it: it keeps it from a call to the next one, and releases it once.

struct Item
{
    drops: maybe *s32
    value: s32
}

impl Item
{
    mtd opDrop()
    {
        if .drops
        {
            deref .drops += 1
        }
    }
}

// Knows its own address, as a type that needs `opPostMove` does.
struct Rooted
{
    own:   maybe *s32
    value: s32
}

impl Rooted
{
    mtd opDrop() {}
    mtd opPostMove() { .own = ref .value }
}

func run(work: #move Swag.MovedFunc!{func||(s32)->s32})->s32 => work(1) + work(2)

func make(item: #move Item)->Swag.MovedFunc!{func||()->s32}
{
    var own = #move item
    return func|#move own|()->s32
    {
        own.value += 1
        return own.value
    }
}

#test
{
    var drops = 0
    var item  = Item{ref drops, 10}
    scope
    {
        var work = func|#move item|()->s32
        {
            item.value += 1
            return item.value
        }

        Swag.require(work() == 11)
        Swag.require(work() == 12)
        var other = #move work
        Swag.require(other() == 13)
        Swag.require(drops == 0)
    }

    Swag.require(drops == 1)
}

// Its type comes from the parameter, and the end of the call releases what it owns.
#test
{
    var drops = 0
    var item  = Item{ref drops, 10}
    Swag.require(run(func|#move item|(x) => x + item.value) == 23)
    Swag.require(drops == 1)
}

// A closure that a function returns, with other captures around the one that moves.
#test
{
    var drops = 0
    scope
    {
        var work = make(Item{ref drops, 5})
        Swag.require(work() == 6)
        Swag.require(work() == 7)
    }

    Swag.require(drops == 1)
    var small = 3_u8
    var total = 0
    small += 1
    scope
    {
        var left  = Item{ref drops, 1}
        var right = Item{ref drops, 2}
        var work  = func|small, #move left, ref total, #move other = right|() { total += left.value * 10 + other.value + small }
        work()
        work()
    }

    Swag.require(total == 32)
    Swag.require(drops == 3)
}

// One that is never called releases what it owns too.
#test
{
    var drops = 0
    var item  = Item{ref drops, 1}
    scope
    {
        let work = func|#move item|()->s32 => item.value
        discard work
    }

    Swag.require(drops == 1)
}

// What a value does after a move is done each time that the closure moves.
#test
{
    var rooted = Rooted{null, 4}
    var work   = func|#move rooted|()->bool => rooted.own == ref rooted.value
    Swag.require(work())
    var other = #move work
    Swag.require(other())
}

// A value without a lifetime can be given too.
#test
{
    var values = [1, 2, 3]
    values[0] = 4
    let work = func|#move values|()->s32 => values[0] + values[2]
    Swag.require(work() == 7)
}

// The body can move what the closure owns: the next call finds an empty value, and nobody releases it twice.
#test
{
    var drops = 0
    var item  = Item{ref drops, 7}
    scope
    {
        let take = func|#move item|()->s32
        {
            let taken = #move item
            return taken.value
        }

        Swag.require(take() == 7)
        Swag.require(drops == 1)
        Swag.require(take() == 0)
    }

    Swag.require(drops == 1)
}
