#global private

struct GlobalFunctionBindingError
{
    using base: Swag.BaseError
    code:       s32 = 0
}

alias ErrorPathBindingVerifierFn = func()

var g_ErrorPathBindingVerifier: ErrorPathBindingVerifierFn = ref verifyGlobalFunctionBindingErrorPath

func verifyGlobalFunctionBindingErrorPath()
{
    catch raiseGlobalFunctionBindingError(17)
}

func raiseGlobalFunctionBindingError(code: s32) fail
{
    fail GlobalFunctionBindingError{code: code}
}
