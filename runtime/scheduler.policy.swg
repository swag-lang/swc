#global namespace Swag
#global #[Swag.StrictSafety, Swag.NeverLocks]

// Resolve every request through the same policy, including a return to automatic after startup.
#[Swag.NoDoc]
internal func schedulerWorkerTarget(requested, hardware: u32, threadLimit: u32 = 0)->u32
{
    let available = Swag.max(hardware, 1)
    let target    = requested != 0 ? requested : Swag.max(available - 1, 1)
    let ceiling   = Swag.min(available, MaxWorkers)
    return Swag.min(target, threadLimit != 0 ? Swag.min(ceiling, threadLimit) : ceiling)
}

// Parse the launch-time ceiling without an allocator or a standard-library dependency.
#[Swag.NoDoc]
internal func parseRuntimeThreadLimit(value: string)->(u32, bool)
{
    if value.count > 10
    {
        return (0, false)
    }

    var result = 0_u32
    for digit in value
    {
        if digit < '0' or digit > '9'
        {
            return (0, false)
        }

        let number = cast(u32, digit - '0')
        if result > (Swag.U32.Max - number) / 10
        {
            return (0, false)
        }

        result = result * 10 + number
    }

    return (result, true)
}
