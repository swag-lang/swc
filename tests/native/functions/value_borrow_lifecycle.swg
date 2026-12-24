#global private

struct CopyCounter
{
    value:  u64
    target: maybe *u64
}

impl CopyCounter
{
    mtd opPostCopy() { .value += 1 }
}

#[Swag.NoInline]
func readWithCopy(value: CopyCounter)->u64
{
    let copy = value
    return value.value + copy.value
}

#[Swag.NoInline]
func invoke(value: CopyCounter, callback: func||()->u64)->u64
{
    return callback() + value.value
}

func copyLocal()->u64
{
    var source: CopyCounter = CopyCounter{value: 5}
    let copy = source
    return copy.value
}

#test
{
    var value: CopyCounter = CopyCounter{value: 3}
    Swag.require(readWithCopy(value) == 7)
    Swag.require(value.value == 3)
    Swag.require(invoke(value, ref copyLocal) == 9)
}

struct Destination
{
    value:  u64
    target: *CopyCounter
}

#[Swag.NoInline]
func updateDistinct(value: CopyCounter, destination: *Destination)->u64
{
    destination.value = 13
    return value.value
}

#test
{
    var value:       CopyCounter = CopyCounter{value: 11}
    var destination: Destination = Destination{target: ref value}
    let observed = updateDistinct(value, ref destination)
    Swag.require(observed == 11)
    Swag.require(destination.value == 13)
}
