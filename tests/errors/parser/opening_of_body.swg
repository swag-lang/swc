#global private

// What cannot start an element of a body says which body, since a missing brace leaves one open.
enum Color
{
    Red
    using Shape     // swc-expected-error {{keyword 'using' does not belong in this enum body}}
}

interface IShape
{
    mtd area()->f32
    struct     // swc-expected-error {{keyword 'struct' does not belong in this interface body}}
}

struct Point
{
    x: s32
    5: s32     // swc-expected-error {{expected an identifier in this struct or union body before '5'}}
}

namespace Shapes
{
    return     // swc-expected-error {{keyword 'return' does not belong in this block}}
}

// An expression in a block is wrong by itself.
func expression()
{
    let x = (if)     // swc-expected-error {{keyword 'if' does not belong here}}
}

func lost(x: s32)
{     // swc-expected-error {{parser_err_expected_closing}}
    if x == 0
    {     // swc-expected-note {{parser_note_unclosed_candidate}}
        return

    namespace Late {}     // swc-expected-error {{keyword 'namespace' does not belong in this block}}
}
