#global #[Swag.StrictSafety]
#global private
using Core

// `#relocate` leaves the bytes of a value where it was, and another place owns them. Nothing releases the old place, which an assignment
// with `=` would do, and a place of the caller, which the caller releases, receives a value before the function ends. A local variable
// that `#relocate` abandons is reset by the language, and only it: not a part of it.

struct Thing
{
    text: String
}

struct Two
{
    first, second: Thing
}

struct Box
{
    values: Array!{Thing}
}

func make()->Thing
{
    var result: Thing
    result.text.append("abc")
    return result
}

func read(text: string)
{
    discard text
}

func elementAssigned(box: *Box)
    where ends box.values
{
    let values = box.values.toSlice()
    values[1] = #relocate values[0]
    values[0] = make()     // swc-expected-error {{strict_err_moved_value}}
    read(values[1].text.toString())
}

func elementMovedInto(box: *Box)
    where ends box.values
{
    let values = box.values.toSlice()
    var other  = make()
    values[1] = #relocate values[0]
    values[0] = #move other     // swc-expected-error {{strict_err_moved_value}}
    read(values[1].text.toString())
}

func elementAtAnyIndex(box: *Box, i, j: u64)
    where ends box.values
{
    let values = box.values.toSlice()
    values[i] = #relocate values[j]
    values[j] = make()     // swc-expected-error {{strict_err_moved_value}}
}

func elementLeft(box: *Box)
    where ends box.values
{
    let values = box.values.toSlice()
    values[1] = #relocate values[0]     // swc-expected-error {{strict_err_moved_value}}
}

// Wrong: another element is filled, and the relocated one is still released.
func elementOtherFilled(box: *Box)
    where ends box.values
{
    let values = box.values.toSlice()
    values[1] = #relocate values[0]
    values[2] = #nodrop make()
    values[0] = make()     // swc-expected-error {{strict_err_moved_value}}
}

func localArray()
{
    var values: [2] Thing
    values[0] = make()
    values[1] = #relocate values[0]
    values[0] = make()     // swc-expected-error {{strict_err_moved_value}}
    read(values[1].text.toString())
}

func localArrayEnds()
{
    var values: [2] Thing
    values[0] = make()
    values[1] = #relocate values[0]     // swc-expected-error {{strict_err_moved_value}}
}

func localArrayThroughReference()
{
    var values: [2] Thing
    values[0] = make()
    let first = ref values[0]
    var other = #relocate deref first     // swc-expected-error {{strict_err_moved_value}}
}

func localField()
{
    var two: Two
    two.second = #relocate two.first
    two.first  = make()     // swc-expected-error {{strict_err_moved_value}}
}

func fieldOfCaller(two: *Two)
    where ends two.first
{
    two.second = #relocate two.first
    two.first  = make()     // swc-expected-error {{strict_err_moved_value}}
}

func pointed(first, second: *Thing)
    where ends first.text
{
    deref second = #relocate deref first
    deref first = make()     // swc-expected-error {{strict_err_moved_value}}
}

func pointedLeft(first, second: *Thing)
    where ends first.text
{
    deref second = #relocate deref first     // swc-expected-error {{strict_err_moved_value}}
}

func pointedInOneBranch(first, second: *Thing, isMoved: bool)
    where ends first.text
{
    if isMoved
    {
        deref second = #relocate deref first
    }

    deref first = make()     // swc-expected-error {{strict_err_moved_value}}
}

func replaced(thing: *Thing)
    where ends thing.text
{
    deref thing = make()
}

func releasedByCall(first, second: *Thing)
    where ends first.text
{
    deref second = #relocate deref first
    replaced(first)     // swc-expected-error {{strict_err_moved_value}}
}

func appended(first, second: *Thing)
    where ends first.text
{
    deref second = #relocate deref first
    first.text.append("more text")     // swc-expected-error {{strict_err_moved_value}}
}

// The copy can release what the place still shows before it is read.
func copyReleased(first, second: *Thing)
    where ends first.text
    where ends second.text
{
    deref second = #relocate deref first
    deref second = make()
    read(first.text.toString())     // swc-expected-error {{strict_err_moved_value}}
    deref first = #nodrop make()
}

func copyEnds(thing: *Thing)
    where ends thing.text
{
    var copy = #relocate deref thing
    copy = make()
    read(thing.text.toString())     // swc-expected-error {{strict_err_moved_value}}
    deref thing = #nodrop make()
}

// Right: the place receives a value without a release.
func filled(box: *Box)
    where ends box.values
{
    let values = box.values.toSlice()
    values[1] = #relocate values[0]
    values[0] = #nodrop make()
    read(values[1].text.toString())
}

func filledField(two: *Two)
    where ends two.first
{
    two.second = #relocate two.first
    two.first  = #nodrop make()
}

// Right: two elements change places through a variable, at constant places or not.
func exchangedFirst(box: *Box)
    where ends box.values
{
    let values = box.values.toSlice()
    var value  = #relocate values[0]
    values[0] = #relocate values[1]
    values[1] = #relocate value
}

func exchanged(box: *Box, i: u64)
    where ends box.values
    when i > 0
{
    let values = box.values.toSlice()
    var value  = #relocate values[i]
    values[i]     = #relocate values[i - 1]
    values[i - 1] = #relocate value
}

func exchangedThings(left, right: *Thing)
    where left keeps right
    where right keeps left
    where ends left.text
    where ends right.text
{
    var value = #relocate deref left
    deref left  = #relocate deref right
    deref right = #relocate value
}

// Right: the language resets a whole variable that is relocated, which the next assignment then releases.
func wholeVariable()
{
    var first = make()
    var second: Thing
    second = #relocate first
    first  = make()
    read(second.text.toString())
}
