#global internal
#global namespace Viewers.Pptx

using Core

private func nextGeometryElement(scan: *Package.Scanner, token: *Package.Token)->bool
{
    while scan.next(token)
    {
        if token.kind != .Text
        {
            return true
        }
    }

    return false
}

// Reads the single closed polygon used by simple DrawingML freeforms.
// Curves, open strokes, multiple contours and named guide coordinates stay unsupported.
func readLinearCustomPath(source: string)->String
{
    var scan = Package.Scanner.create(source)
    var token: Package.Token
    while scan.next(ref token)
    {
        if token.kind == .Start and token.isElement("custGeom") and not token.empty
        {
            break
        }
    }

    while scan.next(ref token)
    {
        if token.kind == .End and token.isElement("custGeom")
        {
            return {}
        }

        if token.kind == .Start and token.isElement("pathLst") and not token.empty
        {
            break
        }
    }

    if not nextGeometryElement(ref scan, ref token) or
       token.kind != .Start or
       not token.isElement("path") or
       token.empty or
       (token.attribute("fill") orelse "norm") != "norm"
    {
        return {}
    }

    let width  = catch StrConv.toU64(token.attribute("w") orelse "") orelse 0
    let height = catch StrConv.toU64(token.attribute("h") orelse "") orelse 0
    if not width or not height or width > 100_000_000 or height > 100_000_000
    {
        return {}
    }

    var result: String
    var points = 0_u32
    while nextGeometryElement(ref scan, ref token)
    {
        if token.kind != .Start
        {
            return {}
        }

        if token.isElement("close")
        {
            if points < 3 or
               (not token.empty and
                (not nextGeometryElement(ref scan, ref token) or
                 token.kind != .End or
                 not token.isElement("close")))
            {
                return {}
            }

            if not nextGeometryElement(ref scan, ref token) or
               token.kind != .End or
               not token.isElement("path") or
               not nextGeometryElement(ref scan, ref token) or
               token.kind != .End or
               not token.isElement("pathLst")
            {
                return {}
            }

            return result
        }

        let command = points ? "lnTo" : "moveTo"
        if not token.isElement(command) or
           token.empty or
           points >= 128 or
           not nextGeometryElement(ref scan, ref token) or
           token.kind != .Start or
           not token.isElement("pt")
        {
            return {}
        }

        let x = catch StrConv.toU64(token.attribute("x") orelse "") orelse Swag.U64.Max
        let y = catch StrConv.toU64(token.attribute("y") orelse "") orelse Swag.U64.Max
        if x > width or
           y > height or
           (not token.empty and
            (not nextGeometryElement(ref scan, ref token) or
             token.kind != .End or
             not token.isElement("pt"))) or
           not nextGeometryElement(ref scan, ref token) or
           token.kind != .End or
           not token.isElement(command)
        {
            return {}
        }

        if points
        {
            result += ","
        }

        result += Format.toString("%{f4}%% %{f4}%%", cast(f64, x) / width * 100, cast(f64, y) / height * 100)
        points += 1
    }

    return {}
}
