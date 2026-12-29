#global #[Swag.StrictSafety]
#global internal
#global namespace Shading

// The push constants of the mark shaders.
struct MarkPush
{
    toClip:    Columns4x4     // Local space of the marks to clip space.
    baseColor: F32x4          // Exposed base color, opacity in W.
    emission:  F32x4          // Exposed emission; in W, the alpha below which a masked mark is cut.
    view:      F32x4          // Width and height in pixels, view depth where segments are clipped, depth added toward the camera.
    size:      f32            // Size in pixels, or its product by the view depth.
    vertices:  ConstElements!{U32x4}     // Buffer table entry of the vertices.
    flags:     u32
    instance:  u32     // Slot of the instance, for the picking pass.
}

#assert(#sizeof(MarkPush) == 128)

impl MarkPush
{
    const Lines   = 1_u32
    const Scene   = 2_u32     // The size shrinks with the view depth.
    const Opaque  = 4_u32
    const Edge    = 8_u32     // Only the edge of an opaque line.
    const Picking = 16_u32

    mtd const has(flag: u32)->bool => (.flags & flag) != 0
}

// A corner of the square of a point, or of the quad of a segment.
struct MarkCorner
{
    #[Swag.Shader.Position]
    position: F32x4
    color:    F32x4

    #[Swag.Shader.Linear]
    offset: F32x2     // From the middle of the mark, in pixels; X is zero for a line.

    #[Swag.Shader.Linear]
    size: f32     // Size of the mark, in pixels.
}

// Returns the color of a vertex, stored as its square root.
private func markColor(push: *const MarkPush, vertex: U32x4)->F32x4
{
    let stored = Swag.Shader.unpackUnorm4x8(vertex.w)
    let color  = withAlpha(stored.xyz * stored.xyz, stored.w) * push.baseColor
    return withAlpha(color.xyz + push.emission.xyz, push.has(MarkPush.Opaque) and push.emission.w == 0 ? 1 : color.w)
}

private func markSize(push: *const MarkPush, viewDepth: f32)->f32
{
    // Pixels added to the size of a mark where it is picked.
    const PickingMargin = 6.0_f32
    let size = push.has(MarkPush.Scene) ? push.size / viewDepth : push.size
    return push.has(MarkPush.Picking) ? size + PickingMargin : size
}

