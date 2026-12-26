layout(location = 0) out vec3 waterPosition;
layout(location = 1) out vec3 waterNormal;
layout(location = 2) out vec2 waterCoordinate;
layout(location = 3) out float waterCompression;
layout(location = 4) out float waterSurf;

// Offset the existing surface around the moving front. Both the horizontal
// remap and the elevation taper to zero at the four sides of the reach.
vec4 foldBreaker(vec2 world)
{
    vec2 inland = -body.breakerFlow.xy;
    vec2 across = vec2(inland.y, -inland.x);
    vec2 delta = world - body.breaker.xy;
    float lateral = dot(delta, across) / body.breakerFlow.w;
    float travel = dot(delta, inland);
    float reach = 0.8 + 1.15 * max(0.94, 3.965 * body.breaker.w);
    if (abs(lateral) >= 1.0 || abs(travel) >= reach)
        return vec4(0.0);

    // Interpolate the solver's front in the same offshore/span basis as the foam source.
    float station = (lateral + 1.0) * 4.0;
    int index = min(int(station), 7);
    float blend = smoothstep(0.0, 1.0, station - float(index));
    vec3 profile = mix(body.breakerSections[index].xyz, body.breakerSections[index + 1].xyz, blend);
    float height = body.breaker.w * (1.0 + profile.y);
    float halfSpan = max(0.94, 3.05 * height);
    float u = (travel + profile.x) / halfSpan + 0.15 * lateral * lateral;
    if (abs(u) >= 1.0)
        return vec4(0.0);

    float taper = 1.0 - smoothstep(0.50, 1.0, abs(lateral));
    float phase = body.breakerFlow.z + profile.z;
    float plunge = smoothstep(0.13, 0.60, phase);
    float falloff = (1.0 - u * u) * (1.0 - u * u);
    // The projected parameter briefly reverses beyond the crest as it rolls over.
    float push = falloff * ((0.25 + 0.20 * plunge) * height - u * halfSpan * 2.25 * plunge);
    float peak = mix(-0.62, -0.41, plunge);
    float foot = mix(0.82, 0.68, plunge);
    float shoulder = smoothstep(-1.0, peak, u) * (1.0 - smoothstep(peak, foot, u));
    float lift = height * shoulder * (0.50 + 0.48 * plunge);
    float foam = smoothstep(-0.34, -0.12, u) * (1.0 - smoothstep(0.12, 0.51, u)) * plunge;
    return vec4(inland.x * push, lift, inland.y * push, foam) * taper;
}

