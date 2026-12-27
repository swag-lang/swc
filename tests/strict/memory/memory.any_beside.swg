#global #[Swag.StrictSafety]
#global private
using Core

// A clause `ends any` does not say which object ends. The call keeps its texts and its slices apart from all of them. An object that the
// function receives can be one of them, and the body has to count with it.

struct Page
{
    title: String
    count: u64
}

#[Swag.DynCast]
struct Base
{
    id: u64
}

struct Derived
{
    using base: Base
    page:       Page
}

struct Plain
{
    id: u64
}

struct Larger
{
    using base: Plain
    page:       Page
}

struct Shelf
{
    all:    Array!{Own!{Base}}
    plains: Array!{Own!{Plain}}
    private hidden: Array!{Own!{Base}}
}

// A `Derived` of the shelf can have the page.
func readsAfter(page: *const Page, shelf: *Shelf)->u64
    where ends any Shelf.all
{
    shelf.all.clear()
    return page.count     // swc-expected-error {{strict_err_ended_view}}
}

func readsAfterPlain(page: *const Page, shelf: *Shelf)->u64
    where ends any Shelf.plains
{
    shelf.plains.clear()
    return page.count     // swc-expected-error {{strict_err_ended_view}}
}

func readsAfterHidden(page: *const Page, shelf: *Shelf)->u64
    where ends any Shelf.hidden
{
    shelf.hidden.clear()
    return page.count     // swc-expected-error {{strict_err_ended_view}}
}

func empties(shelf: *Shelf)
    where ends any Shelf.all
{
    shelf.all.clear()
}

func readsAfterCall(page: *const Page, shelf: *Shelf)->u64
    where ends any Shelf.all
{
    empties(shelf)
    return page.count     // swc-expected-error {{strict_err_ended_view}}
}

// Right: the clause names the place, and the call keeps the page apart from it.
func readsBesidePlace(page: *const Page, shelf: *Shelf)->u64
    where ends shelf.all
{
    shelf.all.clear()
    return page.count
}

// Right: the page is read before.
func readsBefore(page: *const Page, shelf: *Shelf)->u64
    where ends any Shelf.all
{
    let count = page.count
    shelf.all.clear()
    return count
}

struct Node
{
    name:  String
    lines: Array!{u32}
}

// Right: each call keeps the text apart.
func rename(node: *Node, name: string)
    where ends any Node.name
{
    node.name.append(name)
}

func renameByItself(node: *Node)
    where ends any Node.name
{
    rename(node, node.name.toString())     // swc-expected-error {{strict_err_shared_argument}}
}

func renameByOther(node, other: *Node)
    where ends any Node.name
{
    rename(node, other.name.toString())     // swc-expected-error {{strict_err_shared_argument}}
}

// Right: the callers of this one keep the text apart too, and a variable has its own.
func renameByGiven(node: *Node, name: string)
    where ends any Node.name
{
    rename(node, name)
    let own = String.from(name)
    rename(node, own.toString())
    rename(node, "a")
}

// Right: the text is still there after a call, for the same reason.
func readsText(node: *Node, name: string)->u64
    where ends any Node.name
{
    rename(node, "a")
    return name.count ? cast(u64, name[0]) : 0
}

func addLines(node: *Node, lines: [..] const u32)
    where ends any Node.lines
{
    for line in lines
    {
        node.lines.add(line)
    }
}

func addItsLines(node: *Node)
    where ends any Node.lines
{
    addLines(node, node.lines.toSlice())     // swc-expected-error {{strict_err_shared_argument}}
}

// A private function has no clause, and its calls are judged in the same way.
private func addSilently(node: *Node, name: string)
{
    rename(node, name)
}

func addsItself(node: *Node)
    where ends any Node.name
{
    addSilently(node, node.name.toString())     // swc-expected-error {{strict_err_shared_argument}}
}

// Right: what the function receives as its own is in no other object.
func takes(node: *Node, given: #move Node)->u64
    where ends any Node.name
{
    rename(node, "a")
    return given.name.length
}
