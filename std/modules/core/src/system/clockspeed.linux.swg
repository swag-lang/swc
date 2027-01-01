#global if #os == Swag.TargetOs.Linux
#global namespace Hardware
#global #[Swag.StrictSafety, Swag.NeverLocks]

internal struct ProcessorClockState
{
}

internal impl ProcessorClockState
{
    mtd sample()->ClockSpeed => {}
}

// Returns zeros: Linux has no common interface for the clock of a graphics processor.
public func graphicsClock(luid: u64)->ClockSpeed
{
    discard luid
    return {}
}
