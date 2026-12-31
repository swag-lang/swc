#global #[Swag.StrictSafety]
#global internal
#global namespace Viewers.Xlsx

using Core, Pixel

impl ConditionalVisual
{
    mtd const paintIcon(painter: *Painter, x, y, radius: f32)
        where ends painter
    {
        let signalColors = [0xFFF86A62_u32, 0xFFFFCE55_u32, 0xFF63BE7B_u32]
        switch .iconSet
        {
        case .None:
            return

        case .TrafficLights, .BorderedLights, .Symbols:
            let color = Color.fromArgb(signalColors[.iconIndex])
            painter.fillCircle(x, y, radius, color)
            painter.drawCircle(x, y, radius, Color.lerpRgb(color, Argb.Black, .iconSet == .BorderedLights ? 0.55 : 0.3))
            if .iconSet == .Symbols
            {
                .paintSymbol(painter, x, y, radius)
            }

        case .Arrows:
            .paintArrow(painter, x, y, radius, Color.fromArgb(signalColors[.iconIndex]))

        case .Quarters:
            .paintQuarters(painter, x, y, radius)
        }
    }

    private mtd const paintSymbol(painter: *Painter, x, y, radius: f32)
    {
        let half = radius * 0.45
        switch .iconIndex
        {
        case 0:
            painter.drawLine(x - half, y - half, x + half, y + half, Argb.White, 1.3)
            painter.drawLine(x + half, y - half, x - half, y + half, Argb.White, 1.3)

        case 1:
            painter.drawLine(x, y - half, x, y + half * 0.25, Argb.White, 1.3)
            painter.fillCircle(x, y + half, 0.65, Argb.White)

        case 2:
            painter.drawLine(x - half, y, x - half * 0.2, y + half, Argb.White, 1.3)
            painter.drawLine(x - half * 0.2, y + half, x + half, y - half, Argb.White, 1.3)
        }
    }

    private mtd const paintArrow(painter: *Painter, x, y, radius: f32, color: Color)
    {
        let outline = [Math.Vector2{-1, -0.32}, Math.Vector2{0, -0.32}, Math.Vector2{0, -0.83},
                       Math.Vector2{1, 0}, Math.Vector2{0, 0.83}, Math.Vector2{0, 0.32},
                       Math.Vector2{-1, 0.32}]
        var points: [7] Math.Vector2
        for point, index in outline
        {
            switch .iconIndex
            {
            case 0: points[index] = {x - point.y * radius, y + point.x * radius}
            case 1: points[index] = {x + point.x * radius, y + point.y * radius}
            case 2: points[index] = {x + point.y * radius, y - point.x * radius}
            }
        }

        painter.fillPolygon(points[until points.count], Brush.createSolid(color))
        let edge = Color.lerpRgb(color, Argb.Black, 0.35)
        for point, index in points
        {
            let next = points[(index + 1) % points.count]
            painter.drawLine(point.x, point.y, next.x, next.y, edge, 0.8)
        }
    }

    private mtd const paintQuarters(painter: *Painter, x, y, radius: f32)
    {
        let ink = Color.fromArgb(0xFF727675)
        if .iconIndex == 4
        {
            painter.fillCircle(x, y, radius, ink)
        }
        else if .iconIndex
        {
            // Trace the filled arc clockwise from twelve o'clock.
            let diagonal = 0.7071068_f32
            let arc      = [Math.Vector2{0, -1}, Math.Vector2{diagonal, -diagonal}, Math.Vector2{1, 0},
                            Math.Vector2{diagonal, diagonal}, Math.Vector2{0, 1},
                            Math.Vector2{-diagonal, diagonal}, Math.Vector2{-1, 0}]
            var points: [8] Math.Vector2
            let segments = .iconIndex * 2 + 1
            points[0] = {x, y}
            for index in 0 until segments
            {
                points[index + 1] = {x + arc[index].x * radius, y + arc[index].y * radius}
            }

            painter.fillPolygon(points[until segments + 1], Brush.createSolid(ink))
        }

        painter.drawCircle(x, y, radius, ink)
    }
}
