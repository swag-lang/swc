layout(location = 0) out vec3 waterPosition;
layout(location = 1) out vec3 waterNormal;
layout(location = 2) out vec2 waterCoordinate;
layout(location = 3) out float waterCompression;
layout(location = 4) out float waterSurf;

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
        vec2 worldXZ = p + body.origin.xz;
        vec2 stepSize = texel / body.shallowDomain.zw;
        float shoulder = breakerShoulder(worldXZ);
        east += breakerShoulder(worldXZ + vec2(stepSize.x, 0.0));
        north += breakerShoulder(worldXZ + vec2(0.0, stepSize.y));
        vec2 slope = clamp((vec2(east, north) - (field.x + shoulder)) / stepSize, vec2(-2.0), vec2(2.0));
        displaced.y += (field.x + shoulder - body.origin.y) * simulated;
        dx.y += slope.x * simulated;
        dz.y += slope.y * simulated;
    }

    waterPosition = displaced + body.origin.xyz;
    waterNormal = normalize(cross(dz, dx));
    waterCoordinate = p;
    waterCompression = max(spectralCompression, 1.0 - (dx.x * dz.z - dx.z * dz.x));
    gl_Position = body.viewProjection * vec4(waterPosition, 1.0);
}
