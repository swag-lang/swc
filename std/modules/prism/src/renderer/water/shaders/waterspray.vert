layout(location = 0) out vec2 sprayCoordinate;
layout(location = 1) out vec4 sprayLight;

float sprayRandom(uint id)
{
    uint h = (id ^ (id >> 16u)) * 0x7FEB352Du;
    h = (h ^ (h >> 15u)) * 0x846CA68Bu;
    return float((h ^ (h >> 16u)) >> 8u) * (1.0 / 16777216.0);
}

void main()
{
    const vec2 corners[6] = vec2[6](vec2(-1, -1), vec2(1, -1), vec2(-1, 1), vec2(-1, 1), vec2(1, -1), vec2(1, 1));
    uint id = uint(gl_VertexIndex / 6) * 11u + 1u;
    float lateral = 2.0 * sprayRandom(id) - 1.0;
    float mist = smoothstep(0.69, 0.92, sprayRandom(id + 1u));
    float lifetime = mix(0.34, 0.91, sprayRandom(id + 2u));
    float clock = body.breakerMotion.y / lifetime + sprayRandom(id + 3u);
    float episode = floor(clock);
    float age01 = clock - episode;
    float age = lifetime * age01;
    float jitter = sprayRandom(id + 5u + uint(episode) * 277u);
    float envelope = 1.0 - smoothstep(0.50, 1.0, abs(lateral));
    float h = body.breaker.w * envelope;
    vec2 inland = -body.breakerFlow.xy;
    vec2 side = vec2(-inland.y, inland.x);
    float lift = mix(0.78, 4.30, sprayRandom(id + 4u)) * sqrt(max(h, 0.0));
    vec2 xz = body.breaker.xy + side * (lateral * body.breakerFlow.w + (jitter - 0.5) * age * 1.45)
            + inland * (h * (0.50 + 0.43 * jitter) + (0.34 + 1.45 * jitter) * age - body.breakerMotion.x * age * 0.46);
    float elevation = body.breaker.z + h * mix(0.40, 0.96, jitter) + lift * age - mix(4.90, 1.65, mist) * age * age;
    vec3 origin = vec3(xz.x, elevation, xz.y);
    vec4 clip = body.viewProjection * vec4(origin, 1.0);
    float radius = mix(0.006, 0.027, jitter) + mist * mix(0.018, 0.099, age01);
    float viewDistance = max(length(body.eye.xyz - origin), 0.8);
    float size = clamp(radius / viewDistance * 1.7, 0.9 / body.viewport.y, 0.075);
    vec2 q = corners[gl_VertexIndex % 6];
    clip.xy += q * vec2(body.viewport.y / body.viewport.x, 1.0) * (clip.w * size);
    sprayCoordinate = q;
    float fade = smoothstep(0.0, 0.09, age01) * (1.0 - smoothstep(0.55, 1.0, age01));
    float strength = smoothstep(0.12, 0.64, body.breakerFlow.z) * smoothstep(0.07, 0.49, h);
    float alpha = fade * strength * mix(0.76, 0.079, mist) * smoothstep(-0.055, 0.12, elevation - body.breaker.z);
    vec3 towardEye = normalize(body.eye.xyz - origin);
    float backlight = smoothstep(0.0, 0.98, dot(-towardEye, body.sunDirection.xyz));
    vec3 light = body.sky.rgb * 0.71 + body.sunlight.rgb * (0.24 + 0.63 * backlight);
    sprayLight = vec4(light, alpha);
    gl_Position = clip;
}
