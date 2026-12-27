#global #[Swag.StrictSafety]
#global private
using Core

// A private function makes several objects that show several parts of its parameter: its callers read all that it says of one place at once.

struct Item
{
    value: s32
    name:  String
}

struct Card
{
    #[Swag.View]
    top:  maybe *Item
    #[Swag.View]
    down: maybe *Item
}

struct Board
{
    #[Swag.View]
    left:   maybe *Item
    #[Swag.View]
    right:  maybe *Item
    #[Swag.View]
    other:  maybe *Item
    first:  Array!{Card}
    second: Array!{Card}
}

func fills(board: *Board)
{
    board.first.add(Card{board.left, board.right})
    board.second.add(Card{board.right, board.left})
}

func readsFirst()->s32
{
    var kept:  Item
    var board = Board{left: ref kept, other: ref kept}
    if true
    {
        var item: Item
        board.right = ref item
        fills(ref board)
        board.right = null
    }

    let down = board.first[0].down     // swc-expected-error {{strict_err_ended_view}}
    return down ? down.value : 0
}

func readsSecond()->s32
{
    var kept:  Item
    var board = Board{right: ref kept, other: ref kept}
    if true
    {
        var item: Item
        board.left = ref item
        fills(ref board)
        board.left = null
    }

    let down = board.second[0].down     // swc-expected-error {{strict_err_ended_view}}
    return down ? down.value : 0
}

// Right: nothing took the other one.
func readsOther()->s32
{
    var left, right: Item
    var board = Board{left: ref left, right: ref right}
    fills(ref board)
    if true
    {
        var item: Item
        board.other = ref item
        board.other = null
    }

    let down = board.second[0].down
    return down ? down.value : 0
}
