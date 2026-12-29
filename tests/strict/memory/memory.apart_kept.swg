#global #[Swag.StrictSafety, Swag.NeverLocks]
#global public
using Core

// A function that ends the storage of a list and keeps there a value whose type is an argument of a generic needs no clause: the views of the
// value do not show this storage. Each call proves it. The place of the value itself is judged as before.

struct Line
{
    id: u32
}

struct Item
{
    #[Swag.View]
    line: maybe *Line
    #[Swag.View]
    text: string = ""
}

struct Row
{
    #[Swag.View]
    rest: [..] const Row = []
    #[Swag.View]
    text: string = ""
    id: u32
}

impl Row
{
    mtd const others()->[..] const Row
        where result from me => .rest

    mtd const name()->string => .text
}

// The end of a value reads behind its view.
struct Near
{
    #[Swag.View]
    near: maybe *const Near
    id: u32
}

impl Near
{
    mtd opPostCopy()
    {
        .id += #wrap .near?.id orelse 0
    }
}

// The same two steps away.
struct Far
{
    id: u32
    #[Swag.View]
    middle: maybe *const Middle
}

struct Middle
{
    #[Swag.View]
    far: maybe *const Far
}

struct Blind
{
    #[Swag.View]
    thing: maybe *const void
}

// ------------------------------------------------------------------------------------------------
// Calls

// Right: a line has no way to the list.
func addsLine(lines: *Array!{*Line}, line: *Line)
    where lines keeps line
    where ends lines
{
    lines.add(line)
}

func addsItem(items: *Array!{Item}, line: *Line, text: string)
    where items keeps line
    where items keeps text
    where ends items
{
    items.add({line: line, text: text})
}

// Right: the text of an element is no part of the list.
func addsName(rows: *Array!{Row})
    where rows keeps rows
    where ends rows
{
    let name = rows[0].name()
    rows.add({text: name})
}

// Right: a list of pointers moves them, and not what they show.
func addsNear(all: *Array!{*Near}, near: *Near)
    where all keeps near
    where ends all
{
    all.add(near)
}

// Wrong: the value can show an element.
func addsBehind(all: *Array!{Near}, near: *const Near)
    where all keeps near
    where ends all
{
    all.add({near: near})     // swc-expected-error {{strict_err_shared_argument}}
}

// Right: the callers prove it.
func addsBehindTold(all: *Array!{Near}, near: *const Near)
    where all keeps near
    where ends all
    where all apart from near
{
    all.add({near: near})
}

// Wrong: an element can be two steps away.
func addsFar(all: *Array!{Far}, middle: *const Middle)
    where all keeps middle
    where ends all
{
    all.add({middle: middle})     // swc-expected-error {{strict_err_shared_argument}}
}

// Wrong: nobody knows what this shows.
func addsBlind(all: *Array!{Blind}, thing: *const void)
    where all keeps thing
    where ends all
{
    all.add({thing})     // swc-expected-error {{strict_err_shared_argument}}
}

// Wrong: a slice of the list itself.
func addsOwnSlice(rows: *Array!{Row})
    where rows keeps rows
    where ends rows
{
    rows.add({rest: rows.toSlice()})     // swc-expected-error {{strict_err_shared_argument}} swc-expected-error {{strict_err_escaping_view}}
}

// Wrong: a method of the elements gives a slice of the list before the end.
func addsOthers(rows: *Array!{Row})
    where rows keeps rows
    where ends rows
{
    let all = rows[0].others()
    rows.add({rest: all})     // swc-expected-error {{strict_err_shared_argument}} swc-expected-error {{strict_err_escaping_view}}
}

// ------------------------------------------------------------------------------------------------
// Bodies

struct Stack!{T}
{
    items: Array!{T}
}

impl Stack
{
    // Right: it copies the value before the end.
    mtd push(value: T)
        where .items keeps value
        where ends .items
        where drops T
    {
        let copy = value
        .items.clear()
        .items.add(copy)
    }

    // Right: each call proves that the value is not in the list.
    mtd pushAt(value: *const T)
        where .items keeps value
        where ends .items
        where drops T
    {
        .items.clear()
        .items.add(deref value)
    }
}

func usesStack(stack: *Stack!{Item}, line: *Line)
    where stack keeps line
    where ends stack
{
    let item = Item{line: line}
    stack.push(item)
    stack.pushAt(ref item)
}

// Wrong: the value is in the list.
func pushesElement(stack: *Stack!{Item})
    where stack keeps stack
    where ends stack
{
    stack.pushAt(ref stack.items[0])     // swc-expected-error {{strict_err_shared_argument}}
}

// Wrong: a struct is given by its address, and 'push' can read it after the end.
func pushesValue(stack: *Stack!{Item})
    where stack keeps stack
    where ends stack
{
    stack.push(stack.items[0])     // swc-expected-error {{strict_err_shared_argument}}
}

// Right: the copy is made before the call.
func pushesCopy(stack: *Stack!{Item})
    where stack keeps stack
    where ends stack
{
    let copy = stack.items[0]
    stack.push(copy)
}

// ------------------------------------------------------------------------------------------------
// What the list kept ends as before

struct Text
{
    #[Swag.View]
    bytes: [..] const u8 = []
}

struct Node
{
    #[Swag.View]
    rest: [..] const Node = []
}

impl Node
{
    mtd const pick(list: *const Array!{Node})->[..] const Node
        where result from list => list.toSlice()
}

// Wrong: a method of the elements takes the list and gives a slice of it.
func addsPicked(nodes: *Array!{Node})
    where nodes keeps nodes
    where ends nodes
{
    let all = nodes[0].pick(nodes)
    nodes.add({rest: all})     // swc-expected-error {{strict_err_shared_argument}} swc-expected-error {{strict_err_escaping_view}}
}

// Wrong: the view that the list kept is read after its storage ended.
func readsKept()->u8
{
    var all: Array!{Text}
    var own: Array!{u8}
    own.add(1)
    all.add({bytes: own.toSlice()})
    own.clear()
    return all[0].bytes[0]     // swc-expected-error {{strict_err_ended_view}}
}

// Wrong: the same through a generic of the file.
func readsPushed()->u8
{
    var stack: Stack!{Text}
    var own: Array!{u8}
    own.add(1)
    stack.push({bytes: own.toSlice()})
    own.clear()
    return stack.items[0].bytes[0]     // swc-expected-error {{strict_err_ended_view}}
}
