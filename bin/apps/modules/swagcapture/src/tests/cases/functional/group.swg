#global if #command == Swag.CompilerCommand.Test
#global private

using Swag, Core

// Group tags the selected forms with a shared id, ungroup clears it, and both are
// fully undoable. Selecting one member expands the selection to the whole group.
#test
{
    var f: HeadlessFixture
    f.setup(registerHeadlessCommands: true)
    defer f.shutdown()
    let a = test-addShape(f.capture, 0, 0, 10, 10)
    let b = test-addShape(f.capture, 20, 0, 10, 10)
    let c = test-addShape(f.capture, 40, 0, 10, 10)

    f.capture.selection.add(0)
    Swag.require(not f.capture.canGroup())
    f.capture.selection.add(1)
    Swag.require(f.capture.canGroup())
    Swag.require(not f.capture.canUngroup())

    f.capture.pushUndo(f.capture.newUndo(.Group))
    Swag.require(a.groups.count == 1)
    Swag.require(b.groups.count == 1)
    Swag.require(a.groups[0] == b.groups[0])
    Swag.require(c.groups.count == 0)
    Swag.require(f.capture.canUngroup())
    let gid = a.groups[0]

    // Selecting a single member expands to every member of its group.
    f.capture.selection.clear()
    f.capture.selection.add(0)
    f.capture.expandSelectionToGroups()
    Swag.require(f.capture.selection.count == 2)
    Swag.require(f.capture.selection.contains(0_u64))
    Swag.require(f.capture.selection.contains(1_u64))

    // A loose form stays alone.
    f.capture.selection.clear()
    f.capture.selection.add(2)
    f.capture.expandSelectionToGroups()
    Swag.require(f.capture.selection.count == 1)

    f.capture.undo()
    Swag.require(a.groups.count == 0)
    Swag.require(b.groups.count == 0)

    // Redo reuses the same minted id instead of allocating a new one.
    f.capture.redo()
    Swag.require(a.groups[0] == gid)
    Swag.require(b.groups[0] == gid)

    f.capture.selection.clear()
    f.capture.selection.add(0)
    f.capture.selection.add(1)
    f.capture.pushUndo(f.capture.newUndo(.Ungroup))
    Swag.require(a.groups.count == 0)
    Swag.require(b.groups.count == 0)
    f.capture.undo()
    Swag.require(a.groups[0] == gid)
    Swag.require(b.groups[0] == gid)
}

// Nested groups: wrapping an existing group prepends a new outer id; ungrouping pops
// one level at a time, revealing the inner group.
#test
{
    var f: HeadlessFixture
    f.setup(registerHeadlessCommands: true)
    defer f.shutdown()
    let a = test-addShape(f.capture, 0, 0, 10, 10)
    let b = test-addShape(f.capture, 20, 0, 10, 10)
    let c = test-addShape(f.capture, 40, 0, 10, 10)

    f.capture.selection.add(0)
    f.capture.selection.add(1)
    f.capture.pushUndo(f.capture.newUndo(.Group))
    let inner = a.groups[0]

    f.capture.selection.clear()
    f.capture.selection.add(0)
    f.capture.expandSelectionToGroups()
    f.capture.selection.add(2)
    f.capture.selection.sort()
    f.capture.pushUndo(f.capture.newUndo(.Group))
    let outer = a.groups[0]

    Swag.require(outer != inner)
    Swag.require(a.groups.count == 2)
    Swag.require(a.groups[0] == outer)
    Swag.require(a.groups[1] == inner)
    Swag.require(b.groups.count == 2)
    Swag.require(c.groups.count == 1)
    Swag.require(c.groups[0] == outer)

    // Any member selects the whole outer group.
    f.capture.selection.clear()
    f.capture.selection.add(2)
    f.capture.expandSelectionToGroups()
    Swag.require(f.capture.selection.count == 3)

    // Ungroup collapses the outer level, keeping the inner A+B group intact.
    f.capture.pushUndo(f.capture.newUndo(.Ungroup))
    Swag.require(a.groups.count == 1)
    Swag.require(a.groups[0] == inner)
    Swag.require(b.groups[0] == inner)
    Swag.require(c.groups.count == 0)

    f.capture.selection.clear()
    f.capture.selection.add(0)
    f.capture.expandSelectionToGroups()
    Swag.require(f.capture.selection.count == 2)
    Swag.require(f.capture.selection.contains(1_u64))

    f.capture.undo()
    Swag.require(a.groups.count == 2)
    Swag.require(c.groups.count == 1)
}

