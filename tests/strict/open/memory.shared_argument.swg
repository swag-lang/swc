#global #[Swag.StrictSafety]
#global private
using Core

// What a call ends is not reached by another of its arguments.

struct Document
{
    items: Array!{String}
    title: String
}

func clearAll(document: *Document, text: string)->u64
    where ends document.items
{
    document.items.clear()
    return text.count
}

func copyOver(target: *Array!{u32}, source: *const Array!{u32})
    where ends target.buffer
{
    target.clear()
    for i in source.count
    {
        target.add(source[i])
    }
}

func givesItsOwnItem()
{
    var document: Document
    document.items.add(String.from("a"))
    discard clearAll(ref document, document.items[0].toString())     // swc-expected-error {{strict_err_shared_argument}}
}

func givesTwice()
{
    var list: Array!{u32}
    list.add(1)
    copyOver(ref list, ref list)     // swc-expected-error {{strict_err_shared_argument}}
}

func givesTwoPointers(left, right: *Array!{u32})
    where ends left.buffer
{
    copyOver(left, right)     // swc-expected-error {{strict_err_shared_argument}}
}

func addsItsOwnText()
{
    var name = String.from("a")
    name.append(name.toString())     // swc-expected-error {{strict_err_shared_argument}}
}

// Right: another field of the same object.
func givesTheTitle()
{
    var document: Document
    discard clearAll(ref document, document.title.toString())
}

// Right: two locals are apart.
func givesTwoLists()
{
    var left:  Array!{u32}
    var right: Array!{u32}
    copyOver(ref left, ref right)
}

// Right: a pointer and a local that nobody else shows are apart.
func givesALocal(target: *Array!{u32})
    where ends target.buffer
{
    var own: Array!{u32}
    own.add(1)
    copyOver(target, ref own)
}

// Right: a number shows nothing.
func givesANumber()
{
    var list: Array!{u32}
    list.add(1)
    list.add(list[0])
}
