#global #[Swag.StrictSafety]
#global private

#[Swag.TestTag("integration.renderer.vulkan.probesheets")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    if not device.features().compute
    {
        reportSkippedCase()
        return
    }

    requireProbeSheetTransmission(device)
    Swag.require(device.stats().stateMismatches == 0 and device.stats().validationMessages == 0)
}
