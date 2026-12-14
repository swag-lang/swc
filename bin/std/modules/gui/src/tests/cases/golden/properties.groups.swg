#global if #command == Swag.CompilerCommand.Test
#global private

using Swag, Core

// Builds a grid of PropGroupData in `kind`, with a blend changed inside an open group and a fog
// density changed inside a folded one, and renders it.
func renderPropertyGroups(kind: PropertiesKind, light: bool, expandAll: bool, height: f32)->Pixel.Image
{
    var host: Testing.HeadlessHost
    host.setup(860, height)
    if light
    {
        host.theme.setLight()
    }
    else
    {
        host.theme.setDark()
    }

    host.notify(.ThemeChanged)

    var data: PropGroupData
    data.screenSpace.temporal.blend = 0.08
    data.volumetricFog.density      = 0.05

    let ctrl = PropertiesCtrl.create(ref host.root, kind: kind)
    ctrl.dockStyle = .Center
    ctrl.properties.setEditorWidth(220)
    if ctrl.properties.isGridLike()
    {
        ctrl.properties.setNameColumnWidth(190)
    }

    ctrl.addStruct(data, "3D model")
    let prop = ctrl.properties
    if expandAll
    {
        prop.expandAll()
    }
    else
    {
        let fog = unwrap findFieldItem(prop, #nameof(PropGroupData.volumetricFog))
        fog.flags.remove(.Expanded)
        prop.updateStates()
    }

    host.root.applyLayout()
    host.pump()
    return host.renderSettled()
}

// Each presentation shows its groups folded as built, then all open, five levels deep. The
// themes alternate across the cases, never within one.
#[Swag.TestTag("golden")]
#test
{
    let kinds: [4] PropertiesKind = [.List, .Grid, .Condensed, .Panel]
    let names: [4] string         = ["list", "grid", "condensed", "panel"]
    for i in 4
    {
        for open in 2
        {
            let light = (i + open) % 2 == 0
            var image = renderPropertyGroups(kinds[i], light: light, expandAll: open == 1, height: 900)
            let name  = Format.toString("properties.groups.%.%.%", names[i], open == 1 ? "open" : "folded", light ? "paper" : "ink")
            Pixel.Testing.assertImageGolden(ref image, name.toString())
        }
    }
}
