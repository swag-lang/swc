#global if #command == Swag.CompilerCommand.Test
#global private

using Core, Gui, Viewers

func midiNoteNode(nodes: [..] const Accessibility.Node, address: u64)->maybe *const Accessibility.Node
{
    for ref node in nodes where node.id.role == .Cell and node.id.address == address
    {
        return node
    }

    return null
}

#test
{
    var document = Midi.Document{title: "Reading test", division: 480, durationTicks: 15360, minKey: 36, maxKey: 64}
    document.tracks.add({name: "Piano", noteCount: 3})
    document.tracks.add({name: "Drums", noteCount: 1})
    document.notes.add({startTick: 0, endTick: 480, key: 60, velocity: 80})
    document.notes.add({startTick: 0, endTick: 480, key: 60, velocity: 80})
    document.notes.add({startTick: 480, endTick: 960, key: 64, velocity: 72})
    document.notes.add({startTick: 960, endTick: 1080, track: 1, channel: 9, key: 36, velocity: 91})

    var host: Testing.HeadlessHost
    host.setup(960, 600)
    defer host.shutdown()
    let roll = Midi.RollView.create(ref host.root, #move document)
    host.root.applyLayout()
    roll.refreshLayout()

    let source = unwrap Accessibility.source(roll)
    let nodes  = source.snapshot()
    let first  = unwrap midiNoteNode(nodes.toSlice(), 0)
    let unison = unwrap midiNoteNode(nodes.toSlice(), 1)
    let drum   = unwrap midiNoteNode(nodes.toSlice(), 3)
    Swag.require(nodes[0].id.role == .Grid and nodes[0].id == first.parent)
    Swag.require(first.id != unison.id and first.name == "C4" and first.value == unison.value)
    Swag.require(Utf8.contains(first.value, "Piano") and Utf8.contains(first.value, "480"))
    Swag.require(drum.name == Midi.percussionName(36) and Utf8.contains(drum.value, "91"))

    Swag.require(source.perform(nodes[0].id, .Focus))
    host.keyPress(.Enter)
    Swag.require(roll.selectedNote == 0)
    host.keyPress(.Right)
    Swag.require(roll.selectedNote == 1)
    host.keyPress(.Up)
    Swag.require(roll.selectedNote == 2)
    Swag.require(source.perform(first.id, .Focus))
    let selection = source.snapshot()
    let selected  = unwrap midiNoteNode(selection.toSlice(), 0)
    Swag.require(not selected.bounds.isEmpty())
    let picture = host.render()
    let center  = selected.bounds.center()
    Swag.require(picture.pixelColor(cast(s32, center.x), cast(s32, center.y)) == roll.themeColors().arc)

    roll.applyZoom(4)
    roll.scroll.setScrollPos(roll.timelineWidth, 0)
    let scrolled = source.snapshot()
    let retained = unwrap midiNoteNode(scrolled.toSlice(), 0)
    Swag.require(retained.state.has(.Offscreen | .Focused | .Selected) and retained.bounds.isEmpty())
    Swag.require(source.perform(first.id, .Focus))

    roll.setTrack(1)
    Swag.require(roll.selectedNote == Swag.U64.Max and not source.perform(first.id, .Focus))
    Swag.require(source.perform(drum.id, .Focus))
    host.keyPress(.Escape)
    Swag.require(roll.selectedNote == Swag.U64.Max)
    roll.setMode(.Tracks)
    Swag.require(source.snapshot().isEmpty() and not source.perform(drum.id, .Focus))
}
