#global #[Swag.StrictSafety]
#global private

using Core, Core.Math

// Returns the area the triangles of `outline` cover, each counted along `normal`.
func cutArea(outline: [..] const Vector3, normal: Vector3)->f32
{
    var cutter: PolygonCutter
    cutter.cut(outline)
    Swag.require(cutter.fallback == .None)
    var result = 0_f32
    for first in cutter.triangles.count / 3
    {
        let a    = outline[cutter.triangles[first * 3]]
        let b    = outline[cutter.triangles[first * 3 + 1]]
        let c    = outline[cutter.triangles[first * 3 + 2]]
        let area = (b - a).cross(c - a).dot(normal) * 0.5
        Swag.require(area > 0, "a triangle is flat or turned over")
        result += area
    }

    return result
}

func near(value, expected: f32)->bool => Math.abs(value - expected) < 1e-3 * expected

// Convex, concave, bridged and collinear outlines are covered exactly, in every plane and winding.
#test
{
    let square: [?] Vector3 = [{0, 0, 0}, {1, 0, 0}, {1, 1, 0}, {0, 1, 0}]
    Swag.require(near(cutArea(square, {0, 0, 1}), 1))

    // An arrow whose fan from the first corner would leave the outline, in both windings.
    let arrow: [?] Vector3 = [{0, 0, 0}, {2, -2, 0}, {0, 3, 0}, {-2, -2, 0}]
    Swag.require(near(cutArea(arrow, {0, 0, 1}), 6))
    let back: [?] Vector3 = [{-2, -2, 0}, {0, 3, 0}, {2, -2, 0}, {0, 0, 0}]
    Swag.require(near(cutArea(back, {0, 0, -1}), 6))

    let wall: [?] Vector3 = [{5, 0, 0}, {5, 3, 0}, {5, 3, 1}, {5, 1, 1}, {5, 1, 3}, {5, 0, 3}]
    Swag.require(near(cutArea(wall, {1, 0, 0}), 5))
    let floor: [?] Vector3 = [{0, 7, 0}, {0, 7, 3}, {1, 7, 3}, {1, 7, 1}, {3, 7, 1}, {3, 7, 0}]
    Swag.require(near(cutArea(floor, {0, 1, 0}), 5))

    // A square with a square hole, reached through a bridge that repeats two corners.
    let ring: [?] Vector3 = [{0, 0, 0}, {3, 0, 0}, {3, 3, 0}, {0, 3, 0}, {0, 0, 0},
                             {1, 1, 0}, {1, 2, 0}, {2, 2, 0}, {2, 1, 0}, {1, 1, 0}]
    Swag.require(near(cutArea(ring, {0, 0, 1}), 8))

    // Corners along an edge, and a polygon far from the origin.
    let edge: [?] Vector3 = [{0, 0, 0}, {1, 0, 0}, {2, 0, 0}, {2, 2, 0}, {0, 2, 0}]
    Swag.require(near(cutArea(edge, {0, 0, 1}), 4))
    let far: [?] Vector3 = [{4096, 4096, 0}, {4097, 4096, 0}, {4096.25, 4096.25, 0}, {4096, 4097, 0}]
    Swag.require(near(cutArea(far, {0, 0, 1}), 0.25))
}

// What has no area gives no triangle, and an outline that crosses itself still ends.
#test
{
    var cutter: PolygonCutter
    let line:   [?] Vector3 = [{0, 0, 0}, {1, 0, 0}, {2, 0, 0}, {3, 0, 0}]
    cutter.cut(line)
    Swag.require(cutter.triangles.isEmpty())
    cutter.cut(line[until 3])
    Swag.require(cutter.triangles.isEmpty())
    cutter.cut(line[until 2])
    Swag.require(cutter.triangles.isEmpty())

    let star: [?] Vector3 = [{0, 3, 0}, {-2, -3, 0}, {3, 1, 0}, {-3, 1, 0}, {2, -3, 0}]
    cutter.cut(star)
    Swag.require(cutter.triangles.count <= 9 and cutter.triangles.count % 3 == 0)

    let crossed: [?] Vector3 = [{3, 4, 0}, {4, 3, 0}, {0, 3, 0}, {0, 4, 0}, {2, 0, 0}]
    cutter.cut(crossed)
    Swag.require(cutter.fallback == .NoEar and cutter.triangles.count == 9)
    cutter.cut(line)
    Swag.require(cutter.fallback == .None and cutter.triangles.isEmpty())
}

// A contour that crosses itself is not trusted, even when every ear is found: a lopsided bow tie,
// a star that goes around twice.
#test
{
    var cutter: PolygonCutter
    let bow: [?] Vector3 = [{0, 0, 0}, {2, 2, 0}, {2, 0, 0}, {0, 1, 0}]
    cutter.cut(bow)
    Swag.require(cutter.fallback == .SelfIntersecting)

    let star: [?] Vector3 = [{0, 3, 0}, {-2, -3, 0}, {3, 1, 0}, {-3, 1, 0}, {2, -3, 0}]
    cutter.cut(star)
    Swag.require(cutter.fallback == .SelfIntersecting)
}

// Triangles and quads are cut in the order of their corners, along every axis and in both windings.
#test
{
    var cutter:  PolygonCutter
    let corners: [?] Vector2 = [{0, 0}, {2, 0}, {2, 1}, {0, 1}]
    for axis in 3_u64
    {
        for isBack in [false, true]
        {
            var outline: [4] Vector3
            for corner, index in corners
            {
                let place  = isBack ? 3 - index : index
                let values = [corner.x, corner.y, 5_f32]
                outline[place] = {values[(3 - axis) % 3], values[(4 - axis) % 3], values[(5 - axis) % 3]}
            }

            cutter.cut(outline[until 3])
            Swag.require(cutter.triangles.toSlice() == [0_u32, 1, 2])
            cutter.cut(outline)
            Swag.require(cutter.triangles.toSlice() == [0_u32, 1, 2, 0, 2, 3])
        }
    }
}
