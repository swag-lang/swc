#global #[Swag.StrictSafety]
#global internal
#global namespace Driver

using Core

// Answers the questions of the documentation of a module with what a compilation of its sources found.
#[Swag.NoCopy]
struct DocumentedFacts
{
    facts:   Semantic.SourceFacts
    sources: [..] const Doc.Source = []     // Those of the module, in the order that the compilation read them
    first:   u32     // Index of the first one in the facts
}

impl DocumentedFacts
{
    private mtd const keyOf(source, place: u32)->u64 => Semantic.factKey(.first + source, place)
}

impl Doc.ISemantics for DocumentedFacts
{
    mtd const impl appendType(result: *String, source: u32, node: NodeId, name: string)->Doc.Answer
        where ends result.buffer
    {
        let tree  = ref .sources[source].syntax.tree
        let isOne = tree.kindOf(node) == .SingleVarDecl
        var token = isOne ? tree.slot(node, 0) : NoToken
        if tree.kindOf(node) == .MultiVarDecl
        {
            for other in tree.listOf(node, 0) where .sources[source].text.slice(.sources[source].syntax.tokens.items[other].start, .sources[source].syntax.tokens.lengthOf(other)) == name
            {
                token = other
                break
            }
        }

        let known = .facts.fields.tryFind(.keyOf(source, token))
        if known == null
        {
            return .Unknown
        }

        result.append(known.value)
        return .Yes
    }

    mtd const impl findName(source: u32, node: NodeId, name: *string)->Doc.Answer
        where name keeps .facts.names
    {
        let known = .facts.names.tryFind(.keyOf(source, node))
        if known == null or known.value.isEmpty()
        {
            return .Unknown
        }

        deref name = known.value.toString()
        return .Yes
    }

    mtd const impl evaluate(source: u32, node: NodeId)->Doc.Answer
    {
        let known = .facts.conditions.tryFind(.keyOf(source, node))
        return known == null or known.value == .Both ? .Unknown : known.value == .Yes ? .Yes : .No
    }
}
