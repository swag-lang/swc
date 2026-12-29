#global #[Swag.StrictSafety]
#global private

using Swag

func assertInvalidProcessTimeout(timeout: Time.Duration)
{
    var process: Env.Process
    requireError(try process.tryWaitForExit(timeout), Errors.BadParameterError, "process timeout is outside the supported range")
}

// Timeout validation precedes any process-handle access and has no process side effects.
#test
{
    assertInvalidProcessTimeout(Time.Duration.fromSeconds(Swag.F64.Max))
}
