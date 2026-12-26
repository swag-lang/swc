layout(location = 0) out vec3 waterPosition;
layout(location = 1) out vec3 waterNormal;
layout(location = 2) out vec2 waterCoordinate;
layout(location = 3) out float waterCompression;
layout(location = 4) out float waterSurf;

void main()
{
    const int Along = 40;
    const int Profile = 20;
    const ivec2 corners[6] = ivec2[6](ivec2(0, 0), ivec2(1, 0), ivec2(0, 1), ivec2(0, 1), ivec2(1, 0), ivec2(1, 1));
    int quad = gl_VertexIndex / 6;
    ivec2 uv = ivec2(quad % Along, quad / Along) + corners[gl_VertexIndex % 6];
    float lateral = float(uv.x) * (2.0 / float(Along)) - 1.0;
    float t = float(uv.y) / float(Profile);
    float phase = clamp(body.breakerFlow.z + 0.12 * sin(13.0 * lateral - 2.0 * body.eye.w), 0.0, 1.0);
    vec2 inland = -body.breakerFlow.xy;
    vec2 side = vec2(-inland.y, inland.x);
    float ragged = 0.88 + 0.08 * sin(11.0 * lateral + 1.7 * body.eye.w) + 0.04 * sin(29.0 * lateral - body.eye.w * 1.8);
    float envelope = (1.0 - smoothstep(0.52, 1.0, abs(lateral))) * ragged;
    float h = body.breaker.w * envelope;
    // The last control point turns back under the breaking lip. Its descent
    // increases as the hydraulic front becomes steeper.
    vec2 a = vec2(-2.20, -0.07);
    vec2 b = vec2(-0.54, 1.65);
    vec2 c = vec2(1.70, 1.21);
    vec2 d = vec2(mix(1.18, 0.78, phase), mix(0.46, -0.35, phase));
    float s = 1.0 - t;
    vec2 path = a * (s * s * s) + b * (3.0 * s * s * t) + c * (3.0 * s * t * t) + d * (t * t * t);
    vec2 tangent = (b - a) * (s * s) + (c - b) * (2.0 * s * t) + (d - c) * (t * t);
    vec2 middle = body.breaker.xy + side * (lateral * body.breakerFlow.w)
                + inland * (body.breaker.w * (-0.55 * lateral - 0.45 * lateral * lateral));
    vec2 xz = middle + inland * (path.x * h);
    float elevation = body.breaker.z + h * path.y;
    vec3 sheetNormal = normalize(vec3(-inland.x * tangent.y, tangent.x, -inland.y * tangent.y));
    if (water.simulation != 0u)
    {
        vec2 wetUV = (xz - body.shallowDomain.xy) * body.shallowDomain.zw;
        vec2 texel = body.shallowTexel.xy;
        vec2 stepSize = texel / body.shallowDomain.zw;
        float wet = shallowState(wetUV).x + breakerShoulder(xz);
        float east = shallowState(wetUV + vec2(texel.x, 0.0)).x + breakerShoulder(xz + vec2(stepSize.x, 0.0));
        float north = shallowState(wetUV + vec2(0.0, texel.y)).x + breakerShoulder(xz + vec2(0.0, stepSize.y));
        vec2 slope = (vec2(east, north) - wet) * body.shallowDomain.zw / texel;
        vec3 wetNormal = normalize(vec3(-slope.x, 1.0, -slope.y));
        float root = 1.0 - smoothstep(0.0, 0.39, t);
        float impact = smoothstep(0.82, 1.0, t) * smoothstep(0.56, 0.90, phase);
        elevation = mix(elevation, wet - 0.018, max(root, impact));
        sheetNormal = normalize(mix(sheetNormal, wetNormal, root));
    }

    waterPosition = vec3(xz.x, elevation, xz.y);
    waterCoordinate = xz - body.origin.xz;
    waterNormal = sheetNormal;
    waterCompression = envelope;
    float torn = 0.80 + 0.14 * sin(31.0 * lateral + 6.0 * t) + 0.06 * sin(69.0 * lateral - body.eye.w * 1.9);
    waterSurf = smoothstep(0.34, 0.72, t) * envelope * mix(0.78, 1.0, phase) * torn;
    gl_Position = body.viewProjection * vec4(waterPosition, 1.0);
}
