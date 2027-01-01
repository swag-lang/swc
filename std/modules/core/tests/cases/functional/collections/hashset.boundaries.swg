using Swag

// A key read from the set itself can be added back while the set grows.
#test
{
    var s: HashSet!{String}
    discard s.add("a key long enough to live outside the inline storage")
    for i in 100
    {
        for k in s
        {
            discard s.add(k)
            break
        }

        discard s.add(Format.toString("key %", i))
    }

    Swag.require(s.count == 101 and s.contains("a key long enough to live outside the inline storage"))
}
