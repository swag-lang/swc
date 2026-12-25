#global private
#global #[Swag.StrictSafety]
using Core

// The elements of a long array are one place for the checker, which an index never leaves. What one of them receives says nothing of
// the others, and what is beside the array stays apart from it.

struct Item
{
    name: String
}

struct Texts
{
    views: [12] string
}

struct Board
{
    first: Array!{u8}
    names: [12] String
    last:  Array!{u8}
}

func use(value: u8) { discard value }

func noText()->[12] string => ["", "", "", "", "", "", "", "", "", "", "", ""]

func one()->u64 => 1

func noCall()->[12] func||()->u64 => [ref one, ref one, ref one, ref one, ref one, ref one, ref one, ref one, ref one, ref one, ref one, ref one]

func byIndex(index, other: u64)
{
    var item  = Item{String.from("ab")}
    var views = noText()
    views[index % 12] = item.name.toString()
    item.name.append("xyz")
    if views[other % 12].count { use(views[other % 12][0]); }     // swc-expected-error {{strict_err_ended_view}}
}

func byConstant()
{
    var item  = Item{String.from("ab")}
    var views = noText()
    views[3] = item.name.toString()
    item.name.append("xyz")
    if views[3].count { use(views[3][0]); }     // swc-expected-error {{strict_err_ended_view}}
}

// Another element receives something good, which changes nothing of the first one.
func besideAnother()
{
    var item  = Item{String.from("ab")}
    var views = noText()
    views[3] = item.name.toString()
    item.name.append("xyz")
    views[5] = "good"
    if views[3].count { use(views[3][0]); }     // swc-expected-error {{strict_err_ended_view}}
}

func besideAnIndex(index: u64)
{
    var item  = Item{String.from("ab")}
    var views = noText()
    views[3] = item.name.toString()
    item.name.append("xyz")
    views[index % 12] = "good"
    if views[3].count { use(views[3][0]); }     // swc-expected-error {{strict_err_ended_view}}
}

// Some elements are not all of them.
func besideSome()
{
    var item  = Item{String.from("ab")}
    var views = noText()
    views[3] = item.name.toString()
    item.name.append("xyz")
    for i in 2
    {
        views[i] = "good"
    }

    if views[3].count { use(views[3][0]); }     // swc-expected-error {{strict_err_ended_view}}
}

func inAStruct(board: *Board, index: u64)->u64
    where ends board.names
{
    let view = board.names[3].toString()
    board.names[index % 12].append("xyz")
    return view.count + view[0]     // swc-expected-error {{strict_err_ended_view}}
}

func inACopy(index: u64)
{
    var item  = Item{String.from("ab")}
    var board = Texts{views: noText()}
    board.views[index % 12] = item.name.toString()
    let views = board.views
    item.name.append("xyz")
    if views[2].count { use(views[2][0]); }     // swc-expected-error {{strict_err_ended_view}}
}

func byClosure(index: u64)
{
    var item  = Item{String.from("ab")}
    var calls = noCall()
    calls[2] = func|ref item|()->u64 { item.name.append("xyz"); return 1; }
    calls[index % 12] = func()->u64 { return 1; }
    let view = item.name.toString()
    let done = calls[4]()
    if done and view.count { use(view[0]); }     // swc-expected-error {{strict_err_ended_view}}
}

// Right: the index stays in its array, and the two lists are something else.
func besideTheArray(board: *Board, index: u64)->u64
    where ends board.names
{
    let first = board.first.toSlice()
    let last  = board.last.toSlice()
    board.names[index % 12].append("xyz")
    board.names[3].clear()
    return first.count + last.count + (first.count ? first[0] : 0_u8)
}

// Right: a list that ends leaves the one beside it and the array.
func oneAfterTheOther(board: *Board, index: u64)->u64
    where ends board.first.buffer
    where ends board.last.buffer
{
    let name = board.names[index % 12].toString()
    board.first.reserve(100)
    let last = board.last.toSlice()
    let size = last.count + name.count + (last.count ? last[0] : 0_u8)
    board.last.reserve(100)
    return size
}

// Right: the whole array receives something else.
func wholeArray(index: u64)
{
    var item  = Item{String.from("ab")}
    var views = noText()
    views[index % 12] = item.name.toString()
    item.name.append("xyz")
    views = noText()
    if views[2].count { use(views[2][0]); }
}
