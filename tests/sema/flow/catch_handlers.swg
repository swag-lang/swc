#global private

func scopedCatchValue()->s32 fail
{
    fail 7
}

// The name 'as e' declares exists only in the handler or replacement of its own 'catch'.
func errOutsideHandler()
{
    discard catch scopedCatchValue()
    discard e     // swc-expected-error {{sema_err_unknown_symbol}}
}

func handlerCannotFallThrough()
{
    var handled = false
    let value   = catch scopedCatchValue() { handled = true }     // swc-expected-error {{sema_err_catch_handler_needs_exit}}
    discard value, handled
}

func captureDoesNotLeak()
{
    discard catch scopedCatchValue() as e orelse doNotKeep(e)
    discard e     // swc-expected-error {{sema_err_unknown_symbol}}
}

func doNotKeep(error: maybe any)->s32
{
    discard error
    return 0
}

// A persistent capture keeps the error; the read result resumes with its default value.
func persistentCaptureResumesWithDefault()
{
    var owner: Swag.Error
    let value = catch scopedCatchValue() into owner orelse 0
    discard value
}

func bindingEndsWithItsCatch()
{
    discard catch scopedCatchValue() as e
    {
        discard e
    }
    discard e     // swc-expected-error {{sema_err_unknown_symbol}}
}

func persistentCaptureNeedsErrorOwner()
{
    var value: s32
    discard catch scopedCatchValue() into value     // swc-expected-error {{sema_err_catch_owner_not_error_variable}}
}
