#global #[Swag.StrictSafety]
#global private
using Core

// What a view kept in one element of a block shows, when another element or another place names it. The elements are not told apart: what is
// known of one is known of all, so a value given to one element repairs none.

struct Record
{
    #[Swag.View]
    text: string
}

struct Two
{
    first:  Record
    second: Record
}

// Wrong: an element after the first one, by a constant place.
func afterFirst()->u8
{
    var a = String.from("a")
    var own: Array!{Record}
    own.add({text: ""})
    own.add({text: ""})
    let s = own.toSlice()
    s[1].text = a.toString()
    a         = String.from("other")
    return s[1].text[0]     // swc-expected-error {{strict_err_ended_view}}
}

// Wrong: the element that received the view is not known.
func byIndex(i: u64)->u8
{
    var a = String.from("a")
    var own: Array!{Record}
    own.add({text: ""})
    own.add({text: ""})
    let s = own.toSlice()
    s[i].text = a.toString()
    a         = String.from("other")
    return s[1].text[0]     // swc-expected-error {{strict_err_ended_view}}
}

// Wrong: the elements are the views themselves.
func ofStrings()->u8
{
    var a = String.from("a")
    var own: Array!{string}
    own.add("")
    own.add("")
    let s = own.toSlice()
    s[1] = a.toString()
    a    = String.from("other")
    return s[1][0]     // swc-expected-error {{strict_err_ended_view}}
}

// Wrong: through the address of the element.
func byAddress()->u8
{
    var a = String.from("a")
    var own: Array!{Record}
    own.add({text: ""})
    own.add({text: ""})
    let s = own.toSlice()
    s[1].text = a.toString()
    a         = String.from("other")
    let e = ref s[1]
    return e.text[0]     // swc-expected-error {{strict_err_ended_view}}
}

// Wrong: through a copy of the element.
func byCopy()->u8
{
    var a = String.from("a")
    var own: Array!{Record}
    own.add({text: ""})
    own.add({text: ""})
    let s = own.toSlice()
    s[1].text = a.toString()
    a         = String.from("other")
    let e = s[1]     // swc-expected-error {{strict_err_ended_view}}
    return e.text[0]
}

// Wrong: a value given to another element repairs nothing.
func renewsFirst()->u8
{
    var a = String.from("a")
    var own: Array!{Record}
    own.add({text: ""})
    own.add({text: ""})
    let s = own.toSlice()
    s[1].text = a.toString()
    a         = String.from("other")
    s[0].text = ""
    return s[1].text[0]     // swc-expected-error {{strict_err_ended_view}}
}

// Wrong: the second field of an element.
func ofField()->u8
{
    var a = String.from("a")
    var own: Array!{Two}
    own.add({first: {text: ""}, second: {text: ""}})
    own.add({first: {text: ""}, second: {text: ""}})
    let s = own.toSlice()
    s[1].second.text = a.toString()
    a = String.from("other")
    return s[1].second.text[0]     // swc-expected-error {{strict_err_ended_view}}
}

// Right: the first one shows something else.
func ofOtherField()->u8
{
    var a = String.from("a")
    var own: Array!{Two}
    own.add({first: {text: ""}, second: {text: ""}})
    own.add({first: {text: ""}, second: {text: ""}})
    let s = own.toSlice()
    s[1].second.text = a.toString()
    a = String.from("other")
    return s[1].first.text[0]
}

// Wrong: the view goes in the element in a loop.
func inLoop()->u8
{
    var a = String.from("a")
    var own: Array!{Record}
    own.add({text: ""})
    own.add({text: ""})
    let s = own.toSlice()
    var n = 0
    while n < 2
    {
        s[1].text = a.toString()
        a         = String.from("other")
        n         += 1
    }
    return s[1].text[0]     // swc-expected-error {{strict_err_ended_view}}
}

// Wrong: the elements of a parameter too.
func ofGivenSlice(p: [..] Record, a: *String)->u8
    where ends a
    where p keeps a
{
    if p.count < 2
    {
        return 0
    }

    p[1].text = a.toString()
    deref a   = String.from("other")
    p[0].text = ""
    return p[1].text[0]     // swc-expected-error {{strict_err_ended_view}}
}

// Wrong: two places that can be apart.
func ofGivenIndexes(p: [..] Record, a: *String, i, j: u64)->u8
    where ends a
    where p keeps a
{
    if p.count <= i or p.count <= j
    {
        return 0
    }

    p[i].text = a.toString()
    deref a   = String.from("other")
    p[j].text = ""
    return p[i].text[0]     // swc-expected-error {{strict_err_ended_view}}
}

// Right: only the first element is used, and it has a new value.
func ofGivenFirst(p: [..] Record, a: *String)->u8
    where ends a
    where p keeps a
{
    if p.count < 2
    {
        return 0
    }

    p[0].text = a.toString()
    deref a   = String.from("other")
    p[0].text = ""
    return p[0].text[0]
}

// Wrong: a call that changes a list can change the order of its elements, and says nothing of it.
internal func swaps(list: *Array!{Record})
{
    #[Swag.Trusted("The list has two elements")]
    {
        let buffer = unwrap list.buffer
        let first  = buffer[0]
        buffer[0] = buffer[1]
        buffer[1] = first
    }
}

func readsOther()->u8
{
    var name = String.from("name")
    var list: Array!{Record}
    list.add({text: ""})
    list.add({text: ""})
    let shown = list.toSlice()
    shown[0].text = name.toString()
    swaps(ref list)
    name = String.from("other")
    return shown[1].text[0]     // swc-expected-error {{strict_err_ended_view}}
}
