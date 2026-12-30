#global #[Swag.StrictSafety]
#global internal
#global namespace Semantic

// Returns what a named slot of a node holds, such as `Slot.IfStmt.Then`.
func child!{E}(tree: *const SyntaxTree, node: NodeId, slot: E)->u32
    where never writes
{
    return tree.slotAt(node, cast(u32, slot))
}

// Returns the list a named slot of a node holds, such as `Slot.CallExpr.Arguments`.
func childList!{E}(tree: *const SyntaxTree, node: NodeId, slot: E)->[..] const u32
    where result from tree.pool
    where never writes
{
    return tree.list(tree.slotAt(node, cast(u32, slot)))
}
