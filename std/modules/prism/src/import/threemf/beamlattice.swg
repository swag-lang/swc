#global namespace ThreeMf

using Core, Core.Math

const BeamLatticeNamespace = "http://schemas.microsoft.com/3dmanufacturing/beamlattice/2017/02"
const BallsNamespace       = "http://schemas.microsoft.com/3dmanufacturing/beamlattice/balls/2020/07"

// Vertices beyond which the beams of one lattice get fewer sides.
private const PreferredLatticeVertices = 1_000_000_u64

// How a beam ends.
enum BeamCap
{
    Butt           // A flat disk.
    Hemisphere     // Half a sphere, outside the beam.
    Sphere         // A whole sphere, which shows inside the beam when it narrows.
}

// Which vertices carry a ball.
enum BallMode
{
    None      // None, whatever balls are listed.
    Mixed     // Those of the balls listed.
    All       // Every end of a beam, the balls listed giving some of the radii.
}

// A cone between two vertices of a mesh.
struct Beam
{
    vertices:   [2] u32
    radii:      [2] f32
    caps:       [2] BeamCap
    group:      u32         // Property group, or `NoResource`.
    properties: [2] u32     // Property at each end.
}

// A sphere around a vertex of a mesh.
struct Ball
{
    vertex:   u32
    radius:   f32
    group:    u32     // Property group, or `NoResource`.
    property: u32
}

// Beams and balls that a mesh holds beside its triangles, or without any.
struct BeamLattice
{
    minLength:      f32     // Length under which a beam is ignored.
    radius:         f32     // Radius of the beams that give none.
    cap:            BeamCap = .Sphere     // End of the beams that give none.
    ballMode:       BallMode
    ballRadius:     f32     // Radius of the balls that give none.
    group:          u32     // Property group of the beams and balls that name none, or `NoResource`.
    property:       u32
    representation: u32     // Object that shows the lattice instead of its beams, or `NoResource`.
    clipMode:       ClipMode
    clipMesh:       u32     // Object that clips the beams and balls, or `NoResource`.
    beams:          Array!{Beam}
    balls:          Array!{Ball}     // Balls listed.
}

impl BeamLattice
{
    // Returns the balls to show over a mesh of `vertexCount` vertices, which holds every vertex the
    // beams and balls name.
    mtd const shownBalls(vertexCount: u64)->Array!{Ball}
    {
        var result: #returntype
        if .ballMode == .None
        {
            return result
        }

        result = .balls
        if .ballMode == .All
        {
            var hasBall: Array!{bool}
            hasBall.resize(vertexCount)
            for ball in .balls
            {
                hasBall[ball.vertex] = true
            }

            for beam in .beams
            {
                for vertex in beam.vertices where not hasBall[vertex]
                {
                    hasBall[vertex] = true
                    result.add({vertex, .ballRadius, .group, .property})
                }
            }
        }

        return result
    }
}

// A beam placed in space, longer than zero.
struct BeamShape
{
    ends:  [2] Vector3
    radii: [2] f32
    caps:  [2] BeamCap
}

impl BeamShape
{
    // Reports whether the ball of a cap shows on the inner side of its end too. It bulges out of a
    // beam that narrows from there, and is hidden in one that widens.
    mtd const hasInnerCap(end: u32)->bool => .caps[end] == .Sphere and .radii[end] > .radii[1 - end]
}

// Number of vertices and indices of a surface.
struct SurfaceSize
{
    vertices: u64
    indices:  u64
}

impl SurfaceSize
{
    mtd add(size: SurfaceSize, count: u64 = 1)
    {
        .vertices += size.vertices * count
        .indices  += size.indices * count
    }
}

// Appends the surfaces of beams and balls to a primitive, as closed shapes with smooth normals.
//
// Shapes that meet are not merged: their hidden parts stay inside each other.
struct BeamTessellator
{
    circle: Array!{Vector2}     // Unit directions around an axis.
    rings:  u32     // Bands of half a sphere.
}

// Directions around the axis of a shape. `u`, `v` and `axis` are right-handed.
private struct RoundFrame
{
    u, v, axis: Vector3
}

private impl RoundFrame
{
    func around(axis: Vector3)->RoundFrame
    {
        let side = Math.abs(axis.x) < 0.5 ? Vector3{1, 0, 0} : Vector3{0, 1, 0}
        let u    = side.cross(axis).normalized()
        return {u, axis.cross(u), axis}
    }

