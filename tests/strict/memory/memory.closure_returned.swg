#global #[Swag.StrictSafety]
#global private
using Core

// A call that returns the address of a value shows the closures that the value has, also as an interface.

struct Button
{
    #[Swag.View]
    onClick: maybe func||()
}

struct Reader
{
    #[Swag.View]
    read: func||()->u64
}

struct Desk
{
    #[Swag.View]
    reader: *Reader
}

struct Cursor
{
    text: string
}

interface IReader
{
    mtd const size()->u64,
}

impl IReader for Reader
{
    mtd const impl size()->u64 => .read()
}

func sameAddress(reader: *Reader)->*Reader
    where result from reader => reader

func deskOf(reader: *Reader)->Desk
    where result from reader => Desk{reader}

func readsDesk(desk: Desk)->u64
{
    return desk.reader.read()
}

func sameClosure(body: func||())->(func||())
    where result from body => body

func asReader(reader: *Reader)->IReader
    where result from reader
{
    return cast(IReader, reader)
}

func keepIt(button: *Button, body: func||())
    where button.onClick keeps body
{
    button.onClick = body
}

func throughAnAddress()
{
    var name   = String.from("a")
    let text   = name.toString()
    var reader = Reader{func|ref name|()->u64 { name.clear()
        return 0 }}
    let same   = sameAddress(ref reader)
    discard same.read()
    discard text.count     // swc-expected-error {{strict_err_ended_view}}
}

func throughADesk()
{
    var name   = String.from("a")
    let text   = name.toString()
    var reader = Reader{func|ref name|()->u64 { name.clear()
        return 0 }}
    let desk   = deskOf(ref reader)
    discard desk.reader.read()
    discard text.count     // swc-expected-error {{strict_err_ended_view}}
}

func givenToACall()
{
    var name   = String.from("a")
    let text   = name.toString()
    var reader = Reader{func|ref name|()->u64 { name.clear()
        return 0 }}
    let desk   = deskOf(ref reader)
    discard readsDesk(desk)
    discard text.count     // swc-expected-error {{strict_err_ended_view}}
}

func closureOfACall()
{
    var name  = String.from("a")
    let text  = name.toString()
    let click = sameClosure(func|ref name|() { name.clear() })
    click()
    discard text.count     // swc-expected-error {{strict_err_ended_view}}
}

func behindAnInterface()
{
    var name   = String.from("a")
    let text   = name.toString()
    var reader = Reader{func|ref name|()->u64 { name.clear()
        return 0 }}
    let same   = asReader(ref reader)
    discard same.size()     // swc-expected-error {{strict_err_shared_argument}}
    discard text.count     // swc-expected-error {{strict_err_ended_view}}
}

func submitted(button: *Button)
{
    var count = 0
    keepIt(button, func|ref count|() { count += 1 })     // swc-expected-error {{strict_err_escaping_view}}
}

// Right: a closure says when it keeps what it receives.
func givenToUnknown(body: func||(*Cursor, string))
{
    var name   = String.from("a")
    var cursor = Cursor{"b"}
    body(ref cursor, name.toString())
    name.clear()
    discard cursor.text.count
}
