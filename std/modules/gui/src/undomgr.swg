#global public

using Core

// A small, reusable undo/redo manager for GUI applications.
//
// It is command-based and completely agnostic of *what* it undoes: each step is an
// `IUndoCommand` whose `redo`/`undo` apply and revert one atomic change. The manager owns
// the commands (heap allocated), keeps them on a linear timeline, and truncates the redo
// tail when a new command is pushed after some undos.
//
// Commands can be grouped into a single user-visible step through a shared serial: `undo`
// and `redo` process every command that shares the serial of the timeline edge in one shot
// (so "align 5 shapes" is one undo). Use `newSerial` to get a fresh group id and pass it to
// `pushCmd` for every command of the group; zero gives a command a fresh group of its own.
//
// Property grids and editors build on this by wrapping `pushCmd` with their own command
// structs implementing `IUndoCommand`.

// One atomic, reversible change owned by an [[Gui.UndoManager]].
interface IUndoCommand
{
    // Applies or reapplies the change.
    mtd redo()

    // Reverts the change.
    mtd undo()
}

#[Swag.Opaque]
internal struct UndoStep
{
    public
    {
        serial: u64     // Group identifier shared by commands undone together.
        cmd:    IUndoCommand     // Owned reversible command.
    }
}

// Owns a linear undo/redo timeline with optional command grouping.
struct UndoManager
{
    steps:     Array!{UndoStep}     // Owned timeline, including its redo tail.
    next:      u64     // Index immediately after the last applied command.
    serialGen: u64     // Last allocated command-group identifier.
}

impl UndoManager
{
    // Releases resources owned by this value.
    mtd opDrop()
    {
        .clear()
    }

    // Drops every owned command and resets the timeline.
    mtd clear()
    {
        for ref s in .steps
        {
            Memory.delete(s.cmd.buffer, Swag.kindOf(s.cmd))
        }

        .steps.clear()
        .next      = 0
        .serialGen = 0
    }

    // Returns a fresh group identifier for commands that must be undone and redone together.
    mtd newSerial()->u64
    {
        .serialGen += 1
        return .serialGen
    }

    // Returns the number of commands on the timeline, including the redo tail.
    mtd const count()->u64 => .steps.count

    // Returns the number of commands currently applied.
    mtd const appliedCount()->u64 => .next

    // Reports whether at least one command group can be undone.
    mtd const canUndo()->bool => .next != 0

    // Reports whether at least one command group can be redone.
    mtd const canRedo()->bool => .next != .steps.count

    // Pushes `cmd` onto the timeline and takes ownership of it.
    //
    // `cmd` must view a heap-allocated command; the manager releases it. Any redo tail is
    // discarded first and its commands are released. `serial` groups this command with the
    // others sharing the same value, and zero gives it a fresh group of its own. With `apply`,
    // the command's `redo` runs right away to make the change effective; pass false when the
    // caller has already applied it.
    mtd pushCmd(cmd: IUndoCommand, serial: u64 = 0, apply = true)
        where .steps keeps cmd
        where ends .steps
        where ends cmd
    {
        // Discard the redo tail.
        while .steps.count > .next
        {
            let back = .steps.popBack()
            Memory.delete(back.cmd.buffer, Swag.kindOf(back.cmd))
        }

        let s = serial != 0 ? serial : .newSerial()
        .steps.add(UndoStep{s, cmd})
        .next = .steps.count

        if apply
        {
            cmd.redo()
        }
    }

    // Pushes a heap copy of `cmd` as a group of its own and applies it.
    //
    // `T` must implement [[Gui.IUndoCommand]]. This is the single-command convenience form of
    // [[Gui.UndoManager.pushCmd]].
    mtd push!{T}(cmd: T)
    {
        let p = Memory.new!{T}()
        deref p = cmd
        .pushCmd(p, 0, true)
    }

    // Reverts the previous command group, if any.
    mtd undo()
    {
        if not .canUndo()
        {
            return
        }

        let serial = .steps[.next - 1].serial
        while .next and .steps[.next - 1].serial == serial
        {
            .next -= 1
            .steps[.next].cmd.undo()
        }
    }

    // Reapplies the next command group, if any.
    mtd redo()
    {
        if not .canRedo()
        {
            return
        }

        let serial = .steps[.next].serial
        while .next != .steps.count and .steps[.next].serial == serial
        {
            .steps[.next].cmd.redo()
            .next += 1
        }
    }
}