void main()
{
    int Cells = int(water.gridCells);
    int Half = Cells / 2;
    ivec2 grid = ivec2(gl_VertexIndex % (Cells + 1), gl_VertexIndex / (Cells + 1)) - Half;
    uint level = water.firstLevel + uint(gl_InstanceIndex);
    float spacing = body.origin.w * float(1u << level);
    vec2 p = vec2(grid) * body.bounds.xy / float(Half);
    if (body.origin.w > 0.0)
    {
        if (level < water.lastLevel)
        {
            // Collapse alternate outer vertices onto the next ring's inner edge.
            grid.x -= abs(grid.y) == Half ? grid.x & 1 : 0;
            grid.y -= abs(grid.x) == Half ? grid.y & 1 : 0;
        }
        p = vec2(grid) * spacing;
    }
    else
    {
        spacing = max(body.bounds.x, body.bounds.y) / float(Half);
    }

    float shoreWeight = 0.0;
    float shoal = 1.0;
    if (body.shore.w > 0.0)
    {
        float depth = shoreDepth(p);
        shoreWeight = 1.0 - smoothstep(0.7, 4.0, depth);
        shoal = smoothstep(-0.15, 0.55, depth) * (1.0 + 0.45 * shoreWeight);
    }

    vec2 simulationUV = (p + body.origin.xz - body.shallowDomain.xy) * body.shallowDomain.zw;
    float simulated = water.simulation != 0u ? shallowWeight(simulationUV) : 0.0;
    float analyticWeight = 1.0 - simulated;
    vec3 displaced = vec3(p.x, 0.0, p.y);
    vec3 dx = vec3(1.0, 0.0, 0.0);
    vec3 dz = vec3(0.0, 0.0, 1.0);

    // All rings evaluate the same filter at shared points. The coarser of the two
    // spacings limits the spectrum near each seam.
    float radius = max(abs(p.x), abs(p.y));
    float pixel = body.origin.w > 0.0 ? max(body.origin.w, radius / 8.0) : spacing;
    bool spectral = water.displacement.x != 0u;
    float spectralCompression = 0.0;
    if (spectral && analyticWeight > 0.0)
    {
        vec2 coordinate = p + body.origin.xz;
        for (int band = 0; band < 3; ++band)
        {
            float domain = body.cascadeLengths[band];
            float spacing = domain / 64.0;
            float weight = analyticWeight * (1.0 - shoreWeight) * (1.0 - smoothstep(0.055, 0.13, pixel / domain));
            if (weight <= 0.0)
                continue;

            vec2 uv = coordinate / domain;
            uint imageIndex = water.displacement[band];
            vec4 value = textureLod(prismTexture2D(none, imageIndex, water.repeatSampler), uv, 0.0);
            vec3 alongX = textureLod(prismTexture2D(none, imageIndex, water.repeatSampler), uv + vec2(1.0 / 64.0, 0.0), 0.0).xyz;
            vec3 alongZ = textureLod(prismTexture2D(none, imageIndex, water.repeatSampler), uv + vec2(0.0, 1.0 / 64.0), 0.0).xyz;
            displaced += value.xyz * weight;
            dx += (alongX - value.xyz) * (weight / spacing);
            dz += (alongZ - value.xyz) * (weight / spacing);
            spectralCompression += value.w * weight;
        }
    }

    float analytic = (spectral ? shoreWeight : 1.0) * analyticWeight;
    for (int i = 0; i != 6 && analytic > 0.0; ++i)
    {
        vec4 wave = body.waves[i];
        float k = length(wave.xy);
        if (wave.z == 0.0 || k * pixel >= 2.65)
            continue;
        float amplitude = wave.z * shoal * analytic * (1.0 - smoothstep(1.15, 2.65, k * pixel));
        float angle = dot(wave.xy, p) + wave.w;
        float sine = sin(angle);
        float cosine = cos(angle);
        vec2 direction = wave.xy / max(k, 1e-5);
        // Keep the summed steepness under one so the horizontal map stays regular.
        float chop = 0.72;
        displaced -= vec3(direction.x * chop * sine, -cosine, direction.y * chop * sine) * amplitude;
        vec3 derivative = vec3(direction.x * chop * cosine, sine, direction.y * chop * cosine) * amplitude;
        dx -= derivative * wave.x;
        dz -= derivative * wave.y;
    }

    waterSurf = 0.0;
    if (body.shore.w > 0.0 && shoreWeight > 0.0 && analyticWeight > 0.0)
    {
        float phase = shorePhase(p);
        float depth = shoreDepth(p);
        vec2 lateralAxis = vec2(-body.shore.y, body.shore.x);
        float along = dot(p + body.origin.xz, lateralAxis);
        float phaseSlope = body.bounds.z * body.shore.w / sqrt(max(depth, 0.02));
        float resolved = 1.0 - smoothstep(1.0, 2.9, pixel * phaseSlope);
        float potential = body.flow.w * (0.74 + 0.26 * shoreWeight);
        float surge = min(potential, 0.14 + max(depth, 0.0) * 0.39) * shoreWeight
                    * smoothstep(-0.15, 0.12, depth) * resolved * analyticWeight;
        vec3 packet = surfWavelet(along, phase);
        displaced.y += surge * packet.x;
        vec2 slope = surge * packet.y * (phaseSlope * body.shore.xy + 0.10 * lateralAxis);
        dx.y += slope.x;
        dz.y += slope.y;

        float breaking = smoothstep(0.14, 0.49, potential / max(depth, 0.12));
        float wet = smoothstep(-0.10, 0.13, depth + surge * packet.x);
        waterSurf = packet.z * breaking * wet * resolved * (1.0 - smoothstep(0.45, 2.9, depth));
    }

    if (simulated > 0.0)
    {
        vec4 field = shallowState(simulationUV);
        vec2 texel = body.shallowTexel.xy;
        float east = shallowState(simulationUV + vec2(texel.x, 0.0)).x;
        float north = shallowState(simulationUV + vec2(0.0, texel.y)).x;
        vec2 slope = clamp((vec2(east, north) - field.x) * body.shallowDomain.zw / texel, vec2(-2.0), vec2(2.0));
        displaced.y += (field.x - body.origin.y) * simulated;
        dx.y += slope.x * simulated;
        dz.y += slope.y * simulated;
        if (body.breaker.w > 0.0)
        {
            float foldWeight = simulated * (1.0 - smoothstep(0.43, 0.84, pixel / max(0.94, 3.05 * body.breaker.w)));
            vec2 worldXZ = p + body.origin.xz;
            vec4 folded = foldBreaker(worldXZ);
            vec2 stepSize = 0.27 * texel / body.shallowDomain.zw;
            vec3 alongX = foldBreaker(worldXZ + vec2(stepSize.x, 0.0)).xyz;
            vec3 alongZ = foldBreaker(worldXZ + vec2(0.0, stepSize.y)).xyz;
            displaced += folded.xyz * foldWeight;
            dx += (alongX - folded.xyz) * (foldWeight / stepSize.x);
            dz += (alongZ - folded.xyz) * (foldWeight / stepSize.y);
            waterSurf += folded.w * foldWeight;
        }
    }

    waterPosition = displaced + body.origin.xyz;
    waterNormal = normalize(cross(dz, dx));
    waterCoordinate = p;
    waterCompression = max(spectralCompression, 1.0 - (dx.x * dz.z - dx.z * dz.x));
    gl_Position = body.viewProjection * vec4(waterPosition, 1.0);
}
