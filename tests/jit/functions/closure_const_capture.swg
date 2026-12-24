#global private


// `const name` captures the address of a variable to read it: what the variable becomes later is seen, and a type that a copy
// refuses is right.

struct Texts
{
    count: u32
    drops: *u32
}

impl Texts
{
    mtd opDrop()
    {
        deref .drops += 1
    }

    mtd const total(more: u32)->u32 => .count + more
}

struct Holder
{
    inner: [3] u32
}

impl Holder
{
    mtd const second()->u32
    {
        let read = func|const cell = .inner[1]|()->u32 => cell
        return read()
    }
}

func readParam(value: u32)->u32
{
    let read = func|const value|()->u32 => value * 2
    return read()
}

func readStruct(texts: *const Texts)->u32
{
    let read = func|const texts|()->u32 => texts.total(3)
    return read()
}

#test
{
    var drops = 0_u32
    scope
    {
        var texts = Texts{1, ref drops}
        let read: func||()->u32 = func|const texts|()->u32 => texts.total(1)
        Swag.require(read() == 2)
        texts.count = 5
        Swag.require(read() == 6)
        Swag.require(readStruct(ref texts) == 8)
    }

    Swag.require(drops == 1)
}

#test
{
    // A constant variable has an address there.
    let value = readParam(4)
    let read  = func|const value|()->u32 => value + 1
    Swag.require(read() == 9)

    var count = 1_u32
    let both  = func|const count|()->u32 => count
    count = 3
    Swag.require(both() == 3)
    Swag.require(Holder{[1, 2, 3]}.second() == 2)
}

#test
{
    var values: [100] u32
    values[99] = 7
    let last = func|const values|()->u32 => values[99]
    values[99] = 8
    Swag.require(last() == 8)

    var found: [4] u32
    parallel for |const values, ref found| index in 4
    {
        found[index] = values[99] + cast(u32, index)
    }

    Swag.require(found == [8, 9, 10, 11])
}
