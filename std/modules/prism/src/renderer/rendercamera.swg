#global #[Swag.StrictSafety]
#global public

using Core, Core.Math

// A camera supplied by the host for a [[Prism.RenderView]].
//
// Both matrices transform row vectors. The view looks along negative Z with positive Y up in
// camera space. Supply a rigid, right-handed view and an unjittered perspective or orthographic
// projection with clip depth in [-1, 1]. Prism uses the authored aspect, lens shift and clipping
// planes, and applies temporal jitter and history independently. An infinite perspective needs a
// finite [[Prism.RenderCamera.effectsDistance]] for passes that work over a bounded range.
// Call [[Prism.Renderer.resetView]] after a cut that should discard a view's previous frame.
struct RenderCamera
{
    public
    {
        view:            Matrix4x4        // Rigid transform from world space to camera space.
        projection:      Matrix4x4        // Transform from camera space to clip space with a positive near distance.
        effectsDistance: f32       = 1000  // For infinite perspective, the distance used to bound light clusters, shadow cascades and ocean geometry.
    }
}

internal impl RenderCamera
{
    // Validates the matrix form used by the depth, lighting and reconstruction paths.
    mtd const configure(frame: *CameraFrame, viewNumber = 0_u64) fail
    {
        let view = .view
        let projection = .projection
        if not isFiniteMatrix(view) or not isFiniteMatrix(projection)
        {
            fail hostCameraError("finite view and projection matrices", viewNumber)
        }

        let right = Vector3{view.m[0, 0], view.m[1, 0], view.m[2, 0]}
        let up    = Vector3{view.m[0, 1], view.m[1, 1], view.m[2, 1]}
        let back  = Vector3{view.m[0, 2], view.m[1, 2], view.m[2, 2]}
        const BasisTolerance = 1e-4_f32
        if view.m[0, 3] != 0 or view.m[1, 3] != 0 or view.m[2, 3] != 0 or view.m[3, 3] != 1 or
           Math.abs(right.lengthSquared() - 1) > BasisTolerance or Math.abs(up.lengthSquared() - 1) > BasisTolerance or
           Math.abs(right.dot(up)) > BasisTolerance or not right.cross(up).isEqualEpsilon(back, BasisTolerance)
        {
            fail hostCameraError("a rigid right-handed view matrix", viewNumber)
        }

        let orthographic = projection.m[2, 3] == 0
        let common = projection.m[0, 0] > 0 and projection.m[1, 1] > 0 and
                     projection.m[0, 1] == 0 and projection.m[0, 2] == 0 and projection.m[0, 3] == 0 and
                     projection.m[1, 0] == 0 and projection.m[1, 2] == 0 and projection.m[1, 3] == 0
        let depth    = projection.m[2, 2]
        let offset   = projection.m[3, 2]
        let infinite = not orthographic and depth == -1
        let validDepth = orthographic ? projection.m[3, 3] == 1 and depth < 0 and projection.m[2, 0] == 0 and projection.m[2, 1] == 0 :
                                        projection.m[2, 3] == -1 and projection.m[3, 3] == 0 and depth <= -1 and projection.m[3, 0] == 0 and projection.m[3, 1] == 0
        if not common or not validDepth
        {
            fail hostCameraError("a right-handed perspective or orthographic projection", viewNumber)
        }

        let nearPlane = orthographic ? (offset + 1) / depth : offset / (depth - 1)
        let farPlane  = orthographic ? (offset - 1) / depth : infinite ? .effectsDistance : offset / (depth + 1)
        if nearPlane <= 0 or farPlane <= nearPlane or not Math.isFinite(farPlane / nearPlane)
        {
            fail hostCameraError("a positive near distance and a larger finite far or effects distance", viewNumber)
        }

        let output = view.multiplied(projection)
        let det    = output.determinant()
        let eye    = -right * view.m[3, 0] - up * view.m[3, 1] - back * view.m[3, 2]
        // The viewport can resize independently of the lens. Bound projected error on both axes.
        let pixels = Math.max(cast(f32, frame.outputWidth) * 0.5 * projection.m[0, 0],
                              cast(f32, frame.outputHeight) * 0.5 * projection.m[1, 1])
        if not eye.isFinite() or not Math.isFinite(pixels) or not isFiniteMatrix(output) or
           not Math.isFinite(det) or det == 0 or not isFiniteMatrix(output.invertedWithDeterminant(det))
        {
            fail hostCameraError("a finite invertible view projection", viewNumber)
        }

        frame.view             = view
        frame.projection       = projection
        frame.outputProjection = output
        frame.eye              = eye
        frame.forward          = -back
        frame.right            = right
        frame.nearPlane        = nearPlane
        frame.farPlane         = farPlane
        frame.lens             = orthographic ? {nearPlane, farPlane - nearPlane} : {}
        frame.lodPixels        = pixels
    }
}

private func hostCameraError(requirement: string, viewNumber: u64)->Errors.BadParameterError
{
    let message = viewNumber ? Format.toString("the host camera for view % needs %", viewNumber, requirement) :
                               Format.toString("a host camera needs %", requirement)
    return {Errors.mkString(message)}
}

private func isFiniteMatrix(matrix: Matrix4x4)->bool
{
    for row in 4
    {
        for column in 4 where not Math.isFinite(matrix.m[row, column])
        {
            return false
        }
    }

    return true
}
