// Draws one face of a radiance cube from an equirectangular image whose first row is the zenith
// and whose center column looks toward +X, as the glTF Sample Viewer reads panoramas.

// The equirectangular image read.
#define source prismTexture2D(none, filterSource.x, filterSource.y)

out vec4 fragment;

void main()
{
    vec3 d  = normalize(cubeDirection(filterConfig.x, faceCoordinate()));
    vec2 uv = vec2(0.5 + atan(d.z, d.x) / (2.0 * Pi), acos(clamp(d.y, -1.0, 1.0)) / Pi);

    // Values beyond the range of the cube's format would become infinite.
    fragment = vec4(min(textureLod(source, uv, 0.0).rgb, vec3(filterParams.w)), 1.0);
}
