#global #[Swag.StrictSafety]
#global private

using Core, Core.Math

// Rooms lit by spot lights through a diffuser, with the sky off: probes carry the light to the
// walls, and the screen reflects it in the metal. Each image is exact and differs from the one
// without probes and screen-space lighting, and the three materials differ.
#[Swag.TestTag("golden")]
#test
{
    let device = expect openCpuGoldenDevice()
    defer closeCpuTestDevice(device)
    let gpu: IDevice = device

    let dark   = checkGiCase(gpu, {fixture: "uplink-dark", golden: "uplink-dark", exposure: 6, environment: 0})
    let gold   = checkGiCase(gpu, {fixture: "uplink-gold", golden: "uplink-gold", exposure: 6, environment: 0})
    let silver = checkGiCase(gpu, {fixture: "uplink-silver", golden: "uplink-silver", exposure: 6, environment: 0})

    Swag.check(dark != gold and gold != silver and dark != silver)
}
