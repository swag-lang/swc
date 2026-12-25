#global #[Swag.StrictSafety]
#global private
using Core

// An error owns what it says: the runtime copies its texts, and it cannot show anything else.

struct ParseError
{
    using base: Swag.BaseError
    text:       string
}

struct OwnedError
{
    using base: Swag.BaseError
    text:       String
}

struct BytesError
{
    using base: Swag.BaseError
    bytes:      [..] const u8
}

struct PlaceError
{
    using base: Swag.BaseError
    #[Swag.View]
    place: maybe *const String
}

struct AnyError
{
    using base: Swag.BaseError
    #[Swag.View]
    value: maybe any
}

struct Parser
{
    text: String
}

func failsWithABytesView(bytes: [..] const u8) fail
{
    fail BytesError{base: Swag.BaseError{"wrong"}, bytes: bytes}     // swc-expected-error {{strict_err_escaping_view}}
}

func failsWithAParameter(name: *const String) fail
{
    fail PlaceError{base: Swag.BaseError{"wrong"}, place: name}     // swc-expected-error {{strict_err_escaping_view}}
}

func failsWithALocal() fail
{
    let name = String.from("a")
    fail PlaceError{base: Swag.BaseError{"wrong"}, place: ref name}     // swc-expected-error {{strict_err_escaping_view}}
}

func failsInAMethod(parser: *Parser) fail
{
    fail PlaceError{base: Swag.BaseError{"wrong"}, place: ref parser.text}     // swc-expected-error {{strict_err_escaping_view}}
}

func failsWithAnAny(value: any) fail
{
    fail AnyError{base: Swag.BaseError{"wrong"}, value: value}     // swc-expected-error {{strict_err_escaping_view}}
}

func failsWithAnAnyOfALocal(first: u32) fail
{
    let count = first + 1
    fail AnyError{base: Swag.BaseError{"wrong"}, value: count}     // swc-expected-error {{strict_err_escaping_view}}
}

// Right: the text is copied, wherever it comes from.
func parse(text: string)->u64 fail
{
    if text.count == 0
    {
        fail ParseError{base: Swag.BaseError{"empty"}, text: text}
    }

    return text.count
}

// Right: the same, from an object and from a local.
func parseItsText(parser: *Parser)->u64 fail
{
    if parser.text.length == 0
    {
        fail ParseError{base: Swag.BaseError{"empty"}, text: parser.text.toString()}
    }

    let name = String.from("a")
    fail ParseError{base: Swag.BaseError{name.toString()}, text: name.toString()}
}

// Right.
func parseOwned(text: string)->u64 fail
{
    if text.count == 0
    {
        fail OwnedError{base: Swag.BaseError{"empty"}, text: String.from(text)}
    }

    return text.count
}

// Right: the error shows nothing of the arguments.
func leavesWithALocal()->u64 fail
{
    let name   = String.from("a")
    var parser = Parser{String.from("a")}
    return try parse(name.toString()) + try parseItsText(ref parser)
}

// Right.
func passesOn(text: string)->u64 fail
{
    return try parse(text)
}

// Right: the error does not leave.
func handled()->u64
{
    let name = String.from("a")
    return catch parse(name.toString()) orelse 0
}

// Right: the error has its own copy of the text.
func readAfterItsText()
{
    var name = String.from("")
    discard catch parse(name.toString()) as e
    {
        name.clear()
        discard (assume cast(ParseError, e)).text.count
    }
}

// Right: the error that a handler receives leaves again.
func raisesAgain(text: string)->u64 fail
{
    return catch parse(text) as e
    {
        fail e
    }
}
