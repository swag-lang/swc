#global internal
#global namespace Viewers.Odp

using Core

// What a `draw:transform` does to the points of an object. The functions apply in the order in which they are
// written, about the corner of the page, and a positive angle turns counter-clockwise.
struct DrawTransform
{
    turn:  [4] f64 = [1, 0, 0, 1]     // The rows of the linear part.
    move:  [2] f64
    known: bool    = true
}

impl DrawTransform
{
    // Applies one more function to what the transform already does.
    private mtd then(xx, xy, yx, yy, dx, dy: f64)
    {
        let turn = .turn
        let move = .move
        .turn[0] = xx * turn[0] + xy * turn[2]
        .turn[1] = xx * turn[1] + xy * turn[3]
        .turn[2] = yx * turn[0] + yy * turn[2]
        .turn[3] = yx * turn[1] + yy * turn[3]
        .move[0] = xx * move[0] + xy * move[1] + dx
        .move[1] = yx * move[0] + yy * move[1] + dy
    }

    func read(source: string)->DrawTransform fail
    {
        func length(value: string)->f64 fail
        {
            let size = Odf.canvasPoints(value)
            if not size.valid
            {
                fail Errors.InvalidFormatError{}
            }

            return size.value * 4 / 3
        }

        func number(value: string)->f64 fail
        {
            let result = try StrConv.toF64(value)
            if not Math.isFinite(result) or Math.abs(result) > 100_000
            {
                fail Errors.InvalidFormatError{}
            }

            return result
        }

        var result: #returntype
        if source.count > 512
        {
            fail Errors.InvalidFormatError{}
        }

        var rest = Latin1.trim(source)
        while rest.count
        {
            let open  = Utf8.indexOf(rest, '('_rune)
            let close = Utf8.indexOf(rest, ')'_rune)
            if open == Swag.U64.Max or close == Swag.U64.Max or close < open
            {
                fail Errors.InvalidFormatError{}
            }

            var list: String = rest[open + 1 until close]
            list.replace(",", " ")
            var values: Array!{string}
            for value in Tokenize.split(list.toString(), ' '_rune) where value.count
            {
                values.add(value)
            }

            let name = Latin1.trim(rest[until open])
            let two  = values.count == 2
            if values.isEmpty() or
               values.count != (name == "matrix" ? 6_u64 : 1_u64) and
               (not two or (name != "translate" and name != "scale"))
            {
                fail Errors.InvalidFormatError{}
            }

            switch name
            {
            case "rotate":
                let angle = try number(values[0])
                result.then(Math.cos(angle), Math.sin(angle), -Math.sin(angle), Math.cos(angle), 0, 0)

            case "skewX":
                result.then(1, -Math.tan(try number(values[0])), 0, 1, 0, 0)

            case "skewY":
                result.then(1, 0, -Math.tan(try number(values[0])), 1, 0, 0)

            case "scale":
                let across = try number(values[0])
                result.then(across, 0, 0, two ? try number(values[1]) : across, 0, 0)

            case "translate":
                result.then(1, 0, 0, 1, try length(values[0]), two ? try length(values[1]) : 0.0_f64)

            case "matrix":
                result.then(try number(values[0]), try number(values[2]), try number(values[1]), try number(values[3]), try length(values[4]), try length(values[5]))

            default:
                fail Errors.InvalidFormatError{}
            }

            rest = Latin1.trim(rest[close + 1 to])
        }

        return result
    }

    mtd const apply(point: Math.Vector2)->Math.Vector2
    {
        return {cast(f32, .turn[0] * point.x + .turn[1] * point.y + .move[0]),
                cast(f32, .turn[2] * point.x + .turn[3] * point.y + .move[1])}
    }

    // Places a box by its center and gives it the turn of its upper side. What the turn does not cover, a slant or
    // another size, goes to `frame`, which draws the outline of the box with it.
    mtd const place(shape: *Pptx.SlideShape, frame: *OutlinePen)->bool
    {
        let across = Math.sqrt(.turn[0] * .turn[0] + .turn[2] * .turn[2])
        if across < 0.0001 or across > 1000
        {
            return false
        }

        let cosine = .turn[0] / across
        let sine   = .turn[2] / across
        let slant  = cosine * .turn[1] + sine * .turn[3]
        let down   = cosine * .turn[3] - sine * .turn[1]
        if Math.abs(down) < 0.0001 or Math.abs(down) > 1000 or Math.abs(slant) > 1000
        {
            return false
        }

        let center = .apply({shape.bounds.horzCenter(), shape.bounds.vertCenter()})
        frame.size[0] = shape.bounds.width
        frame.size[1] = shape.bounds.height
        frame.skewed  = Math.abs(across - 1) > 0.0005 or Math.abs(down - 1) > 0.0005 or Math.abs(slant) > 0.0005
        if frame.skewed
        {
            frame.skew          = [across, slant, 0, down]
            frame.grown[0]      = across * frame.size[0] + Math.abs(slant) * frame.size[1]
            frame.grown[1]      = Math.abs(down) * frame.size[1]
            shape.bounds.width  = cast(f32, frame.grown[0])
            shape.bounds.height = cast(f32, frame.grown[1])
        }

        shape.bounds.x = center.x - shape.bounds.width / 2
        shape.bounds.y = center.y - shape.bounds.height / 2
        shape.rotation = cast(f32, Math.atan2(sine, cosine) * 180 / Math.ConstF64.Pi)
        if Math.abs(shape.rotation) < 0.0001
        {
            shape.rotation = 0
        }

        return true
    }
}

// Places a box that only turns and moves. The canvas turns clockwise about the center of the box.
func placeTransform(transform: string, shape: *Pptx.SlideShape)->bool
{
    var frame: OutlinePen
    let placed = catch DrawTransform.read(transform) { return false; }
    var turned = deref shape
    if not placed.place(ref turned, ref frame) or frame.skewed
    {
        return false
    }

    shape.bounds   = turned.bounds
    shape.rotation = turned.rotation
    return true
}
