#global private

// A read-only field reads from the 'impl' of an enum and of an interface, and only the 'impl' of
// its own type writes it: the access check must not take either block for a struct's.

enum AccessReader
{
    Count
}

impl AccessReader
{
    func peek(counter: AccessCounter)->s32 => counter.count
    func poke(counter: *AccessCounter)
    {
        counter.count = 1     // swc-expected-error {{sema_err_field_readonly}}
    }
}

interface AccessSource
{
    mtd fetch()->s32
}

struct AccessHolder
{
    counter: AccessCounter
}

impl AccessSource for AccessHolder
{
    mtd impl fetch()->s32 => .counter.count
}

#test
{
    var c: AccessCounter
    c.bump()
    Swag.require(AccessReader.peek(c) == 1)

    var holder: AccessHolder
    holder.counter.bump()
    Swag.require(holder.AccessSource.fetch() == 1)
}
