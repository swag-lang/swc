#global if #command == Swag.CompilerCommand.Test
#global private

using Core, Core.Math

// Settings that would draw nothing sensible are brought back to a usable grid.
#test
{
    var settings: DebugDraw.GridSettings
    settings.cellSize   = 0
    settings.majorEvery = 0
    let valid = settings.sanitized()
    Swag.require(valid.cellSize > 0)
    Swag.require(valid.majorEvery == 2)

    settings.cellSize   = -0.5
    settings.majorEvery = 5
    Swag.require(settings.sanitized().cellSize == 0.5)
    Swag.require(settings.sanitized().majorEvery == 5)
}

// The constants carry the plane, the inverse projection the shader casts rays with, and a fade
// distance that grows with the height of the camera.
#test
{
    var camera: OrbitCamera
    camera.pitch    = Angle.fromDegrees(30)
    camera.distance = 10
    let viewProjection = camera.viewMatrix().multiplied(camera.projectionMatrix(1.5))

    var settings: DebugDraw.GridSettings
    settings.cellSize   = 0.25
    settings.majorEvery = 4
    settings.height     = -1
    let uniforms = DebugDraw.gridUniforms(settings, viewProjection, camera.position(), exposure: 2)
    Swag.require(uniforms.plane.x == -1 and
                 uniforms.plane.y == 0.25 and
                 uniforms.plane.z == 4 and
                 uniforms.plane.w == 2)

    let identity = viewProjection.multiplied(uniforms.inverseViewProjection)
    let expected = Matrix4x4.createIdentity()
    for row in 4
    {
        for column in 4
        {
            Swag.require(Math.isEqualEpsilon(identity.m[row, column], expected.m[row, column], 1e-3))
        }
    }

    let low  = DebugDraw.gridUniforms(settings, viewProjection, {0, 0, 0})
    let high = DebugDraw.gridUniforms(settings, viewProjection, {0, 50, 0})
    Swag.require(low.eye.w >= 0.25 * 4 * 4)
    Swag.require(high.eye.w > low.eye.w)
}
