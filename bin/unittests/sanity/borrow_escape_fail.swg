#global private
// An error leaves the function that raises it, like a returned value. The text it carries has
// to outlive that function's locals and temporaries.
using Swag

struct RaiseText
{
    letters: [4] u8
    count:   u64
}

impl RaiseText
{
    mtd opDrop() { .letters = [0, 0, 0, 0] }

    #[Swag.NoInline]
    mtd const view()->string => Swag.makeString(ref .letters[0], .count)

    #[Swag.Inline]
    mtd const viewInline()->string => Swag.makeString(ref .letters[0], .count)
}

struct RaiseError
{
    using base: Swag.BaseError
    path:       maybe string
}

#[Swag.NoInline]
func makeRaiseText()->RaiseText => {['a'_u8, 'b'_u8, 'c'_u8, 'd'_u8], 4}

func failTemporary(value: s32) fail
{
    if value == 0
    {
        fail Swag.BaseError{makeRaiseText().view()}     // swc-expected-error {{sanity_err_borrow_temporary}}
    }
}

func failTemporaryInline(value: s32) fail
{
    if value == 0
    {
        fail Swag.BaseError{makeRaiseText().viewInline()}     // swc-expected-error {{sanity_err_borrow_temporary}}
    }
}

func failLocal(value: s32) fail
{
    let text = makeRaiseText()
    if value == 0
    {
        fail Swag.BaseError{text.viewInline()}     // swc-expected-error {{sanity_err_borrow_escape}}
    }
}

func failLocalCalled(value: s32) fail
{
    let text = makeRaiseText()
    if value == 0
    {
        fail Swag.BaseError{text.view()}     // swc-expected-error {{sanity_err_borrow_escape}}
    }
}

func failSecondField(value: s32) fail
{
    let text = makeRaiseText()
    if value == 0
    {
        fail RaiseError{"constant", path: text.viewInline()}     // swc-expected-error {{sanity_err_borrow_escape}}
    }
}

func failNamedError(value: s32) fail
{
    let text  = makeRaiseText()
    let error = RaiseError{"constant", path: text.viewInline()}
    if value == 0
    {
        fail error     // swc-expected-error {{sanity_err_borrow_escape}}
    }
}

// ---------------------------------------------------------------------------
// Sound.
// ---------------------------------------------------------------------------

func failConstant(value: s32) fail
{
    if value == 0
    {
        fail RaiseError{"constant", path: "literal"}
    }
}

func failPlain(value: s32) fail
{
    let text = makeRaiseText()
    if value == 0
    {
        fail cast(s32, text.view().count)
    }
}

// A handler raises the error it caught again: its storage travels with it.
func failAgain(value: s32) fail
{
    catch failConstant(value) as err
    {
        fail err
    }
}

#test
{
    var raised: u32
    catch failConstant(0) as err
    {
        raised += (unwrap (expect cast(RaiseError, err)).path) == "literal" ? 1 : 0
    }

    catch failPlain(0) as err
    {
        raised += (expect cast(s32, err)) == 4 ? 1 : 0
    }

    catch failAgain(0) as err
    {
        raised += err is RaiseError ? 1 : 0
    }

    Swag.require(raised == 3)
}
