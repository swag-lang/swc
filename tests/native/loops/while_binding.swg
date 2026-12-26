#global private

// Counts what a loop reads and ends.
struct WhileCounter
{
    left:  s32
    reads: s32
    drops: s32
}

struct WhileToken
{
    counter: maybe *WhileCounter
    value:   s32
}

impl WhileToken
{
    mtd opDrop()
    {
        if let counter = .counter
        {
            counter.drops += 1
        }
    }
}

struct WhileNode
{
    value: s32
    next:  maybe *WhileNode
}

func takeNumber(counter: *WhileCounter, storage: *s32)->maybe *s32
{
    counter.reads += 1
    if counter.left == 0
    {
        return null
    }

    counter.left  -= 1
    deref storage = counter.left
    return storage
}

func makeToken(counter: *WhileCounter)->WhileToken
{
    counter.reads += 1
    counter.left  -= 1
    return WhileToken{counter, counter.left}
}

// The value is read before each turn, and once more to end the loop.
#test
{
    var counter = WhileCounter{left: 4}
    var storage: s32
    var sum     = 0
    while let number = takeNumber(ref counter, ref storage)
    {
        sum += 10 + deref number
    }

    Swag.require(sum == 46)
    Swag.require(counter.reads == 5)
}

// A null value skips the condition, which can use the name.
#test
{
    var counter = WhileCounter{left: 6}
    var storage: s32
    var turns   = 0
    while let number = takeNumber(ref counter, ref storage) where deref number > 2
    {
        turns += 1
    }

    Swag.require(turns == 3)
    Swag.require(counter.reads == 4)

    turns = 0
    while let number = takeNumber(ref counter, ref storage) where deref number >= 0
    {
        turns += 1
    }

    Swag.require(turns == 2)
}

// A list is walked without a second test.
#test
{
    var last   = WhileNode{3, null}
    var middle = WhileNode{2, ref last}
    var first  = WhileNode{1, ref middle}
    var at: maybe *WhileNode = ref first
    var sum    = 0
    while let node = at
    {
        sum = sum * 10 + node.value
        at  = node.next
    }

    Swag.require(sum == 123)
    Swag.require(at == null)
}

// A name declared with 'var' belongs to one turn.
#test
{
    var total = 0
    var i     = 0
    while var step = i where step < 3
    {
        step  += 100
        total += step
        i     += 1
    }

    Swag.require(total == 303)
    Swag.require(i == 3)

    while const never = 0 where never > 0
    {
        Swag.require(false)
    }
}

// Each value ends with its turn, however the turn ends, and the one that ends the loop too.
#test
{
    var counter = WhileCounter{left: 8}
    var seen    = 0
    while let token = makeToken(ref counter) where token.value >= 0
    {
        Swag.require(counter.drops == counter.reads - 1)
        if token.value % 2 == 0
        {
            continue
        }

        seen += token.value
    }

    Swag.require(seen == 16)
    Swag.require(counter.reads == 9)
    Swag.require(counter.drops == 9)

    counter = WhileCounter{left: 8}
    while let token = makeToken(ref counter) where token.value >= 0
    {
        if token.value == 5
        {
            break
        }
    }

    Swag.require(counter.reads == 3)
    Swag.require(counter.drops == 3)
}

func firstNegative(counter: *WhileCounter)->s32
{
    while let token = makeToken(counter) where true
    {
        defer counter.left -= 1
        if token.value < 0
        {
            return token.value
        }
    }

    return 0
}

#test
{
    var counter = WhileCounter{left: 5}
    Swag.require(firstNegative(ref counter) == -2)
    Swag.require(counter.reads == 4)
    Swag.require(counter.drops == 4)
}

// The test of a type binds the value that it finds.
#test
{
    var one   = 1_s32
    var two   = 2_s32
    var other = 2_u32
    let values: [3] any = [one, two, other]
    var i     = 0
    var sum   = 0
    while values[i] is s32 as number
    {
        sum += deref number
        i   += 1
    }

    Swag.require(sum == 3)

    i = 0
    while values[i] is s32 as number where deref number < 2
    {
        i += 1
    }

    Swag.require(i == 1)
}

// 'break' and 'continue' act on the loop around them.
#test
{
    var outer = WhileCounter{left: 3}
    var place, other: s32
    var turns = 0
    while let number = takeNumber(ref outer, ref place)
    {
        var inner = WhileCounter{left: 10}
        while let item = takeNumber(ref inner, ref other)
        {
            if deref item > 7
            {
                continue
            }

            if deref item == 5
            {
                break
            }

            turns += 1 + deref number
        }
    }

    Swag.require(turns == 12)
}

// The names of two loops do not meet.
#test
{
    var counter = WhileCounter{left: 2}
    var storage: s32
    var sum     = 0
    while let value = takeNumber(ref counter, ref storage)
    {
        sum += deref value + 1
    }

    counter.left = 3
    while let value = takeNumber(ref counter, ref storage)
    {
        sum += deref value + 1
    }

    let value = 7
    Swag.require(sum + value == 16)
}
