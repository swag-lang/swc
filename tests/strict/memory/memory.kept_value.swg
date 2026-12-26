#global #[Swag.StrictSafety]
#global private
using Core

// The signature of a generic function cannot name the fields of its argument. A clause that names an object of this type means the value: the
// object, and what its addresses show.

struct Record
{
    #[Swag.View]
    text:  maybe [..] const u64
    count: u64
}

func copyTo!{T}(target, source: *T)
    where target keeps source
{
    deref target = deref source
}

public func endsTheText()->u64
{
    var target: Record
    if true
    {
        var numbers: Array!{u64}
        numbers.add(1)
        var source = Record{text: numbers.toSlice()}
        copyTo(ref target, ref source)
    }

    let text = target.text     // swc-expected-error {{strict_err_ended_view}}
    return text ? text.count : 0
}

// Nothing says that the object itself is not kept, so the caller has to hold it too.
public func endsTheObject()->u64
{
    var target:  Record
    var numbers: Array!{u64}
    numbers.add(1)
    if true
    {
        var source = Record{text: numbers.toSlice()}
        copyTo(ref target, ref source)
    }

    let text = target.text     // swc-expected-error {{strict_err_ended_view}}
    return text ? text.count : 0
}
