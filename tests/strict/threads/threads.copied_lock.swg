#global #[Swag.StrictSafety]
#global private
using Core

// The copy of a lock that a task holds stays held, so that what takes the lock of the copy waits forever.

struct Cell
{
    lock:  Swag.Mutex
    value: u32
}

struct Pair
{
    cells: [2] Cell
}

func assigned(from: *Cell, into: *Cell)
{
    deref into = deref from     // swc-expected-error {{strict_err_untrusted_operation}} // swc-expected-error {{strict_err_untrusted_operation}}
}

func declared(from: *Cell)->u32
{
    var copy = deref from     // swc-expected-error {{strict_err_untrusted_operation}}
    return copy.value
}

func returned(from: *Cell)->Cell
{
    return deref from     // swc-expected-error {{strict_err_untrusted_operation}}
}

func inElement(from: *Cell)->u32
{
    var cells: [2] Cell = [deref from, Cell{}]     // swc-expected-error {{strict_err_untrusted_operation}}
    return cells[0].value
}

func inField(from: *Cell)->u32
{
    var pair = Pair{cells: [deref from, Cell{}]}     // swc-expected-error {{strict_err_untrusted_operation}} // swc-expected-error {{strict_err_untrusted_operation}}
    return pair.cells[0].value
}

func ofAll(from: *Pair)->u32
{
    var copy = deref from     // swc-expected-error {{strict_err_untrusted_operation}}
    return copy.cells[0].value
}

// Right: nothing is copied.
func made()->Cell
{
    var cell: Cell
    cell.value = 1
    return #move cell
}

func taken()->u32
{
    var first  = made()
    var second = #move first
    return second.value
}
