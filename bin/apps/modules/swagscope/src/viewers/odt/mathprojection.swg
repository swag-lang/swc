#global internal
#global namespace Viewers.Odt

using Core

// Projects simple MathML as inert inline markup. An unsupported node leaves the frame's normal fallback in force.
func inlineMath(parts: *const Package.PartReader, reference: string)->String
{
    let directory = Package.resolvePath("", reference)
    if directory.isEmpty()
    {
        return {}
    }

    let source = catch parts.text(Format.toString("%/content.xml", directory), required: false, limit: 8192) orelse {}
    var scan   = Package.Scanner.create(source)
    var token: Package.Token
    if not nextMathToken(ref scan, ref token) or
       not token.isElement("math") or
       token.kind != .Start or
       token.empty or
       token.attribute("xmlns") != "http://www.w3.org/1998/Math/MathML"
    {
        return {}
    }

    if not nextMathToken(ref scan, ref token)
    {
        return {}
    }

    let semantics = token.isElement("semantics") and token.kind == .Start and not token.empty
    if semantics and not nextMathToken(ref scan, ref token)
    {
        return {}
    }

    let html = mathNode(ref scan, ref token, 0)
    if not html.isEmpty() and
       nextMathToken(ref scan, ref token) and
       ((token.kind == .End and token.isElement(semantics ? "semantics" : "math")) or
        (semantics and token.kind == .Start and token.isElement("annotation")))
    {
        return Format.toString("<span style=\"display:inline-block;margin:0 0.15em;white-space:nowrap\">%</span>", html)
    }

    return {}
}

private func nextMathToken(scan: *Package.Scanner, token: *Package.Token)->bool
{
    while scan.next(token)
    {
        if token.kind != .Text or Latin1.trim(token.text).count
        {
            return true
        }
    }

    return false
}

private func mathNode(scan: *Package.Scanner, node: *const Package.Token, depth: u32)->String
{
    if node.kind != .Start or node.empty or depth >= 16
    {
        return {}
    }

    let leaf = node.isElement("mi") or node.isElement("mn") or node.isElement("mo") or node.isElement("mtext")
    let row  = node.isElement("mrow")
    let sub  = node.isElement("msub") or node.isElement("msubsup")
    let sup  = node.isElement("msup") or node.isElement("msubsup")
    if not leaf and not row and not sub and not sup
    {
        return {}
    }

    var children: Array!{String}
    var text:     String
    var token:    Package.Token
    while nextMathToken(scan, ref token)
    {
        if token.kind == .End and token.name == node.name
        {
            if leaf
            {
                if node.isElement("mi") and
                   node.attribute("mathvariant") == "italic" and
                   not text.isEmpty()
                {
                    return Format.toString("<i>%</i>", text)
                }

                return text
            }

            if row
            {
                for child in children
                {
                    text += deref child
                }

                return text
            }

            if sub and sup and children.count == 3
            {
                return Format.toString("%<span style=\"display:inline-flex;flex-direction:column;margin-bottom:-0.24em;font-size:75%%;line-height:0.8\"><span>%</span><span>%</span></span>",
                                       children[0],
                                       children[2],
                                       children[1])
            }

            if sub != sup and children.count == 2
            {
                let tag = sub ? "sub" : "sup"
                return Format.toString("%<%>%</%>", children[0], tag, children[1], tag)
            }

            return {}
        }

        if leaf and token.kind == .Text
        {
            Package.appendHtmlEscaped(ref text, token.text)
        }
        else if not leaf and token.kind == .Start and children.count < 32
        {
            var child = mathNode(scan, ref token, depth + 1)
            if child.isEmpty()
            {
                return {}
            }

            children.add(#move child)
        }
        else
        {
            return {}
        }
    }

    return {}
}
