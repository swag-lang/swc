#global internal
#global namespace Viewers.Pptx

using Core

// Outlines a polyline of `width` as one polygon, joining the corners with a miter. HtmlView has no
// stroke and no CSS transform, so every rotated or dashed-free stroke is painted as a clipped box.
// Returns the left side forward and the right side back, or nothing for fewer than two distinct points.
func strokeOutline(path: [..] const Math.Vector2, width: f32)->Array!{Math.Vector2}
{
    var result: #returntype
    var points: Array!{Math.Vector2}
    for point in path
    {
        if points.isEmpty() or Math.abs(point.x - points[points.count - 1].x) > 0.01 or Math.abs(point.y - points[points.count - 1].y) > 0.01
        {
            points.add(point)
        }
    }

    if points.count < 2
    {
        return result
    }

    let half = width / 2
    var normals: Array!{Math.Vector2}
    for index in points.count - 1
    {
        let deltaX = points[index + 1].x - points[index].x
        let deltaY = points[index + 1].y - points[index].y
        let length = Math.sqrt(deltaX * deltaX + deltaY * deltaY)
        normals.add(Math.Vector2{-deltaY / length, deltaX / length})
    }

    var back: Array!{Math.Vector2}
    for index in points.count
    {
        var offset = normals[index == points.count - 1 ? index - 1 : index]
        if index and index < points.count - 1
        {
            let before = normals[index - 1]
            let scale  = half / Math.max(1 + before.x * offset.x + before.y * offset.y, 0.2)
            offset = Math.Vector2{(before.x + offset.x) * scale, (before.y + offset.y) * scale}
        }
        else
        {
            offset = Math.Vector2{offset.x * half, offset.y * half}
        }

        result.add(Math.Vector2{points[index].x + offset.x, points[index].y + offset.y})
        back.add(Math.Vector2{points[index].x - offset.x, points[index].y - offset.y})
    }

    for index in back.count
    {
        result.add(back[back.count - 1 - index])
    }

    return result
}
