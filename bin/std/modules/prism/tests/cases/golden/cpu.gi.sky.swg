#global private

using Core, Core.Math

// Rooms lit by the sky above them: probes and the screen darken what the roof hides, the
// reflectors show the room, and the CPU device opens no GPU. Each image is exact and
// differs from the one without probes and screen-space lighting.
#[Swag.TestTag("golden")]
#test
{
    let device = expect openCpuTestDevice()
    defer closeCpuTestDevice(device)
    let gpu: IDevice = device

    let forge    = checkGiCase(gpu, {fixture: "forge-mirror", golden: "forge-mirror", hostImage: true})
    let cove     = checkGiCase(gpu, {fixture: "salon-cove", golden: "salon-cove", hostImage: true})
    let blackout = checkGiCase(gpu, {fixture: "light-well-blackout", golden: "light-well-blackout", hostImage: true})
    let oculus   = checkGiCase(gpu, {fixture: "light-well-oculus", golden: "light-well-oculus", hostImage: true})
    let black    = checkGiCase(gpu, {fixture: "periscope-black", golden: "periscope-black", hostImage: true})
    let silver   = checkGiCase(gpu, {fixture: "periscope-silver", golden: "periscope-silver", hostImage: true})

    // The probes of a second renderer, traced by the same rays, give the same bytes.
    let item   = GiCase{fixture: "forge-mirror", golden: "forge-mirror"}
    let first  = expect renderGi(gpu, "forge-mirror.glb", 64, giCaseSettings(item, true), 3)
    let second = expect renderGi(gpu, "forge-mirror.glb", 64, giCaseSettings(item, true), 3)
    Swag.check(hashOf(ref first) == hashOf(ref second), "the probes are not deterministic")

    // The oculus lets the sky into the well, and the silver periscope reflects it where the black
    // one does not.
    Swag.check(blackout != oculus)
    Swag.check(black != silver)
    Swag.check(forge != cove)
}
