#global private

func failBorrowedCapture() fail
{
    fail 7
}

func returnCatchView()->maybe any
{
    var errorOutcome: Swag.Error
    catch failBorrowedCapture() into errorOutcome
    let error = errorOutcome.value()
    return error     // swc-expected-error {{sanity_err_borrow_escape}}
}

func returnCopiedCatchView()->maybe any
{
    var errorOutcome: Swag.Error
    catch failBorrowedCapture() into errorOutcome
    let error = errorOutcome.value()
    let view  = error
    return view     // swc-expected-error {{sanity_err_borrow_escape}}
}

func storeCatchViewInOuterScope()
{
    var view: maybe any
    scope
    {
        var errorOutcome: Swag.Error
        catch failBorrowedCapture() into errorOutcome
        let error = errorOutcome.value()
        view = error     // swc-expected-error {{sanity_err_borrow_scope_escape}}
    }
}

func returnCatchPointer()->maybe *s32
{
    catch failBorrowedCapture() as e
    {
        return (catch cast(maybe *s32, e) orelse null)     // swc-expected-error {{sanity_err_borrow_escape}}
    }
    return null
}

#[Swag.NoInline]
func storeCatchView(destination: *maybe any, value: maybe any)
{
    deref destination = value
}

func storeCatchViewThroughParameter(destination: *maybe any)
{
    var errorOutcome: Swag.Error
    catch failBorrowedCapture() into errorOutcome
    let error = errorOutcome.value()
    storeCatchView(destination, error)     // swc-expected-error {{sanity_err_borrow_escape}}
}

// Forwarding two caller borrows remains valid; their relative lifetimes are checked
// where the actual destination and source are known.
#[Swag.NoInline]
func forwardCatchView(destination: *maybe any, value: maybe any)
{
    storeCatchView(destination, value)
}

func storeCatchViewInSameScope()
{
    var destination:  maybe any
    var errorOutcome: Swag.Error
    catch failBorrowedCapture() into errorOutcome
    let error = errorOutcome.value()
    forwardCatchView(ref destination, error)
    Swag.assert(destination != null)
}

func storeCatchViewThroughForwarder(destination: *maybe any)
{
    var errorOutcome: Swag.Error
    catch failBorrowedCapture() into errorOutcome
    let error = errorOutcome.value()
    forwardCatchView(destination, error)     // swc-expected-error {{sanity_err_borrow_escape}}
}

struct CapturedText
{
    bytes: [4] u8     = [65, 66, 67, 68]
    text:  maybe string
    texts: [1] string = [""]
}

impl CapturedText
{
    mtd opPostCopy()
    {
        .text     = Swag.makeString(ref .bytes[0], 4)
        .texts[0] = .text
    }
}

func failBorrowedText() fail
{
    fail CapturedText{}
}

func returnCatchTextField()->maybe string
{
    catch failBorrowedText() as e
    {
        let payload = assume cast(*const CapturedText, e)
        return payload.text     // swc-expected-error {{sanity_err_borrow_escape}}
    }
    return null
}

func returnCatchTextElement()->maybe string
{
    catch failBorrowedText() as e
    {
        let payload = assume cast(*const CapturedText, e)
        return payload.texts[0]     // swc-expected-error {{sanity_err_borrow_escape}}
    }
    return null
}

#[Swag.NoInline]
func catchTextField(error: any)->maybe string
{
    let payload = assume cast(*const CapturedText, error)
    return payload.text
}

func returnCatchTextThroughAccessor()->maybe string
{
    catch failBorrowedText() as e
    {
        return catchTextField(e)     // swc-expected-error {{sanity_err_borrow_escape}}
    }
    return null
}

// Reading scalar values and consuming views while the capture is alive are valid.
func readCatchTextInScope()->u8
{
    catch failBorrowedText() as e
    {
        let payload = assume cast(*const CapturedText, e)
        let text    = payload.text
        Swag.assert(text != null)
        return payload.bytes[0]
    }
    return 0
}

struct IndependentText
{
    text: string
}

// A known container's carrier field has its own pointee lifetime. Reading it must
// not inherit the lifetime of the local slot that happens to hold the carrier.
func returnIndependentText()->string
{
    var value   = IndependentText{"permanent"}
    let pointer = ref value
    return pointer.text
}

// Standard message accessors project any.buffer before reading their payload's text.
#[Swag.NoInline]
func catchTextBuffer(error: any)->maybe string
{
    let payload = cast(*const CapturedText, error.buffer)
    return payload.text
}

func returnCatchTextThroughBuffer()->maybe string
{
    catch failBorrowedText() as e
    {
        return catchTextBuffer(e)     // swc-expected-error {{sanity_err_borrow_escape}}
    }
    return null
}

func readCatchTextBufferInScope()
{
    catch failBorrowedText() as e { Swag.assert(catchTextBuffer(e) == "ABCD") }
}

// Choosing a shorter ordinary origin at a branch join must not hide the alternative
// whose carrier member still depends on the captured payload.
func returnJoinedCatchText(ordinaryBranch: bool)->maybe string
{
    catch failBorrowedText() as e
    {
        var ordinary = CapturedText{}
        ordinary.text = "permanent"
        var selected = assume cast(*const CapturedText, e)
        if ordinaryBranch
        {
            selected = ref ordinary
        }
        return selected.text     // swc-expected-error {{sanity_err_borrow_escape}}
    }
    return null
}

func returnIndependentJoinedText(secondBranch: bool)->string
{
    var first    = IndependentText{"first permanent text"}
    var second   = IndependentText{"second permanent text"}
    var selected = ref first
    if secondBranch
    {
        selected = ref second
    }
    return selected.text
}

struct CatchOwnerError
{
    code: s32
}

func failWithCode(value: s32) fail
{
    fail CatchOwnerError{code: value}
}

// The handler runs after the capture, so its views read the error that was just captured.
func readCaptureInHandler()->s32
{
    var error: Swag.Error
    catch failWithCode(4) into error
    {
        if error.value() is CatchOwnerError as captured
        {
            return captured.code
        }
    }

    return 0
}

func readOldCaptureInHandler()->s32
{
    var error: Swag.Error
    catch failWithCode(4) into error
    let old = error.value()
    catch failWithCode(5) into error     // swc-expected-error {{sanity_err_borrow_invalidated}}
    {
        return old == null ? 1 : 2
    }

    return 0
}

#test
{
    Swag.require(readCaptureInHandler() == 4)
}
