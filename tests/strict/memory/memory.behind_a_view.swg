#global #[Swag.StrictSafety]
#global private
using Core

// 'ends pair' says what 'pair' owns. What a field of 'pair' only shows belongs to somebody else, who still reads it after the call: the
// body needs 'ends pair.item', or 'ends any Item'.
struct Item
{
    public text: String
}

struct List
{
    items: Array!{*Item}
}

struct Pair
{
    #[Swag.View]
    item: *Item
}

func wipe(item: *Item)
    where ends item
{
    item.text = String.from("other")
}

func byAList(list: *List)
    where ends list
{
    wipe(list.items[0])     // swc-expected-error {{strict_err_missing_clause}}
}

func byAListItems(list: *List)
    where ends list.items
{
    wipe(list.items[0])     // swc-expected-error {{strict_err_missing_clause}}
}

func byAPair(pair: *Pair)
    where ends pair
{
    wipe(pair.item)     // swc-expected-error {{strict_err_missing_clause}}
}

func byAField(pair: *Pair)
    where ends pair.item
{
    wipe(pair.item)
}

func readList(list: *List)->u64
    where ends list
{
    let text = list.items[0].text.toString()
    byAList(list)
    return text.count ? text[0] : 0
}

func readItems(list: *List)->u64
    where ends list
{
    let text = list.items[0].text.toString()
    byAListItems(list)
    return text.count ? text[0] : 0
}

func readPair(pair: *Pair)->u64
    where ends pair
{
    let text = pair.item.text.toString()
    byAPair(pair)
    return text.count ? text[0] : 0
}

func readField(pair: *Pair)->u64
    where ends pair.item
{
    let text = pair.item.text.toString()
    byAField(pair)
    return text.count ? text[0] : 0     // swc-expected-error {{strict_err_ended_view}}
}

func readLocal()->u64
{
    var item = Item{String.from("abc")}
    var pair = Pair{ref item}
    let text = item.text.toString()
    byAPair(ref pair)
    return text.count ? text[0] : 0
}

func readLocalList()->u64
{
    var item = Item{String.from("abc")}
    var list: List
    list.items.add(ref item)
    let text = item.text.toString()
    byAList(ref list)
    return text.count ? text[0] : 0
}

struct HiddenItem
{
    text: String
}

struct HiddenPair
{
    #[Swag.View]
    item: *HiddenItem
}

// Right: nothing shows the text, wherever the item is.
func wipeHidden(pair: *HiddenPair)
{
    pair.item.text.clear()
}

func readWhileWiped(pair: *HiddenPair)->u64
{
    let text = pair.item.text.toString()
    wipeHidden(pair)
    return text.count     // swc-expected-error {{strict_err_ended_view}}
}
