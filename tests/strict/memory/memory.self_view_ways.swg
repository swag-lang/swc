#global #[Swag.StrictSafety]
#global private
using Core

// The ways that a view of an object can come back in a field of this object, in another source than the one of its type. The types are in
// `support/reader.swg`. `Two` is declared here, so that this source can tie its two readers.

func ownedBytes()->Array!{u8}
{
    var list: Array!{u8}
    list.add(1)
    return list
}

func movesWithItsView(list: #move Array!{u8})->LentReader
    where result from nothing
{
    let bytes = list.toSlice()
    return LentReader{input: bytes, saved: [], bytes: #move list}     // swc-expected-error {{strict_err_escaping_view}}
}

func givesTheListAfter(reader: *LentReader, list: #move Array!{u8})
    where ends reader.bytes
{
    reader.input = list.toSlice()     // swc-expected-error {{strict_err_escaping_view}}
    reader.bytes = #move list
}

func rest(reader: *const LentReader)->[..] const u8
    where result from reader.bytes => reader.bytes.toSlice()

func fromAResult(reader: *LentReader)
{
    reader.input = rest(reader)     // swc-expected-error {{strict_err_escaping_view}}
}

func fromACallback(reader: *LentReader, get: func||()->[..] const u8)
{
    reader.input = get()     // swc-expected-error {{strict_err_escaping_view}}
}

func inAClosure(reader: *LentReader)
{
    let act = func|reader|() { reader.input = reader.bytes.toSlice(); }     // swc-expected-error {{strict_err_escaping_view}}
    act()
}

func betweenElements(readers: *Array!{LentReader}, i, j: u64)
{
    readers[i].input = readers[j].bytes.toSlice()     // swc-expected-error {{strict_err_escaping_view}}
}

func find(readers: *Array!{LentReader}, i: u64)->*LentReader
    where result from readers => ref readers[i]

func betweenFoundElements(readers: *Array!{LentReader}, i, j: u64)
{
    let one = find(readers, i)
    one.input = find(readers, j).bytes.toSlice()     // swc-expected-error {{strict_err_escaping_view}}
}

struct Two
{
    one: LentReader
    two: LentReader
}

func betweenTwoParts(two: *Two)
{
    two.one.input = two.two.bytes.toSlice()
    two.one.input = two.one.saved
}

func readsTheOtherPart(two: *Two)->u8
    where ends two.two.bytes
{
    two.two.bytes.add(1)        // swc-expected-error {{strict_err_ended_view}}
    return two.one.input[0]     // swc-expected-error {{strict_err_ended_view}}
}

func grows(reader: *LentReader)->u8
    where ends reader.bytes
{
    reader.bytes.add(1)
    return reader.input[0]
}

func swap!{T}(left, right: *T)
    where left keeps right
    where right keeps left
    where drops T
{
    let value = #move deref left
    deref left  = #move deref right
    deref right = #move value
}

func swapsTheList()->u8
{
    var list   = ownedBytes()
    var reader = LentReader{input: [], saved: [], bytes: Array!{u8}{}}
    reader.input = list.toSlice()
    swap(ref reader.bytes, ref list)
    return grows(ref reader)     // swc-expected-error {{strict_err_ended_view}}
}

func throughALocalPointer()->u8
{
    var reader = LentReader{input: [], saved: [], bytes: ownedBytes()}
    let list   = ref reader.bytes
    reader.input = list.toSlice()     // swc-expected-error {{strict_err_escaping_view}}
    return grows(ref reader)
}

func readsAfterTheList(reader: *LentReader, list: *Array!{u8})->u8
    where ends list
{
    list.add(1)
    return reader.input[0]     // swc-expected-error {{strict_err_ended_view}}
}

func givesBoth(reader: *LentReader)->u8
    where ends reader.bytes => readsAfterTheList(reader, ref reader.bytes)     // swc-expected-error {{strict_err_shared_argument}}

func copiesTheView(reader: *LentReader)->u8
    where ends reader.bytes
{
    var other = LentReader{input: reader.input, saved: [], bytes: Array!{u8}{}}
    other.bytes.add(1)
    reader.bytes.add(1)
    return other.input[0] + grows(ref other)
}

// Right: the view goes from one field to the other, and none of them shows the values.
struct Stream
{
    #[Swag.View]
    readBuffer: maybe [..] const u8
    seek:       u64
}

impl Stream
{
    func openRead(readBuffer: [..] const u8)->Stream
        where result from readBuffer
    {
        var result: #returntype
        result.readBuffer = readBuffer
        return result
    }

    mtd data()->[..] const u8
        where result from me
    {
        return .readBuffer orelse []
    }
}

struct Json
{
    stream: Stream
    #[Swag.View]
    input:  maybe [..] const u8
    values: Array!{u8}
}

impl Json
{
    mtd startRead(input: [..] const u8)
        where .input keeps input
        where .input keeps .stream
        where .stream keeps input
        where ends me
    {
        .stream = Stream.openRead(input)
        .input  = .stream.data()
        .values.clear()
    }

    mtd addOne()->u8
        where ends .values
    {
        .values.add(1)
        return (unwrap .input)[0]
    }
}

func reads(text: [..] const u8)->u8
{
    var json: Json
    json.startRead(text)
    return json.addOne() + text[0]
}

// Right: what the parameter shows was there before the reader.
func readsTheText(text: [..] const u8)->u8
{
    var first = LentReader{input: text, saved: [], bytes: Array!{u8}{}}
    first.bytes.add(1)
    var second = LentReader{input: first.bytes.toSlice(), saved: [], bytes: Array!{u8}{}}
    second.bytes.add(2)
    return text[0] + second.input[0]
}
