#global #[Swag.StrictSafety]
#global private
using Core

// Whether a field can show a part of its own object is a fact of its type. Only the source of the type gives such a view, so that a field
// that never receives one there shows something else. The types are in `support/reader.swg`.

func lends(place: *[..] const u8, bytes: [..] const u8)
    where place keeps bytes
{
    deref place = bytes
}

// Wrong: the list of the reader itself, by a method that receives both.
func opensOnItself(reader: *LentReader)
{
    reader.open(reader.bytes.toSlice())     // swc-expected-error {{strict_err_escaping_view}}
}

// Wrong: the same for a variable, whose readers rely on it.
func opensALocal()->u8
{
    var reader = LentReader{[], [], Array!{u8}{}}
    reader.bytes.add(1)
    reader.input = reader.bytes.toSlice()     // swc-expected-error {{strict_err_escaping_view}}
    return reader.readNext()
}

// Wrong: through a pointer to the field.
func lendsTheField(reader: *LentReader)
{
    lends(ref reader.input, reader.bytes.toSlice())     // swc-expected-error {{strict_err_escaping_view}}
}

// Wrong: a struct with such a view is written over the object.
func copiesOver(reader: *LentReader)
{
    let bytes = reader.bytes.toSlice()
    deref reader = LentReader{input: bytes, saved: [], bytes: Array!{u8}{}}     // swc-expected-error {{strict_err_escaping_view}} swc-expected-error {{strict_err_ended_view}}
}

// Wrong: a part of the reader comes back through something that shows it.
struct Shelf
{
    reader: LentReader
    #[Swag.View]
    shown: maybe *const Array!{u8}
}

func comesBack(shelf: *Shelf)
{
    if shelf.shown != null
    {
        shelf.reader.input = shelf.shown.toSlice()     // swc-expected-error {{strict_err_escaping_view}}
    }
}

// Wrong: a view of itself that a method gave to a variable.
func readsAfterTheEnd()->u8
{
    var reader = OwnReader{[], [], Array!{u8}{}}
    reader.bytes.add(1)
    reader.open()
    reader.bytes.clear()
    return reader.saved[0]     // swc-expected-error {{strict_err_ended_view}}
}

// Right: the bytes of the caller are no part of the reader, whatever ends in it.
func readsTwice(reader: *LentReader)->u8
    where ends reader.bytes
{
    let input = reader.input
    reader.bytes.add(1)
    return input[0] + reader.readNext()
}

// Right: the bytes of another object.
func opensOnAnother(reader: *LentReader, other: *const LentReader)
    where reader keeps other
{
    reader.open(other.bytes.toSlice())
}

// Right: the methods of its own source end the view and take it again.
func readsItself()->u8
{
    var reader = OwnReader{[], [], Array!{u8}{}}
    reader.bytes.add(1)
    reader.open()
    reader.goBack()
    return reader.input[0]
}
