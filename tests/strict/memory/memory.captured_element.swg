#global #[Swag.StrictSafety]
#global public
using Core

// A function given to another one ends an element of an array that it captured: the array of the caller ends, and no other one.

private func each(count: u64, body: func||(u64))
{
    for i in count
    {
        body(i)
    }
}

func fill(parts: *[4] Array!{u8})
    where ends parts
{
    each(4, func|parts|(index) { (deref parts)[index].clear(); })
}

func other(given: *[4] Array!{u8})->u64
{
    var parts: [4] Array!{u8}
    let bytes = (deref given)[0].toSlice()
    fill(ref parts)
    return bytes.count
}

func afterFill()->u64
{
    var parts: [4] Array!{u8}
    let bytes = parts[0].toSlice()
    fill(ref parts)
    return bytes.count     // swc-expected-error {{strict_err_ended_view}}
}

func inFunction()->u64
{
    var parts: [4] Array!{u8}
    let bytes = parts[1].toSlice()
    let clear = func|ref parts|(index: u64) { parts[index].clear(); }
    clear(1)
    return bytes.count     // swc-expected-error {{strict_err_ended_view}}
}

// The address of the array is not the array that the closure ends a part of.
func throughEach(parts: *[4] Array!{u8})->u64
    where ends parts
{
    let bytes = (deref parts)[1].toSlice()
    each(4, func|parts|(index) { (deref parts)[index].clear(); })
    return bytes.count     // swc-expected-error {{strict_err_ended_view}}
}
