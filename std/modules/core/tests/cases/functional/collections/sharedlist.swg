#global #[Swag.StrictSafety]
#global private

using Swag

struct SharedListWord
{
    text: String
}

// The elements keep their address and their order while the list grows.
#test
{
    var list: SharedList!{SharedListWord}
    Swag.require(list.isEmpty())
    let first = list.add({String.from("first")})
    for index in 1000
    {
        list.add({Format.toString("word %", index)})
    }

    Swag.require(list.count() == 1001)
    Swag.require(first == list.at(0) and first.text == "first")
    var seen: u64
    for word, index in list where index != 0
    {
        Swag.require(word.text == Format.toString("word %", index - 1))
        seen += 1
    }

    Swag.require(seen == 1000)
}

// Nothing comes from the allocator of the context, and everything goes back to the one of the list.
#test
{
    var allocator: Swag.Allocator
    allocator.setup()
    defer allocator.releaseAll()

    let baseline = allocator.stats().countAlloc
    var list:    SharedList!{u64}
    var backing: Swag.IAllocator
    #[Swag.Trusted("The allocator is a local of this test: its release runs after what it gave is dropped")]
    {
        backing = ref allocator
    }

    Memory.withAllocator(backing)
    {
        list.add(12)
    }

    Swag.require(allocator.stats().countAlloc == baseline and deref list.at(0) == 12)
    scope
    {
        var own: SharedList!{u64}
        #[Swag.Trusted("The allocator is a local of this test: its release runs after what it gave is dropped")]
        {
            own.allocator = ref allocator
        }

        for index in 100_u64
        {
            own.add(index)
        }

        Swag.require(allocator.stats().countAlloc == baseline + 4)
    }

    Swag.require(allocator.stats().countAlloc == baseline)
}

struct SharedListLoad
{
    list:    SharedList!{SharedListWord}
    added:   AtomicValue!{u64}
    isWrong: AtomicFlag
}

// Threads that add the same words leave each one once, and readers only see whole elements.
#test
{
    const Words = 500_u64
    var load: SharedListLoad
    parallel for |ref load| _ in 8_u64
    {
        for index in Words
        {
            var text = Format.toString("a word longer than the inline storage of a string %", index)
            if load.list.addOnce({text}, func|ref text|(item) => item.text == text)
            {
                load.added.add(1)
            }

            for word in load.list where not Utf8.startsWith(word.text, "a word longer")
            {
                load.isWrong.raise()
            }
        }
    }

    Swag.require(not load.isWrong.isRaised())
    Swag.require(load.added.load() == Words and load.list.count() == Words)
}
