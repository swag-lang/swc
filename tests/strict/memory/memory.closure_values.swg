#global #[Swag.StrictSafety]
#global private
using Core

// A closure shows what it captured, whatever holds it, and does this when something that can reach it calls it.

struct Button
{
    #[Swag.View]
    onClick: maybe func||()
}

struct Panel
{
    first, second: Button
}

func click(button: *const Button)
{
    if button.onClick
    {
        button.onClick()
    }
}

func byACall()
{
    var name   = String.from("a")
    let text   = name.toString()
    let button = Button{func|ref name|() { name.clear(); }}
    click(ref button)
    discard text.count     // swc-expected-error {{strict_err_ended_view}}
}

func fromAVariable()
{
    var name   = String.from("a")
    let text   = name.toString()
    let clear  = func|ref name|() { name.clear(); }
    let button = Button{clear}
    let again  = button
    again.onClick!()
    discard text.count     // swc-expected-error {{strict_err_ended_view}}
}

func inTurn(flag: bool)
{
    var name  = String.from("a")
    var other = String.from("b")
    let text  = name.toString()
    var clear: func||() = func|ref other|() { other.clear(); }
    if flag
    {
        clear = func|ref name|() { name.clear(); }
    }

    clear()
    discard text.count     // swc-expected-error {{strict_err_ended_view}}
}

func inALoop()
{
    var name  = String.from("a")
    var other = String.from("b")
    let text  = name.toString()
    var clear: func||() = func|ref other|() { other.clear(); }
    for 2
    {
        clear()
        discard text.count     // swc-expected-error {{strict_err_ended_view}}
        clear = func|ref name|() { name.clear(); }
    }
}

// A closure that receives another one.
func givenToAClosure()
{
    var name = String.from("a")
    let text = name.toString()
    let runs = func||(action: func||()) { action(); }
    runs(func|ref name|() { name.clear(); })
    discard text.count     // swc-expected-error {{strict_err_ended_view}}
}

// A closure that ends every object of a type, whichever it is.
struct Item
{
    name: String
}

func releases(item: #move Own!{Item})
    where ends any Item
{
    discard item.isEmpty()
}

func endsAnyItem()
    where ends any Item
{
    var item  = Own!{Item}.create(Item{String.from("a")})
    let clear = func|#move item|() { releases(#move item); }     // swc-expected-error {{strict_err_moved_value}}
    clear()
}

func endsAnyItemOfOthers(item: *const Item)
    where ends any Item
{
    var total = 0_u32
    let shown = item.name.toString()
    let clear = func|ref total|()
    {
        endsAnyItem()
        total += #wrap 1
    }

    clear()
    discard shown.count     // swc-expected-error {{strict_err_ended_view}}
}

// Right: the result is taken again after each change.
func takenAgain()
{
    var name = String.from("a")
    let give = func|ref name|()->string { return name.toString(); }
    var text = give()
    discard text.count
    name.append("b")
    text = give()
    discard text.count
}

// Right: a closure without captures ends nothing of the function.
func withoutCapture()
{
    var name = String.from("a")
    let text = name.toString()
    let size = func||(value: u32)->u32 => value + 1
    discard size(1)
    discard text.count
}

// Right: the other button ends another name.
func otherButton()
{
    var name  = String.from("a")
    var other = String.from("b")
    let text  = name.toString()
    let panel = Panel{{func|ref name|() { name.clear(); }}, {func|ref other|() { other.clear(); }}}
    click(ref panel.second)
    discard text.count
    click(ref panel.first)
}

// Right: the closure only reads.
func onlyReads()
{
    var name   = String.from("a")
    let text   = name.toString()
    let button = Button{func|ref name|() { discard name.toString(); }}
    click(ref button)
    button.onClick!()
    discard text.count
}
