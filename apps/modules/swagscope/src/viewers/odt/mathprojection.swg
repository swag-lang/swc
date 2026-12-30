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
        // A formula that stacks lines is centered on the text it stands in.
        let tall = Utf8.contains(html.toString(), "display:block")
        return Format.toString("<span style=\"display:inline-block;margin:0 0.15em;white-space:nowrap;%\">%</span>", tall ? "vertical-align:middle" : "", html)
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
    let frac = node.isElement("mfrac")
    let sqrt = node.isElement("msqrt")
    let root = node.isElement("mroot")
    let grid = node.isElement("mtable")
    let line = node.isElement("mtr")
    let cell = node.isElement("mtd")
    if not leaf and
       not row and
       not sub and
       not sup and
       not frac and
       not sqrt and
       not root and
       not grid and
       not line and
       not cell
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
                if node.isElement("mo") and
                   node.attribute("fence") == "true" and
                   node.attribute("stretchy") == "true"
                {
                    // A stretchy fence spans the rows it encloses, which a taller glyph approximates.
                    return Format.toString("<span style=\"font-size:2.6em;line-height:0.6;vertical-align:middle;font-weight:lighter\">%</span>", text)
                }

                if node.isElement("mi") and
                   node.attribute("mathvariant") == "italic" and
                   not text.isEmpty()
                {
                    return Format.toString("<i>%</i>", text)
                }

                return text
            }

            if row or sqrt or cell
            {
                for child in children
                {
                    text += deref child
                }

                if sqrt
                {
                    return Format.toString("&radic;<span style=\"border-top:1px solid\">%</span>", text)
                }

                if cell
                {
                    return Format.toString("<span style=\"display:inline-block;min-width:1.4em;padding:0 0.35em;text-align:center\">%</span>", text)
                }

                return text
            }

            if line
            {
                for child in children
                {
                    text += deref child
                }

                return Format.toString("<span style=\"display:block;text-align:center;white-space:nowrap\">%</span>", text)
            }

            if grid
            {
                for child in children
                {
                    text += deref child
                }

                return Format.toString("<span style=\"display:inline-block;line-height:1.3\">%</span>", text)
            }

            if frac and children.count == 2
            {
                return Format.toString("<span style=\"display:inline-block;text-align:center;margin:0 0.1em\"><span style=\"display:block;padding:0 0.2em;border-bottom:1px solid\">%</span><span style=\"display:block;padding:0 0.2em\">%</span></span>",
                                       children[0],
                                       children[1])
            }

            if root and children.count == 2
            {
                return Format.toString("<sup style=\"font-size:60%%\">%</sup>&radic;<span style=\"border-top:1px solid\">%</span>", children[1], children[0])
            }

            if sub and sup and children.count == 3
            {
                return Format.toString("%<span style=\"display:inline-block;vertical-align:-0.24em;font-size:75%%;line-height:0.8\"><span style=\"display:block\">%</span><span style=\"display:block\">%</span></span>",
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
