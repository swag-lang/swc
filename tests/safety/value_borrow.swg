#global private
// These fixtures exercise the guard itself, which the release preset leaves off.
#global #[Swag.Safety(.ValueBorrow, true)]

struct BorrowedValue
{
    first:  u64
    second: u64
}

#[Swag.NoInline]
func readAlongsideWrite(value: BorrowedValue, destination: *BorrowedValue)->u64
{
    destination.first = 29
    return value.first
}

#test
{
    var value  = BorrowedValue{11, 13}
    var other  = BorrowedValue{17, 19}
    let result = readAlongsideWrite(value, ref other)
    Swag.require(result == 11 and other.first == 29)
}

#test
{
    var value  = BorrowedValue{31, 37}
    let result = readAlongsideWrite(#copy value, ref value)
    Swag.require(result == 31 and value.first == 29)
}

#test
{
    #[Swag.NoInline]
    func mutateBorrow(value: BorrowedValue, destination: *BorrowedValue)->u64
    {
        destination.first = 41     // swc-expected-error {{safety_err_runtime}}
        return value.first
    }

    func conflict()->u64
    {
        var value = BorrowedValue{43, 47}
        return mutateBorrow(value, ref value)
    }

    const result = #run conflict()
}

#[Swag.Inline]
func inlineReadAlongsideWrite(value: BorrowedValue, destination: *BorrowedValue)->u64
{
    destination.first = 53
    return value.first
}

#test
{
    var value = BorrowedValue{59, 61}
    var other = BorrowedValue{67, 71}
    Swag.require(inlineReadAlongsideWrite(value, ref other) == 59)
    Swag.require(inlineReadAlongsideWrite(#copy value, ref value) == 59)
    Swag.require(value.first == 53 and other.first == 53)
}

#test
{
    #[Swag.Inline]
    func inlineConflict(value: BorrowedValue, destination: *BorrowedValue)->u64
    {
        destination.first = 73     // swc-expected-error {{safety_err_runtime}}
        return value.first
    }

    func conflict()->u64
    {
        var value = BorrowedValue{79, 83}
        return inlineConflict(value, ref value)
    }

    const result = #run conflict()
}

// The original Zig parent/field counterexample must fail during compile-time execution too.
#test
{
    struct Parent { item: BorrowedValue }
    #[Swag.NoInline]
    func mutate(parent: *Parent, item: BorrowedValue)->u64
    {
        parent.item.first = 0     // swc-expected-error {{safety_err_runtime}}
        return item.first
    }
    func conflict()->u64
    {
        var parent: Parent = Parent{item: BorrowedValue{first: 11}}
        return mutate(ref parent, parent.item)
    }
    const result = #run conflict()
}

#test
{
    #[Swag.NoInline]
    func write(target: *BorrowedValue)->u64
    {
        target.first = 0     // swc-expected-error {{safety_err_runtime}}
        return 1
    }
    #[Swag.NoInline]
    func read(value: BorrowedValue, extra: u64)->u64 => value.first + extra
    func conflict()->u64
    {
        var value: BorrowedValue = BorrowedValue{first: 13}
        return read(value, write(ref value))
    }
    const result = #run conflict()
}

#test
{
    #[Swag.NoInline]
    func mutate(value: BorrowedValue, target: *BorrowedValue)->u64
    {
        Swag.init(target)     // swc-expected-error {{safety_err_runtime}}
        return value.first
    }
    func conflict()->u64
    {
        var value: BorrowedValue = BorrowedValue{first: 17}
        return mutate(value, ref value)
    }
    const result = #run conflict()
}

#test
{
    #[Swag.NoInline]
    func mutate(value: BorrowedValue, target: *BorrowedValue)->u64
    {
        Swag.memset(target, 0, #sizeof(BorrowedValue))     // swc-expected-error {{safety_err_runtime}}
        return value.first
    }
    func conflict()->u64
    {
        var value: BorrowedValue = BorrowedValue{first: 19}
        return mutate(value, ref value)
    }
    const result = #run conflict()
}

#test
{
    #[Swag.NoInline]
    func mutate(value: BorrowedValue, target: *BorrowedValue)->u64
    {
        discard Swag.atomicExchange(ref target.first, 0)     // swc-expected-error {{safety_err_runtime}}
        return value.first
    }
    func conflict()->u64
    {
        var value: BorrowedValue = BorrowedValue{first: 23}
        return mutate(value, ref value)
    }
    const result = #run conflict()
}

#test
{
    #[Swag.NoInline]
    func mutate(value: BorrowedValue, bits: u64)->u64
    {
        deref cast(*u64, bits) = 0     // swc-expected-error {{safety_err_runtime}}
        return value.first
    }
    func conflict()->u64
    {
        var value: BorrowedValue = BorrowedValue{first: 29}
        return mutate(value, cast(u64, ref value))
    }
    const result = #run conflict()
}

// A loop that calls nothing reads the extent of the open borrows once, before it starts:
// nothing inside it can open or close one. Its writes are still checked against them.
#[Swag.NoInline]
func fillAlongside(value: BorrowedValue, destination: [*] u64, count: u64)->u64
{
    for i in count
    {
        destination[i] = i + 1
    }
    return value.second
}

#test
{
    var value  = BorrowedValue{67, 71}
    var other: [4] u64
    let result = fillAlongside(value, ref other[0], 4)
    Swag.require(result == 71 and other[3] == 4)
}

#test
{
    #[Swag.NoInline]
    func fillIntoBorrow(value: BorrowedValue, destination: [*] u64, count: u64)->u64
    {
        for i in count
        {
            destination[i] = i     // swc-expected-error {{safety_err_runtime}}
        }
        return value.second
    }

    func conflict()->u64
    {
        var value = BorrowedValue{73, 79}
        return fillIntoBorrow(value, cast([*] u64, ref value), 2)
    }

    const result = #run conflict()
}
