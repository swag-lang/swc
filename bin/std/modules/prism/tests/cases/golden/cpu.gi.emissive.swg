#global private

using Core, Core.Math

// Rooms lit by their own emissive strips alone, with the sky off: probes carry the light of the
// strips to the walls, and the screen reflects it in the metal. Each image is exact and differs
// from the one without probes and screen-space lighting, and the three materials of a room differ.
#[Swag.TestTag("golden")]
#test
{
    let device = expect openCpuTestDevice()
    defer closeCpuTestDevice(device)
    let gpu: IDevice = device

    let relayDark   = checkGiCase(gpu, {fixture: "relay-dark", golden: "relay-dark", exposure: 20, environment: 0})
    let relayGold   = checkGiCase(gpu, {fixture: "relay-gold", golden: "relay-gold", exposure: 6, environment: 0})
    let relaySilver = checkGiCase(gpu, {fixture: "relay-silver", golden: "relay-silver", exposure: 6, environment: 0})
    let arcadeDark  = checkGiCase(gpu, {fixture: "arcade-dark", golden: "arcade-dark", exposure: 6, environment: 0})
    let arcadeGlow  = checkGiCase(gpu, {fixture: "arcade-glow", golden: "arcade-glow", exposure: 6, environment: 0, hostImage: true})
    let arcadeGold  = checkGiCase(gpu, {fixture: "arcade-gold", golden: "arcade-gold", exposure: 6, environment: 0, hostImage: true})

    Swag.check(relayDark != relayGold and relayGold != relaySilver and relayDark != relaySilver)
    Swag.check(arcadeDark != arcadeGlow and arcadeGlow != arcadeGold and arcadeDark != arcadeGold)
}