// Grouping survives a save/load round-trip, together with the id allocator.
#test
{
    var f: HeadlessFixture
    f.setup()
    defer f.shutdown()
    f.capture.width, f.capture.widthOrg   = 64
    f.capture.height, f.capture.heightOrg = 48
    f.capture.backImg = Image.create(64, 48, .BGRA8)

    let a = test-addShape(f.capture, 1, 2, 10, 11)
    discard test-addShape(f.capture, 20, 2, 10, 11)
    discard test-addShape(f.capture, 40, 2, 10, 11)

    f.capture.selection.add(0)
    f.capture.selection.add(1)
    f.capture.pushUndo(f.capture.newUndo(.Group))
    let gid    = a.groups[0]
    let nextId = f.capture.nextGroupId

    let path = testTempCapturePath()
    defer discard catch File.delete(path)
    f.capture.file    = path
    f.capture.changed = true
    expect f.capture.save()
    let loaded = expect Capture.load(path)
    defer Memory.delete(loaded)
    Swag.require(loaded.forms.count == 3)
    Swag.require(loaded.nextGroupId == nextId)

    let la: *BaseForm = loaded.forms[0]
    let lb: *BaseForm = loaded.forms[1]
    let lc: *BaseForm = loaded.forms[2]
    Swag.require(la.groups.count == 1)
    Swag.require(la.groups[0] == gid)
    Swag.require(lb.groups.count == 1)
    Swag.require(lb.groups[0] == gid)
    Swag.require(lc.groups.count == 0)
}

// Pasting a grouped selection keeps the copies grouped together but under a fresh id,
// so they never silently re-join the originals.
#test
{
    var f: HeadlessFixture
    f.setup(registerHeadlessCommands: true)
    defer f.shutdown()
    testRegisterIoActions(f.main)

    let a = test-addShape(f.capture, 10, 20, 30, 40)
    discard test-addShape(f.capture, 60, 20, 30, 40)
    f.capture.selection.add(0)
    f.capture.selection.add(1)
    f.capture.pushUndo(f.capture.newUndo(.Group))
    let origGid = a.groups[0]

    f.main.sendCommandEvent(ActionCopyPaste.Copy)

    f.capture.paintRect = Math.Rectangle{0, 0, f.capture.width, f.capture.height}
    f.capture.selection.clear()
    f.main.sendCommandEvent(ActionCopyPaste.Paste)

    Swag.require(f.capture.forms.count == 4)
    let pa: *BaseForm = f.capture.forms[2]
    let pb: *BaseForm = f.capture.forms[3]
    Swag.require(pa.groups.count == 1)
    Swag.require(pb.groups.count == 1)
    Swag.require(pa.groups[0] == pb.groups[0])
    Swag.require(pa.groups[0] != origGid)
    Swag.require(a.groups[0] == origGid)
}

// The box around a selection or a group spans every member, whatever their order: a member
// left of an earlier one widens the box instead of cutting its right side off.
#test
{
    var f: HeadlessFixture
    f.setup()
    defer f.shutdown()
    discard test-addShape(f.capture, 100, 50, 100, 20)
    discard test-addShape(f.capture, 10, 80, 20, 40)
    discard test-addShape(f.capture, 300, 200, 10, 10)

    f.capture.selection.add(0)
    f.capture.selection.add(1)
    let bound = f.capture.getSelectionBoundRect()
    Swag.require(bound.isEqualEpsilon(Math.Rectangle{10, 50, 190, 70}))

    f.capture.pushUndo(f.capture.newUndo(.Group))
    let group = f.capture.groupBoundRect(Capture.formOuterGroup(f.capture.forms[0]))
    Swag.require(group.isEqualEpsilon(bound))

    f.capture.selection.clear()
    Swag.require(f.capture.getSelectionBoundRect().isZero())
}
