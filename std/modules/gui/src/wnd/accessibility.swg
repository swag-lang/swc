#global #[Swag.StrictSafety]
#global public
#global namespace Accessibility

using Core

// Describes the purpose of a virtual node inside a control.
enum Role
{
    Grid        // A control whose content is arranged in rows and cells.
    Row         // One row in a grid.
    Cell        // One addressable item in a row.
    Graphic     // An image or drawing with a name and optional description.
    Button      // An action that can be invoked.
}

// Identifies a node in one source independently of its position on screen.
#[Swag.Operators(opEquals)]
struct NodeId
{
    public
    {
        role:    Role     // Distinguishes nodes that share a logical address.
        address: u64      // Address in the source's logical coordinate system.
    }
}

// Describes the state of a node at the time it was captured.
#[Swag.EnumFlags]
enum State
{
    None            // No state flags are set.
    Focused         // This is the source's current keyboard focus.
    Selected        // This item belongs to the source selection.
    Offscreen       // The node is kept addressable while its bounds are outside the viewport.
    Unavailable     // The data for the node could not be read.
}

// Lists operations a source can perform through its existing control behavior.
#[Swag.EnumFlags]
enum Action
{
    None       // There is no available operation.
    Focus      // Move keyboard focus to the node.
    ExtendSelection     // Extend the current selection to the node.
    Copy       // Copy the active selection in the source's default format.
    Invoke     // Run the named action.
}

// Owns the current description of one node, independently of the source's lifetime.
struct Node
{
    public
    {
        id:      NodeId             // Stable key within the source.
        parent:  NodeId             // Parent key, equal to `id` for the root.
        name:    String             // Localized name of the node.
        value:   String             // Localized or domain-specific reading, when available.
        bounds:  Math.Rectangle     // Clipped bounds in logical surface coordinates, empty offscreen.
        state:   State              // Current state flags.
        actions: Action             // Operations available at capture time.
    }
}

// Exposes the virtual content of a GUI control to callers on its application thread.
interface ISource
{
    // Returns a bounded snapshot in parent-before-child order, including the focused node.
    mtd snapshot()->Array!{Node}

    // Performs one supported action on `id` and returns whether it was accepted.
    mtd perform(id: NodeId, action: Action)->bool
}

// Borrows a visible window's accessibility source when its concrete control provides one.
//
// Use the result on the window's application thread while the window remains alive. Resolve it
// again after replacing the control. Ordinary windows can return `null`.
func source(window: *Wnd)->maybe ISource
{
    if window.isPendingDestroy or not window.isVisible()
    {
        return null
    }

    #[Swag.Trusted("The address is that of the object of the window interface, and the kind is the type that the same interface gives")]
    return Swag.makeInterface(window.itf.buffer, Swag.kindOf(window.itf), ISource)
}
