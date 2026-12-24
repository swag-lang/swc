#global private

func failDeferredCapture() fail
{
    fail 7
}

func captureIsNotVisibleBeforeDefer()
{
    discard error     // swc-expected-error {{sema_err_unknown_symbol}}
    defer catch failDeferredCapture() as e
    {
        discard e
    }
}

func captureIsNotVisibleAfterDefer()
{
    defer catch failDeferredCapture() as e
    {
        discard e
    }
    discard error     // swc-expected-error {{sema_err_unknown_symbol}}
}
