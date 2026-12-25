#global #[Swag.StrictSafety]
using Core

// A constant never ends, and tells nothing of what else a view can show.

struct Item
{
    name: String
}

struct Box
{
    items: Array!{Item}
    text:  String
}

func clears(box: *Box)
    where ends box.items
    where ends any Item
{
    box.items.clear()
}

func empties(box: *Box)
    where ends box
{
    box.items.clear()
    box.text.clear()
}

func byClass(box: *Box, item: *const Item, isEmpty: bool)->u64
    where ends box.items
    where ends any Item
{
    let view = isEmpty ? "" : item.name.toString()
    clears(box)
    return view.count + view[0]     // swc-expected-error {{strict_err_ended_view}}
}

func byClassLocal(isEmpty: bool)->u64
{
    var box: Box
    box.items.add({String.from("one")})
    let view = isEmpty ? "" : box.items[0].name.toString()
    clears(ref box)
    return view.count + view[0]     // swc-expected-error {{strict_err_ended_view}}
}

func byPlace(box: *Box, isEmpty: bool)->u64
    where ends box
{
    let view = isEmpty ? "" : box.text.toString()
    empties(box)
    return view.count + view[0]     // swc-expected-error {{strict_err_ended_view}}
}

func byPlaceLocal(isEmpty: bool)->u64
{
    var box: Box
    box.text = String.from("two")
    let view = isEmpty ? "" : box.text.toString()
    empties(ref box)
    return view.count + view[0]     // swc-expected-error {{strict_err_ended_view}}
}

func byField(box: *Box, isEmpty: bool)->u64
    where ends box.text
{
    let view = isEmpty ? "" : box.text.toString()
    box.text.clear()
    return view.count + view[0]     // swc-expected-error {{strict_err_ended_view}}
}

func nameOr(item: *const Item, other: string)->string
    where result from item
    where result from other
{
    return item.name.isEmpty() ? other : item.name.toString()
}

func byCall(box: *Box, item: *const Item)->u64
    where ends box.items
    where ends any Item
{
    let view = nameOr(item, "")
    clears(box)
    return view.count + view[0]     // swc-expected-error {{strict_err_ended_view}}
}

func byCallLocal()->u64
{
    var box: Box
    box.items.add({String.from("one")})
    let view = nameOr(ref box.items[0], "")
    clears(ref box)
    return view.count + view[0]     // swc-expected-error {{strict_err_ended_view}}
}

func byAssign(box: *Box, item: *const Item, isEmpty: bool)->u64
    where ends box.items
    where ends any Item
{
    var view = "none"
    if not isEmpty
    {
        view = item.name.toString()
    }

    clears(box)
    return view.count + view[0]     // swc-expected-error {{strict_err_ended_view}}
}

// Right: the constant is all that the view shows.
func onlyTheConstant(box: *Box, isEmpty: bool)->u64
    where ends box.text
{
    let view = isEmpty ? "one" : "two"
    box.text.clear()
    return view.count + view[0]
}