    mtd const radial(direction: Vector2)->Vector3 => .u * direction.x + .v * direction.y
}

impl BeamTessellator
{
    func create(sides: u32)->BeamTessellator
    {
        var result: #returntype
        result.rings = Math.max(2, sides / 4)
        for side in sides
        {
            let angle = Angle.fromRadians(2 * Math.ConstF32.Pi * cast(f32, side) / cast(f32, sides))
            result.circle.add({angle.cos(), angle.sin()})
        }

        return result
    }

    // Returns a tessellator for `beams` and `balls` spheres, and the size of their surface. A larger
    // lattice gets fewer sides.
    func fit(beams: [..] const BeamShape, balls: u64)->struct {tessellator: BeamTessellator, size: SurfaceSize}
    {
        var result: #returntype
        for sides in [16_u32, 12, 8, 6]
        {
            result.tessellator = create(sides)
            result.size        = {}
            result.size.add(result.tessellator.hemisphereSize(), balls * 2)
            for beam in beams
            {
                result.size.add(result.tessellator.beamSize(beam))
            }

            if result.size.vertices <= PreferredLatticeVertices
            {
                break
            }
        }

        return result
    }

    private mtd const hemisphereSize()->SurfaceSize
    {
        return {.circle.count * .rings + 1, .circle.count * (6 * cast(u64, .rings) - 3)}
    }

    mtd const ballSize()->SurfaceSize
    {
        var result = .hemisphereSize()
        result.add(result)
        return result
    }

    mtd const beamSize(beam: BeamShape)->SurfaceSize
    {
        let sides = .circle.count
        var result: #returntype = {sides * 2, sides * 6}
        for cap, end in beam.caps
        {
            if cap == .Butt
            {
                result.add({sides, 3 * (sides - 2)})
            }
            else
            {
                result.add(.hemisphereSize(), beam.hasInnerCap(cast(u32, end)) ? 2 : 1)
            }
        }

        return result
    }

    // Appends the positions, normals and indices of a beam. Its first end comes first. Returns the
    // index of the first vertex of the second end.
    mtd const addBeam(primitive: *Primitive, beam: BeamShape)->u64
        where ends primitive.indices
        where ends primitive.normals
        where ends primitive.positions
    {
        let along  = beam.ends[1] - beam.ends[0]
        let length = along.length()
        let frame  = RoundFrame.around(along * (1 / length))
        let slope  = frame.axis * ((beam.radii[0] - beam.radii[1]) / length)
        let sides  = cast(u32, .circle.count)
        var first: [2] u32
        for end in 2_u32
        {
            first[end] = cast(u32, primitive.positions.count)
            for direction in .circle
            {
                let radial = frame.radial(direction)
                primitive.positions.add(beam.ends[end] + radial * beam.radii[end])
                primitive.normals.add((radial + slope).normalized())
            }

            .addCap(primitive, beam, end, frame)
        }

        for side in sides
        {
            let next = (side + 1) % sides
            primitive.indices.add([first[0] + side, first[0] + next, first[1] + next, first[0] + side, first[1] + next, first[1] + side])
        }

        return first[1]
    }

    mtd const addBall(primitive: *Primitive, center: Vector3, radius: f32)
        where ends primitive.indices
        where ends primitive.normals
        where ends primitive.positions
    {
        let frame = RoundFrame.around({0, 0, 1})
        .addHemisphere(primitive, center, radius, frame, isForward: false)
        .addHemisphere(primitive, center, radius, frame, isForward: true)
    }

    private mtd const addCap(primitive: *Primitive, beam: BeamShape, end: u32, frame: RoundFrame)
    {
        let center    = beam.ends[end]
        let radius    = beam.radii[end]
        let isForward = end == 1
        if beam.caps[end] != .Butt
        {
            .addHemisphere(primitive, center, radius, frame, isForward)
            if beam.hasInnerCap(end)
            {
                .addHemisphere(primitive, center, radius, frame, not isForward)
            }

            return
        }

        let first  = cast(u32, primitive.positions.count)
        let normal = isForward ? frame.axis : -frame.axis
        for direction in .circle
        {
            primitive.positions.add(center + frame.radial(direction) * radius)
            primitive.normals.add(normal)
        }

        for side in 1 until cast(u32, .circle.count - 1)
        {
            addFace(primitive, first, first + side, first + side + 1, isForward)
        }
    }

