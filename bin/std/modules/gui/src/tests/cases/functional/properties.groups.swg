#global if #command == Swag.CompilerCommand.Test
#global private

using Swag, Core

func groupGrid(host: *Testing.HeadlessHost, kind: PropertiesKind, data: *PropGroupData)->*Properties
{
    let prop = Properties.create(ref host.root, {0, 0, 600, 900}, kind)
    prop.addStruct(deref data)
    host.root.applyLayout()
    host.pump()
    return prop
}

// In every presentation a nested structure is a group that folds: the first level opens, a
// deeper one starts folded and hides its fields.
#test
{
    for kind in PropertiesKindValues
    {
        var host: Testing.HeadlessHost
        host.setup(640, 920)
        var data: PropGroupData
        let prop     = groupGrid(ref host, kind, ref data)
        let shading  = unwrap findFieldItem(prop, #nameof(PropGroupData.screenSpace))
        let temporal = unwrap findFieldItem(prop, #nameof(PropGroupShading.temporal))
        let blend    = unwrap findFieldItem(prop, #nameof(PropGroupTemporal.blend))
        Swag.require(shading.flags.has(.Group) and prop.canCollapse(shading))
        Swag.require(shading.flags.has(.Expanded) and shading.line.isVisible())
        Swag.require(temporal.flags.has(.Group) and not temporal.flags.has(.Expanded))
        Swag.require(temporal.line.isVisible() and not blend.line.isVisible())

        prop.expandAll()
        Swag.require(temporal.flags.has(.Expanded) and blend.line.isVisible())
        Swag.require(temporal.guideEnd != null)

        prop.collapseAll()
        Swag.require(not shading.flags.has(.Expanded) and not temporal.line.isVisible())
    }
}

// A category is a heading in a list or a panel, and never folds there.
#test
{
    var host: Testing.HeadlessHost
    host.setup(640, 920)
    var data: PropGroupData
    let prop     = groupGrid(ref host, .List, ref data)
    let exposure = unwrap findFieldItem(prop, #nameof(PropGroupData.exposure))
    let lighting = unwrap exposure.parent
    Swag.require(lighting.flags.has(.Category) and not prop.canCollapse(lighting))
}

// A list or a panel moves the fields of a group in by one chevron slot per enclosing group.
#test
{
    for kind in [PropertiesKind.List, PropertiesKind.Panel]
    {
        var host: Testing.HeadlessHost
        host.setup(640, 920)
        var data: PropGroupData
        let prop     = groupGrid(ref host, kind, ref data)
        let exposure = unwrap findFieldItem(prop, #nameof(PropGroupData.exposure))
        let shading  = unwrap findFieldItem(prop, #nameof(PropGroupData.screenSpace))
        let temporal = unwrap findFieldItem(prop, #nameof(PropGroupShading.temporal))
        let blend    = unwrap findFieldItem(prop, #nameof(PropGroupTemporal.blend))
        let slot     = prop.groupSlot()
        Swag.require(shading.line.padding.x == exposure.line.padding.x)
        Swag.require(temporal.line.padding.x == exposure.line.padding.x + slot)
        Swag.require(blend.line.padding.x == exposure.line.padding.x + 2 * slot)
    }
}

// The `enabled` field of a group moves into the header: its row hides, the header box mirrors
// it in both directions, and its description goes with it.
#test
{
    for kind in PropertiesKindValues
    {
        var host: Testing.HeadlessHost
        host.setup(640, 920)
        var data: PropGroupData
        let prop       = groupGrid(ref host, kind, ref data)
        let reflection = unwrap findFieldItem(prop, #nameof(PropGroupData.tracedReflections))
        let sw         = unwrap reflection.groupSwitch
        Swag.require(sw.flags.has(.GroupSwitch) and sw.parent == reflection)
        Swag.require(not sw.line.isVisible())
        Swag.require(reflection.switchCheck != null and not reflection.switchCheck.isChecked())
        Swag.require(reflection.description == "Applies when a scene is next loaded.")
        Swag.require(prop.isGroupOff(reflection))
        Swag.require(prop.groupSummary(reflection) == strings().prop_GroupOff)

        // Ticking the header writes the field.
        reflection.switchCheck.toggle()
        Swag.require(data.tracedReflections.enabled and sw.checkBox.isChecked())
        Swag.require(not prop.isGroupOff(reflection))

        // A value written elsewhere comes back to the header.
        data.tracedReflections.enabled = false
        prop.refresh()
        Swag.require(not reflection.switchCheck.isChecked())

        // A group with no such field has no box.
        let temporal = unwrap findFieldItem(prop, #nameof(PropGroupShading.temporal))
        Swag.require(temporal.groupSwitch == null)
    }
}

// The fields under a group switched off fade, and come back when it is on again.
#test
{
    var host: Testing.HeadlessHost
    host.setup(640, 920)
    var data: PropGroupData
    let prop       = groupGrid(ref host, .List, ref data)
    let reflection = unwrap findFieldItem(prop, #nameof(PropGroupData.tracedReflections))
    let roughness  = unwrap findFieldItem(prop, #nameof(PropGroupReflections.maxRoughness))
    let exposure   = unwrap findFieldItem(prop, #nameof(PropGroupData.exposure))
    Swag.require(roughness.faded and not exposure.faded and not reflection.faded)

    reflection.switchCheck.toggle()
    Swag.require(not roughness.faded)
}

// A folded group counts its settings, or the ones changed from their defaults; an open one
// says nothing.
#test
{
    var host: Testing.HeadlessHost
    host.setup(640, 920)
    var data: PropGroupData
    data.screenSpace.temporal.blend = 0.08
    let prop     = groupGrid(ref host, .Grid, ref data)
    let temporal = unwrap findFieldItem(prop, #nameof(PropGroupShading.temporal))
    let detail   = unwrap findFieldItem(prop, #nameof(PropGroupShading.detail))
    let counts   = prop.groupCounts(temporal)
    Swag.require(counts.settings == 3 and counts.changed == 1)
    Swag.require(prop.groupSummary(temporal) == Format.toString(strings().prop_GroupChangedOne, 1))

    // The settings of a nested group count, the hoisted switch of a group does not.
    Swag.require(prop.groupCounts(detail).settings == 4)
    Swag.require(prop.groupSummary(detail) == Format.toString(strings().prop_GroupSettingMany, 4))

    temporal.flags.add(.Expanded)
    prop.updateStates()
    Swag.require(prop.groupSummary(temporal).isEmpty())
}

// The grid keeps the open state of each group when it builds its rows again.
#test
{
    var host: Testing.HeadlessHost
    host.setup(640, 920)
    var data: PropGroupData
    let prop     = groupGrid(ref host, .List, ref data)
    var temporal = unwrap findFieldItem(prop, #nameof(PropGroupShading.temporal))
    var shading  = unwrap findFieldItem(prop, #nameof(PropGroupData.screenSpace))
    temporal.flags.add(.Expanded)
    shading.flags.remove(.Expanded)
    prop.updateStates()

    prop.clear()
    prop.addStruct(data)
    temporal = unwrap findFieldItem(prop, #nameof(PropGroupShading.temporal))
    shading  = unwrap findFieldItem(prop, #nameof(PropGroupData.screenSpace))
    Swag.require(temporal.flags.has(.Expanded) and not shading.flags.has(.Expanded))
}

// A press on the chevron of a list group folds it; a double click on its header does too.
#test
{
    var host: Testing.HeadlessHost
    host.setup(640, 920)
    var data: PropGroupData
    let prop     = groupGrid(ref host, .List, ref data)
    let temporal = unwrap findFieldItem(prop, #nameof(PropGroupShading.temporal))
    let rect     = temporal.line.surfaceRect()
    let x        = rect.x + prop.groupGuideX(temporal)
    let y        = rect.y + prop.headLineCenterY(temporal)
    Swag.require(prop.hitsDisclosure(temporal, {}, {x, y}))
    Swag.require(not prop.hitsDisclosure(temporal, {}, {x + prop.groupSlot() * 2, y}))
}

// Opening and folding go through one method, which reports each change.
#test
{
    var host: Testing.HeadlessHost
    host.setup(640, 920)
    var data:    PropGroupData
    let prop = groupGrid(ref host, .List, ref data)
    var changes: u32
    prop.sigExpandedChanged += func|changes = ref changes|(_) { deref changes += 1 }

    let temporal = unwrap findFieldItem(prop, #nameof(PropGroupShading.temporal))
    let exposure = unwrap findFieldItem(prop, #nameof(PropGroupData.exposure))
    prop.setItemExpanded(temporal, true)
    Swag.require(temporal.flags.has(.Expanded) and changes == 1)
    prop.setItemExpanded(temporal, true)
    prop.setItemExpanded(exposure, true)
    Swag.require(changes == 1 and not exposure.flags.has(.Expanded))
}

// The menu of a group header folds it and switches it, through the same operations.
#test
{
    var host: Testing.HeadlessHost
    host.setup(640, 920)
    var data: PropGroupData
    let prop       = groupGrid(ref host, .Grid, ref data)
    let reflection = unwrap findFieldItem(prop, #nameof(PropGroupData.tracedReflections))
    let temporal   = unwrap findFieldItem(prop, #nameof(PropGroupShading.temporal))

    prop.menuItem = reflection
    var state = prop.sendComputeCommandStateEvent(ActionProperties.SwitchGroup)
    Swag.require(not state.disabled and state.name == strings().prop_TurnOn)
    prop.sendCommandEvent(ActionProperties.SwitchGroup)
    Swag.require(data.tracedReflections.enabled and reflection.switchCheck.isChecked())

    prop.sendCommandEvent(ActionProperties.ToggleGroup)
    Swag.require(not reflection.flags.has(.Expanded))

    prop.menuItem = temporal
    state         = prop.sendComputeCommandStateEvent(ActionProperties.SwitchGroup)
    Swag.require(state.disabled)
    Swag.require(not prop.switchGroup(temporal, true))
}

// Space on a header with a switch turns the group on and off; Left and Right fold and open it.
#test
{
    var host: Testing.HeadlessHost
    host.setup(640, 920)
    var data: PropGroupData
    let prop       = groupGrid(ref host, .Grid, ref data)
    let reflection = unwrap findFieldItem(prop, #nameof(PropGroupData.tracedReflections))
    prop.setSelItem(reflection)
    prop.focusNavigation()

    host.keyPress(.Space)
    Swag.require(data.tracedReflections.enabled)
    host.keyPress(.Space)
    Swag.require(not data.tracedReflections.enabled)

    host.keyPress(.Left)
    Swag.require(not reflection.flags.has(.Expanded))
    host.keyPress(.Right)
    Swag.require(reflection.flags.has(.Expanded))
}

// The open state of the groups goes from one grid to another as text, which a host keeps with
// its settings.
#test
{
    var host: Testing.HeadlessHost
    host.setup(640, 920)
    var data: PropGroupData
    let first    = groupGrid(ref host, .List, ref data)
    let temporal = unwrap findFieldItem(first, #nameof(PropGroupShading.temporal))
    let fog      = unwrap findFieldItem(first, #nameof(PropGroupData.volumetricFog))
    first.setItemExpanded(temporal, true)
    first.setItemExpanded(fog, false)
    let states = first.groupStates()
    Swag.require(states.contains("+") and states.contains("-"))

    // Before the rows are built.
    let second = Properties.create(ref host.root, {0, 0, 600, 900}, .Grid)
    second.setGroupStates(states)
    second.addStruct(data)
    Swag.require((unwrap findFieldItem(second, #nameof(PropGroupShading.temporal))).flags.has(.Expanded))
    Swag.require(not (unwrap findFieldItem(second, #nameof(PropGroupData.volumetricFog))).flags.has(.Expanded))

    // After the rows are built, and with lines that are not states.
    let third = groupGrid(ref host, .Panel, ref data)
    third.setGroupStates("noise\n\n")
    third.setGroupStates(states)
    Swag.require((unwrap findFieldItem(third, #nameof(PropGroupShading.temporal))).flags.has(.Expanded))
    Swag.require(third.groupStates() == states)
}