private func markClip(push: *const MarkPush, vertex: U32x4)->F32x4
{
    return transform(push.toClip, withAlpha(cast #bit (F32x4, vertex).xyz, 1))
}

// Returns `clip` moved by `offset` on the view, and a step toward the camera: marks lie on the surfaces they outline.
private func placedMark(push: *const MarkPush, clip: F32x4, offset: F32x2)->F32x4
{
    let place = clip.xy + offset * clip.w
    return [place.x, place.y, clip.z + push.view.w, clip.w]
}

// Expands each point into a square and each segment into a quad that face the screen, from the vertices of a storage buffer: a
// position, and a color packed in eight bits per channel.
#[Swag.Shader.Vertex]
func placeMark(given: MarkPush)->MarkCorner
{
    // The corners of the two triangles of a mark, a bit for each.
    const Right         = 0b010110_u32
    const Top           = 0b110100_u32
    const Hidden: F32x4 = [2, 2, 2, 1]

    let push     = ref given
    let index    = Swag.Shader.vertexIndex()
    let record   = index / 6
    let corner   = index - record * 6
    let isRight  = ((Right >> corner) & 1) != 0
    let side     = ((Top >> corner) & 1) != 0 ? 1.0_f32 : -1.0
    let half     = push.view.xy * 0.5
    let vertices = push.vertices.items()

    // Clip W is the view depth, or one for an orthographic camera.
    if not push.has(MarkPush.Lines)
    {
        let vertex = vertices[record]
        let clip   = markClip(push, vertex)
        var result = MarkCorner{position: Hidden, color: markColor(push, vertex)}
        if clip.w < push.view.z
        {
            return result
        }

        // A pixel more on each side keeps every pixel the round edge reaches.
        result.size = markSize(push, clip.w)
        let along: F32x2 = [isRight ? 1 : -1, side]
        result.offset   = along * (Swag.max(result.size, 1) * 0.5 + 1)
        result.position = placedMark(push, clip, result.offset / half)
        return result
    }

    let first  = vertices[record * 2]
    let second = vertices[record * 2 + 1]
    var clipA  = markClip(push, first)
    var clipB  = markClip(push, second)
    var colorA = markColor(push, first)
    var colorB = markColor(push, second)
    var result = MarkCorner{position: Hidden, color: colorA}
    let near   = push.view.z
    if clipA.w < near and clipB.w < near
    {
        return result
    }

    // Keep the part of the segment in front of the camera.
    if clipA.w < near
    {
        let t = (near - clipA.w) / (clipB.w - clipA.w)
        clipA  = mix(clipA, clipB, t)
        colorA = mix(colorA, colorB, t)
    }
    else if clipB.w < near
    {
        let t = (near - clipB.w) / (clipA.w - clipB.w)
        clipB  = mix(clipB, clipA, t)
        colorB = mix(colorB, colorA, t)
    }

    let along            = clipB.xy / clipB.w * half - clipA.xy / clipA.w * half
    let length           = Swag.sqrt(Swag.vecDot(along, along))
    let direction: F32x2 = length > 1e-4 ? along / length : cast(F32x2, [1, 0])
    let normal:    F32x2 = [-direction.y, direction.x]

    // The sides keep a pixel for the antialiased edge, and the ends reach half the width past the vertices, so segments that meet
    // leave no gap.
    let clip = isRight ? clipB : clipA
    result.color = isRight ? colorB : colorA
    result.size  = markSize(push, clip.w)
    let cap    = Swag.max(result.size, 1) * 0.5
    let across = side * (cap + 1)
    result.offset   = [0, across]
    result.position = placedMark(push, clip, (normal * across + direction * (isRight ? cap : -cap)) / half)
    return result
}

// Covers a mark, with an antialiased edge for the lines and the blended marks.
//
// A line is drawn twice: its core, which stores its depth, then its edge, blended over what lies behind.
#[Swag.Shader.Fragment]
func paintMark(mark: MarkCorner, given: MarkPush)->F32x4
{
    // Marks thinner than a pixel cover one pixel; lines are also dimmed by their width.
    const Least = 1.0_f32 / 512
    let push     = ref given
    let coverage = Swag.max(mark.size, 1) * 0.5 + 0.5 - Swag.sqrt(Swag.vecDot(mark.offset, mark.offset))
    if mark.color.w <= Least or mark.color.w < push.emission.w
    {
        Swag.Shader.discardFragment()
    }

    var result: F32x4
    if push.has(MarkPush.Picking)
    {
        if coverage < 0.5
        {
            Swag.Shader.discardFragment()
        }

        // Two exact halves of 16 bits keep the instance slot through float attachments.
        result = [Swag.Shader.fragmentPosition().z, cast(f32, push.instance & 0xFFFF), cast(f32, push.instance >> 16), 1]
    }
    else if push.has(MarkPush.Opaque) and not push.has(MarkPush.Lines)
    {
        // The square of a pixel-sized point has no round edge to soften.
        if coverage < 0.5
        {
            Swag.Shader.discardFragment()
        }

        result = withAlpha(mark.color.xyz, 1)
    }
    else
    {
        var alpha = clamp(coverage, 0.0_f32, 1.0_f32)
        if push.has(MarkPush.Opaque)
        {
            alpha *= Swag.min(mark.size, 1)
            if (alpha < 1) != push.has(MarkPush.Edge)
            {
                Swag.Shader.discardFragment()
            }
        }
        else
        {
            alpha *= mark.color.w
        }

        if alpha <= Least
        {
            Swag.Shader.discardFragment()
        }

        result = withAlpha(mark.color.xyz * alpha, alpha)
    }

    return result
}