    // Lists the planes of the solid between the ends of `beam`, without its caps.
    mtd const listBeamPlanes(beam: BeamShape, planes: *Array!{ClipPlane})
        where ends planes
    {
        planes.clear()
        let along  = beam.ends[1] - beam.ends[0]
        let length = along.length()
        let frame  = RoundFrame.around(along * (1 / length))
        planes.add({beam.ends[0], -frame.axis})
        planes.add({beam.ends[1], frame.axis})

        // A side goes from an edge of one end to the parallel edge of the other.
        for direction, side in .circle
        {
            let next   = .circle[(side + 1) % .circle.count]
            let middle = frame.radial((direction + next) * 0.5)
            let slope  = (beam.radii[0] - beam.radii[1]) / length * middle.lengthSquared()
            let end    = beam.radii[0] > beam.radii[1] ? 0_u32 : 1_u32
            planes.add({beam.ends[end] + middle * beam.radii[end], (middle + frame.axis * slope).normalized()})
        }
    }

    // Lists the planes of the cap that `addCap` gives to the end `end` of `beam`, or of its inner half.
    mtd const listCapPlanes(beam: BeamShape, end: u32, isInner: bool, planes: *Array!{ClipPlane})
        where ends planes
    {
        let along = beam.ends[1] - beam.ends[0]
        let frame = RoundFrame.around(along * (1 / along.length()))
        .listHemispherePlanes(beam.ends[end], beam.radii[end], frame, (end == 1) != isInner, planes)
    }

    // Lists the planes of one half of the ball that `addBall` appends.
    mtd const listBallPlanes(center: Vector3, radius: f32, isForward: bool, planes: *Array!{ClipPlane})
        where ends planes
    {
        .listHemispherePlanes(center, radius, RoundFrame.around({0, 0, 1}), isForward, planes)
    }

    private mtd const listHemispherePlanes(center: Vector3, radius: f32, frame: RoundFrame, isForward: bool, planes: *Array!{ClipPlane})
    {
        planes.clear()
        planes.add({center, isForward ? -frame.axis : frame.axis})
        var surface: Primitive
        .addHemisphere(ref surface, center, radius, frame, isForward)
        for triangle in surface.triangleCount()
        {
            let a      = surface.positions[surface.indices[triangle * 3]]
            let b      = surface.positions[surface.indices[triangle * 3 + 1]]
            let c      = surface.positions[surface.indices[triangle * 3 + 2]]
            let normal = (b - a).cross(c - a).normalizedOrZero()
            planes.add({a, normal})
        }
    }

    // Appends the half of a sphere on the side the axis points to, or on the other one.
    private mtd const addHemisphere(primitive: *Primitive, center: Vector3, radius: f32, frame: RoundFrame, isForward: bool)
    {
        let first = cast(u32, primitive.positions.count)
        let sides = cast(u32, .circle.count)
        let pole  = isForward ? frame.axis : -frame.axis
        for ring in .rings
        {
            let angle = Angle.fromRadians(Math.ConstF32.Pi / 2 * cast(f32, ring) / cast(f32, .rings))
            for direction in .circle
            {
                let normal = frame.radial(direction) * angle.cos() + pole * angle.sin()
                primitive.positions.add(center + normal * radius)
                primitive.normals.add(normal)
            }
        }

        primitive.positions.add(center + pole * radius)
        primitive.normals.add(pole)
        for ring in .rings - 1
        {
            let low = first + ring * sides
            for side in sides
            {
                let next = (side + 1) % sides
                addFace(primitive, low + side, low + next, low + sides + next, isForward)
                addFace(primitive, low + side, low + sides + next, low + sides + side, isForward)
            }
        }

        let last = first + (.rings - 1) * sides
        for side in sides
        {
            addFace(primitive, last + side, last + (side + 1) % sides, last + sides, isForward)
        }
    }

    // Appends a triangle, turned the other way round on the side the axis comes from.
    private func addFace(primitive: *Primitive, a, b, c: u32, isForward: bool)
    {
        primitive.indices.add(isForward ? [a, b, c] : [a, c, b])
    }
}
