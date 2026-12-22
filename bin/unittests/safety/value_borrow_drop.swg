#global private
// These fixtures exercise the guard itself, which the release preset leaves off.
#global #[Swag.Safety(.ValueBorrow, true)]

struct OwnedValue
{
    first:  u64
    second: u64
}

impl OwnedValue
{
    mtd opDrop()
    {
    }
}

// A destructor that leaves its own value borrowed ends storage a call still reads.
#test
{
    #[Swag.NoInline]
    func dropBorrow(value: OwnedValue, target: *OwnedValue)->u64
    {
        Swag.drop(target)     // swc-expected-error {{safety_err_runtime}}
        return value.first
    }

    func conflict()->u64
    {
        var value = OwnedValue{43, 47}
        return dropBorrow(value, ref value)
    }

    const result = #run conflict()
}

#test
{
    #[Swag.NoInline]
    func replaceBorrow(value: OwnedValue, target: *OwnedValue)->u64
    {
        deref target = OwnedValue{53, 59}     // swc-expected-error {{safety_err_runtime}}
        return value.first
    }

    func conflict()->u64
    {
        var value = OwnedValue{61, 67}
        return replaceBorrow(value, ref value)
    }

    const result = #run conflict()
}

// Another value of the same type can be dropped while this one is borrowed.
#test
{
    #[Swag.NoInline]
    func dropOther(value: OwnedValue, target: *OwnedValue)->u64
    {
        deref target = OwnedValue{71, 73}
        return value.first
    }

    var value = OwnedValue{79, 83}
    var other = OwnedValue{89, 97}
    Swag.require(dropOther(value, ref other) == 79 and other.first == 71)
}
