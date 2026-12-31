#global #[Swag.StrictSafety]
#global private

#test
{
    let device = TracedTrial.open(true)
    defer CpuDevice.close(device)
    requireProbeSheetTransmission(device)
}
