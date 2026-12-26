#global public
#global #[Swag.StrictSafety, Swag.NeverLocks]

// Fails the running test when the operand does not raise an error, and stops it.
//
// This is the counterpart of `expect`: it handles the error, so a test can state in one line that
// a call must be refused. Any value the operand produces is dropped. Name the error type to
// require that exact type, and `message` to require exactly that text. To inspect the error
// further, retain it with `catch f() into saved` instead.
//
// ```swag
// using Core
//
// requireError(try StrConv.toS32("twelve"))
// requireError(try StrConv.toS32("12x"), Errors.SyntaxError)
// ```
#[Swag.Macro]
func requireError(operand: #code, expected: maybe typeinfo = null, message: maybe string = null, loc = #callerlocation)
{
    var #uniq0: Swag.Error
    catch
    {
        #inject(operand)
    } into #uniq0

    checkRaisedError(#uniq0.value(), expected, message, loc)
}

// Checks what the operand of [[requireError]] raised.
func checkRaisedError(raised: maybe any, expected: maybe typeinfo, message: maybe string, loc: Swag.SourceCodeLocation)
{
    Swag.require(raised != null, "the operand was expected to raise an error", loc)
    if expected
    {
        Swag.require(Swag.kindOf(raised) == expected, "the operand raised another type of error", loc)
    }

    if message
    {
        Swag.require(Errors.message(raised) == message, "the operand raised another error message", loc)
    }
}
