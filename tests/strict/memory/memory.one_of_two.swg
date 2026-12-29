#global #[Swag.StrictSafety]
#global public
using Core

// A variable that shows one of two storages does not make one storage of them: the end of one ends what the variable shows, and not what the
// other one has.

struct Pod
{
    first, second: u64
}

struct Keep
{
    #[Swag.View]
    text: [..] const u8 = []
}

func addAll(list: *Array!{u8}, bytes: [..] const u8)
    where ends list
    where list apart from bytes
{
    for byte in bytes
    {
        list.add(byte)
    }
}

// Right: only 'blob' can show 'unwrapped', and only once it is filled.
func unpack(source: [..] const u8, target: *Array!{u8})
    where ends target
    where target apart from source
{
    var unwrapped: Array!{u8}
    var blob = source
    if source.count > 4
    {
        addAll(ref unwrapped, source)
        blob = unwrapped.toSlice()
    }

    target.add(cast(u8, blob.count))
}

// Right: the same with a choice in one expression.
func unpackChosen(source: [..] const u8, target: *Array!{u8}, isTwice: bool)
    where ends target
    where target apart from source
{
    var unwrapped: Array!{u8}
    addAll(ref unwrapped, source)
    let blob = isTwice ? unwrapped.toSlice() : source
    target.add(cast(u8, blob.count))
    unwrapped.clear()
    target.add(cast(u8, source.count))
}

// Wrong: 'blob' is read once its storage ended.
func readLate(source: [..] const u8)->u8
{
    var own: Array!{u8}
    own.add(1)
    var blob = source
    if source.count > 4
    {
        blob = own.toSlice()
    }

    own.clear()
    return blob.count != 0 ? blob[0] : 0     // swc-expected-error {{strict_err_ended_view}}
}

// Wrong: the list grows from what is perhaps its own storage.
func growOwn(source: [..] const u8)
{
    var own: Array!{u8}
    own.add(1)
    var blob = source
    if source.count > 4
    {
        blob = own.toSlice()
    }

    addAll(ref own, blob)     // swc-expected-error {{strict_err_shared_argument}}
}

// Wrong: the choice went to a field, whose name is not the one that ends.
func keepLate(source: [..] const u8, isOwn: bool)->u8
{
    var own: Array!{u8}
    own.add(1)
    let blob: [..] const u8 = isOwn ? own.toSlice() : source
    let keep = Keep{blob}
    own.clear()
    return keep.text.count != 0 ? keep.text[0] : 0     // swc-expected-error {{strict_err_ended_view}}
}

// Wrong: a choice of a choice.
func readChosenTwice(first, second: [..] const u8, isSecond, isOwn: bool)->u8
{
    var own: Array!{u8}
    own.add(1)
    var one = first
    if isSecond
    {
        one = second
    }

    var two = one
    if isOwn
    {
        two = own.toSlice()
    }

    var three = one
    if isSecond
    {
        three = two
    }

    own.clear()
    return three.count != 0 ? three[0] : 0     // swc-expected-error {{strict_err_ended_view}}
}

// Wrong: the last turn gave its view to the other variable, before the code that tells what this view shows.
func readLastTurn(source: [..] const u8)->u8
{
    var own: Array!{u8}
    own.add(1)
    var now    = source
    var before = source
    for turn in 3
    {
        discard turn
        before = now
        now    = own.toSlice()
    }

    own.clear()
    return before.count != 0 ? before[0] : 0     // swc-expected-error {{strict_err_ended_view}}
}

// Wrong: the storage of the function leaves with the choice.
func leave(source: [..] const u8)->[..] const u8
    where result from source
{
    var own: Array!{u8}
    own.add(1)
    var blob = source
    if source.count > 4
    {
        blob = own.toSlice()
    }

    return blob     // swc-expected-error {{strict_err_escaping_view}}
}

// Wrong: the signature names one of the two.
func chooseUntold(first, second: [..] const u8, isSecond: bool)->[..] const u8
    where result from first
{
    var blob = first
    if isSecond
    {
        blob = second
    }

    return blob     // swc-expected-error {{strict_err_wrong_result}}
}

// Wrong: who deletes the choice deletes each of the two.
func deleteChosen(isSecond: bool)->u64
{
    let first  = Memory.new!{Pod}()
    let second = Memory.new!{Pod}()
    var chosen = first
    if isSecond
    {
        chosen = second
    }

    Memory.delete(chosen)
    return first.first     // swc-expected-error {{strict_err_ended_view}}
}

func deleteCopy(isSecond: bool)->u64
{
    let first  = Memory.new!{Pod}()
    let second = Memory.new!{Pod}()
    let chosen = isSecond ? second : first
    let copy   = chosen
    Memory.delete(copy)
    return second.first     // swc-expected-error {{strict_err_ended_view}}
}

// Wrong: the choice shows the one that was deleted.
func readChosen(isSecond: bool)->u64
{
    let first  = Memory.new!{Pod}()
    let second = Memory.new!{Pod}()
    var chosen = first
    if isSecond
    {
        chosen = second
    }

    Memory.delete(second)
    return chosen.first     // swc-expected-error {{strict_err_ended_view}}
}

// Wrong: the storage of the function goes into a parameter with the choice.
func intoParam(out: *Keep, source: [..] const u8, isOwn: bool)
    where ends out
    where out keeps source
{
    var own: Array!{u8}
    own.add(1)
    out.text = isOwn ? own.toSlice() : source     // swc-expected-error {{strict_err_escaping_view}}
}

// Wrong: the clause names one of the two.
func intoParamUnsaid(out: *Keep, first, second: [..] const u8, isOwn: bool)
    where ends out
    where out keeps first
{
    out.text = isOwn ? second : first     // swc-expected-error {{strict_err_missing_clause}}
}

func // Wrong: the storage of the function leaves in a struct with the choice.
structResult(source: [..] const u8, isOwn: bool)->Keep
    where result from source
{
    var own: Array!{u8}
    own.add(1)
    let blob: [..] const u8 = isOwn ? own.toSlice() : source
    return Keep{blob}     // swc-expected-error {{strict_err_escaping_view}}
}

// Wrong: the source moved to another variable.
func movedSource(source: [..] const u8, isOwn: bool)->u8
{
    var own: Array!{u8}
    own.add(1)
    let blob: [..] const u8 = isOwn ? own.toSlice() : source
    var taken = #move own
    taken.clear()
    return blob.count != 0 ? blob[0] : 0     // swc-expected-error {{strict_err_ended_view}}
}

// Wrong: the source left its scope.
func leftScope(source: [..] const u8, isOwn: bool)->u8
{
    var blob = source
    if isOwn
    {
        var own: Array!{u8}
        own.add(1)
        blob = own.toSlice()
    }

    return blob.count != 0 ? blob[0] : 0     // swc-expected-error {{strict_err_ended_view}}
}

// Wrong: who deletes what was read once deletes a copy of the choice.
struct Byte { value: u8 }

func pointers(isSecond: bool)->u8
{
    let first  = Memory.new!{Byte}()
    let second = Memory.new!{Byte}()
    var chosen = first
    if isSecond
    {
        chosen = second
    }

    let again = chosen
    Memory.delete(first)
    Memory.delete(second)
    return again.value     // swc-expected-error {{strict_err_ended_view}}
}
