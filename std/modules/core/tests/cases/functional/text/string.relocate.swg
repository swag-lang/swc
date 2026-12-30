#global #[Swag.StrictSafety]
#global private

using Swag

// A slot left behind by a '#relocate' shift is uninitialized, and lifecycle safety poisons it.
// Writing a String into it with '#nodrop #move' must move the bits, never go through the
// String 'opSet' overloads, which read the existing value of the target.
struct Vec!{T}
{
    #[Swag.View]
    buffer:   maybe [*] T
    count:    u64
    capacity: u64
}

impl Vec
{
    #[Swag.Trusted("The block has eight slots, and the test adds at most three values, each to the first free slot")]
    mtd push(value: #fwd T)
    {
        if not .buffer
        {
            .buffer   = cast([*] T, Memory.alloc(8 * #sizeof(T)))
            .capacity = 8
        }

        Swag.init(unwrap .buffer + .count, 1)
        .buffer![.count] = #nodrop #fwd value
        .count += 1
    }

    #[Swag.Trusted("The block has eight slots, and the test adds at most three values, so the shift stays in it and overwrites the free slot first")]
    mtd insertMoved(index: u64, value: #fwd T)
    {
        var staged: T = #fwd value
        .count += 1
        let buffer = unwrap .buffer
        for var idx = .count - 1; idx > index; idx -= 1
        {
            buffer[idx] = #relocate buffer[idx - 1]
        }

        buffer[index] = #nodrop #move staged
    }
}

#test
{
    var v: Vec!{String}
    v.push("one")
    v.push("two")
    v.insertMoved(0, "x")
    let b = unwrap v.buffer
    #[Swag.Trusted("The three slots hold the values that the calls above wrote")]
    {
        Swag.require(b[0] == "x" and b[1] == "one" and b[2] == "two")
    }
}
