#global #[Swag.StrictSafety]
#global private

using Core

// A number that is copied from one value to another one shows nothing, also when both types have an address beside it.

struct Decoder
{
    count:  u64
    #[Swag.View]
    source: [..] u8 = []
    next:   u64
}

func parse(d: *Decoder) { d.count += d.source.count }
func paint(d: *Decoder) { d.count += 1 }

func copiesTheNumbers(decoder: *Decoder)
    where lends decoder
    where waits
{
    var painter: Decoder
    painter.count = decoder.count
    painter.next  = decoder.next + 1
    painter.next += decoder.count
    var group: Swag.TaskGroup
    group.spawn(func|decoder|() { parse(decoder); })
    paint(ref painter)
    group.wait()
}

// The slice shows what the task has.
func copiesTheSlice(decoder: *Decoder)
    where lends decoder
    where waits
{
    var painter: Decoder
    painter.count  = decoder.count
    painter.source = decoder.source
    var group: Swag.TaskGroup
    group.spawn(func|decoder|() { decoder.source[0] = 1 })
    painter.source[0] = 2     // swc-expected-error {{strict_err_lent_storage}}
    group.wait()
}

// So does a copy of the whole value, right after its number was read.
func copiesTheWhole(decoder: *Decoder)
    where lends decoder
    where waits
{
    let count   = decoder.count
    var painter = deref decoder
    painter.count = count
    var group: Swag.TaskGroup
    group.spawn(func|decoder|() { decoder.source[0] = 1 })
    painter.source[0] = 2     // swc-expected-error {{strict_err_lent_storage}}
    group.wait()
}

// The number is named without a read, and the same bytes are copied as an address.
union Word
{
    number:  u64
    #[Swag.View]
    address: *u64
}

func copiesTheAddress(value: *u64)
    where lends value
    where waits
{
    var word = Word{address: value}
    discard ref word.number
    var other = word
    var group: Swag.TaskGroup
    group.spawn(func|value|() { deref value = 1 })
    #[Swag.Trusted("The address was written last")]
    { deref other.address = 2 }     // swc-expected-error {{strict_err_lent_storage}}
    group.wait()
}
