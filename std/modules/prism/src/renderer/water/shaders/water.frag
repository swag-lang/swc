layout(location = 0) in vec3 waterPosition;
layout(location = 1) in vec3 waterNormal;
layout(location = 2) in vec2 waterCoordinate;
layout(location = 3) in float waterCompression;
layout(location = 4) in float waterSurf;
layout(location = 0) out vec4 fragment;

float depthAt(vec2 uv)
{
    ivec2 at = clamp(ivec2(uv * body.viewport.xy), ivec2(0), ivec2(body.viewport.xy) - 1);
    return texelFetch(prismTextures2D[nonuniformEXT(water.depth)], at, 0).x;
}

bool insideWaterView(vec3 p)
{
    return all(greaterThan(p, vec3(0.0))) && all(lessThan(p, vec3(1.0)));
}

vec3 waterScene(vec2 uv)
{
    return textureLod(prismTexture2D(none, water.scene, water.samplerIndex), uv, 0.0).rgb;
}

vec3 reflectedLight(vec3 origin, vec4 raster, vec3 direction, float roughness)
{
    vec3 incoming = mix(body.ground.rgb, body.sky.rgb, smoothstep(-0.15, 0.7, direction.y));
    if (water.environment != 0u)
        incoming = textureLod(prismTextureCube(none, water.environment, water.environmentSampler), mat3(body.environmentRotation) * direction, roughness * body.sky.w).rgb * body.sunlight.w;

    const float Start = 0.12;
    float reach = body.ground.w;
    if (water.depth == 0u || reach <= Start || roughness >= 0.32 || direction.y <= -0.025)
        return incoming;

    // Reuse the rasterized origin and project the direction once.
    // NDC depth is affine along the projected segment.
    // Clip the segment before allocating samples so a ray near a border spends
    // its search on the visible part of the ray.
    vec4 delta = body.viewProjection * vec4(direction, 0.0);
    vec3 ndc = vec3(raster.xy / body.viewport.xy, raster.z) * 2.0 - 1.0;
    vec4 start = vec4(ndc, 1.0) / raster.w + delta * Start;
    if (start.w <= 0.0)
        return incoming;

    float end = reach;
    if (delta.w < 0.0)
        end = min(end, Start + (start.w - max(start.w * 0.02, 0.001)) / -delta.w);
    if (end <= Start)
        return incoming;

    vec3 first = toScreen(start);
    if (!insideWaterView(first))
        return incoming;
    vec3 span = toScreen(start + delta * (end - Start)) - first;
    vec3 border = mix(first, 1.0 - first, greaterThanEqual(span, vec3(0.0))) / max(abs(span), vec3(0.00001));
    float last = min(1.0, min(border.x, min(border.y, border.z)));
    span *= last;
    vec2 pixels = span.xy * body.viewport.xy;
    if (dot(pixels, pixels) < 1.0)
        return incoming;

    float previous = 0.0;
    bool front = depthAt(first.xy) >= first.z;
    for (int step = 1; step <= 8; ++step)
    {
        float fraction = float(step) * 0.125;
        float t = fraction * fraction;
        vec3 p = first + span * t;
        float depth = depthAt(p.xy);
        bool crossed = depth < p.z;
        if (front && crossed)
        {
            // Refine only a bracketed crossing, and keep its last opaque sample.
            float high = t;
            for (int refine = 0; refine < 3; ++refine)
            {
                float middle = (previous + high) * 0.5;
                vec3 candidate = first + span * middle;
                float sampleDepth = depthAt(candidate.xy);
                if (sampleDepth < candidate.z)
                {
                    high = middle;
                    depth = sampleDepth;
                }
                else
                    previous = middle;
            }

            vec2 hit = (first + span * high).xy;
            float edge = min(min(hit.x, hit.y), 1.0 - max(hit.x, hit.y));
            if (edge <= 0.012)
                return incoming;

            vec3 relative = toWorld(hit, depth) - origin;
            float distance = dot(relative, direction);
            if (distance <= 0.08 || distance >= reach || relative.y <= -0.19)
                return incoming;

            // A depth jump can mimic a crossing in the image. Reject it in world space.
            float thickness = 0.11 + 0.020 * distance;
            vec3 separation = relative - direction * distance;
            float errorSquared = dot(separation, separation);
            if (errorSquared >= thickness * thickness)
                return incoming;

            float error = sqrt(errorSquared);
            float horizon = smoothstep(-0.025, 0.065, direction.y);
            float confidence = (1.0 - smoothstep(thickness * 0.36, thickness, error))
                             * smoothstep(0.012, 0.11, edge)
                             * smoothstep(0.08, 0.25, distance)
                             * (1.0 - smoothstep(0.78, 1.0, distance / reach))
                             * smoothstep(-0.19, 0.0, relative.y)
                             * (1.0 - smoothstep(0.15, 0.32, roughness)) * horizon;
            return mix(incoming, waterScene(hit), confidence);
        }
        front = !crossed;
        previous = t;
    }
    return incoming;
}

float causticFocus(vec2 receiver, float depth, vec2 rippleUv, vec2 surface, float footprint, float lod, float transmittedLight)
{
    vec3 sun = body.sunDirection.xyz;
    float altitude = max(sun.y, 0.0) * body.sunDirection.w;
    float cosWaterSun = sqrt(1.0 - AirToWater * AirToWater * (1.0 - altitude * altitude));
    float incoming = (0.54 + body.suspended.w / cosWaterSun) * depth;
    float visibility = altitude * (1.0 - smoothstep(0.13, 0.62, footprint))
                     * smoothstep(0.025, 0.32, depth) * exp(-incoming);
    // The projected detail can only modulate the transmitted scene.
    float accepted = smoothstep(0.0015, 0.004, visibility * transmittedLight);
    if (visibility <= 0.004 || accepted <= 0.0)
        return 0.0;

    // Locate the refracting patch by tracing from the receiver toward the sun.
    vec2 lightSlope = sun.xz * (AirToWater / cosWaterSun);
    vec2 source = receiver + lightSlope * depth;
    vec2 slopeX = vec2(0.0);
    vec2 slopeZ = vec2(0.0);
    if (water.simulation != 0u)
    {
        vec2 uv = (source - body.shallowDomain.xy) * body.shallowDomain.zw;
        float weight = shallowWeight(uv);
        if (weight > 0.0)
        {
            vec4 center = shallowState(uv);
            visibility *= mix(1.0, smoothstep(0.008, 0.07, center.y), weight);
            if (visibility <= 0.004)
                return 0.0;

            vec2 curvature = textureLod(prismTexture2D(none, water.velocity, water.samplerIndex), uv, 0.0).zw;
            slopeX = vec2(center.w, curvature.x) * weight;
            slopeZ = curvature * weight;
        }
    }

    // Use the prefiltered slope derivatives of the same capillary detail band.
    vec2 uv = rippleUv + (source - surface) / 3.2;
    vec4 stored = textureLod(prismTexture2D(none, water.curvatureMap, water.repeatSampler), uv, lod);
    vec4 capillary = (stored * 255.0 - 128.0) * (128.0 * 0.21 / (255.0 * 3.2) * body.wind.w);
    slopeX += capillary.xy;
    slopeZ += capillary.zw;

    // Linearize Snell's law about level water. An oblique sun stretches the
    // sensitivity along its projected direction.
    float bend = depth * (AirToWater * altitude / cosWaterSun - 1.0);
    vec2 dx = vec2(1.0, 0.0) + bend * (slopeX + dot(slopeX, lightSlope) * lightSlope);
    vec2 dz = vec2(0.0, 1.0) + bend * (slopeZ + dot(slopeZ, lightSlope) * lightSlope);
    float area = dx.x * dz.y - dx.y * dz.x;
    // A finite angular spread caps the gain at a fold of the projected patch.
    const float Spread2 = 0.16;
    float focus = inversesqrt(area * area + Spread2) - inversesqrt(1.0 + Spread2);
    return clamp(focus, -0.22, 1.35) * visibility * accepted;
}

void main()
{
    vec2 uv = gl_FragCoord.xy / body.viewport.xy;
    vec2 p = waterCoordinate;
    vec2 worldCoordinate = p + body.origin.xz;
    float footprint = max(length(dFdx(p)), length(dFdy(p)));
    float signedDepth = shoreDepth(p);
    vec4 field = vec4(0.0);
    vec2 velocity = vec2(0.0);
    float simulated = 0.0;
    if (water.simulation != 0u)
    {
        vec2 flowUV = (worldCoordinate - body.shallowDomain.xy) * body.shallowDomain.zw;
        simulated = shallowWeight(flowUV);
        if (simulated > 0.0)
        {
            field = shallowState(flowUV);
            velocity = textureLod(prismTexture2D(none, water.velocity, water.samplerIndex), flowUV, 0.0).rg;
        }
        if (simulated >= 0.85 && field.y < 0.008)
            discard;
    }
    if (simulated <= 0.5 && body.shore.w > 0.0 && signedDepth < -0.14 - body.flow.w)
        discard;

    vec3 v = normalize(body.eye.xyz - waterPosition);
    if (body.viewport.z != 0.0)
        v = normalize(toWorld(uv, 0.0) - toWorld(uv, 0.5));

    // Two filtered, decorrelated bands travel with the wind and the current.
    // The highest band vanishes into roughness before it can alias at a glancing view.
    vec2 advected = worldCoordinate - body.flow.xy * body.eye.w;
    vec2 rippleUv = (advected - body.wind.xy * (0.31 * body.eye.w)) / 3.2;
    vec2 secondUv = vec2(dot(advected, vec2(0.61, 0.79)), dot(advected, vec2(-0.79, 0.61))) / 5.3
                  + body.wind.yx * (0.035 * body.eye.w);
    float lod = max(log2(max(40.0 * footprint, 0.25)), 0.0);
    float detail = 1.0 - smoothstep(0.075, 0.68, footprint);
    vec4 micro = textureLod(prismTexture2D(none, water.detailMap, water.repeatSampler), rippleUv, lod);
    vec4 rough = textureLod(prismTexture2D(none, water.detailMap, water.repeatSampler), secondUv, max(lod - 0.65, 0.0));
    vec2 ripples = (micro.rg * 2.0 - 1.0) * 0.21 + (rough.gr * 2.0 - 1.0) * 0.135;
    // Two short backtraces in world space keep the phase continuous through bends.
    // Suppress slopes along the current to stretch highlights downstream.
    float speed = length(velocity);
    float streamed = simulated * smoothstep(0.05, 0.85, speed);
    vec4 strands = rough;
    if (streamed > 0.0 && detail > 0.0)
    {
        vec2 along = velocity / max(speed, 0.01);
        vec2 lanes = worldCoordinate * 0.76;
        float phase = fract(body.eye.w * 0.62);
        float alternate = fract(phase + 0.5);
        float blend = 1.0 - abs(2.0 * phase - 1.0);
        vec2 travel = velocity * (0.76 / 0.62);
        float strandLod = max(log2(max(footprint * 128.0 * 0.76, 0.25)), 0.0);
        vec4 first = textureLod(prismTexture2D(none, water.detailMap, water.repeatSampler), lanes - phase * travel, strandLod);
        vec4 second = textureLod(prismTexture2D(none, water.detailMap, water.repeatSampler), lanes + vec2(0.41, 0.29) - alternate * travel, strandLod);
        strands = mix(second, first, blend);
        vec2 slope = strands.rg * 2.0 - 1.0;
        vec2 stretched = slope - along * (0.78 * dot(slope, along));
        ripples = mix(ripples, ripples * 0.53 + 0.28 * stretched, streamed);
    }

    vec3 n = normalize(waterNormal + vec3(ripples.x, 0.0, ripples.y) * (detail * body.wind.w));
    bool above = dot(v, waterNormal) >= 0.0;
    n = above ? n : -n;
    float nv = clamp(dot(n, v), 0.0, 1.0);
    float eta = above ? AirToWater : 1.333;
    float sinTransmitted2 = eta * eta * (1.0 - nv * nv);
    float ct = sqrt(max(1.0 - sinTransmitted2, 0.0));
    vec3 direction = -eta * v + (eta * nv - ct) * n;
    float a = (eta * nv - ct) / max(eta * nv + ct, 0.001);
    float b = (nv - eta * ct) / max(nv + eta * ct, 0.001);
    float fresnel = sinTransmitted2 >= 1.0 ? 1.0 : 0.5 * (a * a + b * b);

    vec2 sampleUv = uv;
    float path = body.absorption.w;
    float verticalDepth = path;
    float solidDistance = path;
    vec2 causticPoint = worldCoordinate;
    float causticDepth = 0.0;
    if (water.depth != 0u && (above || fresnel < 0.999))
    {
        float stored = depthAt(uv);
        if (stored < 1.0)
        {
            vec3 bottom = toWorld(uv, stored);
            float separation = waterPosition.y - bottom.y;
            verticalDepth = above ? max(separation, 0.0) : abs(separation);
            causticPoint = bottom.xz;
            causticDepth = max(separation, 0.0);
            solidDistance = length(bottom - waterPosition);
            path = min(solidDistance, path);
            if (fresnel < 0.999 && verticalDepth > 0.018)
            {
                float travel = min(0.9 * verticalDepth / max(abs(direction.y), 0.15), 4.0);
                vec4 clip = body.viewProjection * vec4(waterPosition + direction * travel, 1.0);
                vec3 candidate = clip.w > 0.0 ? toScreen(clip) : vec3(-1.0);
                if (insideWaterView(candidate))
                {
                    float sampled = depthAt(candidate.xy);
                    if (sampled < 1.0)
                    {
                        vec3 receiver = toWorld(candidate.xy, sampled);
                        float beneath = waterPosition.y - receiver.y;
                        if ((!above || beneath > 0.0) && dot(receiver - waterPosition, n) < -0.004)
                        {
                            float border = min(min(candidate.x, candidate.y), 1.0 - max(candidate.x, candidate.y));
                            float gap = dot(receiver - waterPosition, direction) - travel;
                            float continuity = smoothstep(-0.14, 0.10, gap) * (1.0 - smoothstep(0.23, 1.35, gap));
                            float weight = smoothstep(0.0, 0.025, border) * smoothstep(0.018, 0.16, verticalDepth) * continuity;
                            if (above)
                                weight *= smoothstep(0.0, 0.09, beneath);
                            sampleUv = mix(uv, candidate.xy, weight);
                            causticPoint = mix(causticPoint, receiver.xz, weight);
                            causticDepth = mix(causticDepth, max(beneath, 0.0), weight);
                            path = mix(path, min(body.absorption.w, length(receiver - waterPosition)), weight);
                        }
                    }
                }
            }
        }
    }

    if (simulated > 0.0 && above)
        verticalDepth = mix(verticalDepth, min(verticalDepth, field.y), simulated);

    vec3 sigma = max(body.absorption.rgb + body.scattering.rgb + vec3(body.suspended.w), vec3(0.0001));
    float opticalLength = above ? path : min(length(body.eye.xyz - waterPosition), body.absorption.w);
    vec3 transmission = exp(-sigma * opticalLength);
    vec3 scattered = (body.sky.rgb * 0.68 + body.sunlight.rgb * (0.026 * max(body.sunDirection.y, 0.0)))
                   * (body.scattering.rgb + body.suspended.rgb) / sigma;
    vec3 refracted = scattered * (1.0 - transmission);
    if (fresnel < 0.999)
    {
        vec3 transmitted = waterScene(sampleUv) * transmission;
        float transmittedLight = max(max(transmitted.r, transmitted.g), transmitted.b) * (1.0 - fresnel);
        float focus = above && causticDepth > 0.025
                    ? causticFocus(causticPoint, causticDepth, rippleUv, waterPosition.xz,
                                   footprint, lod, transmittedLight) : 0.0;
        refracted += transmitted * (1.0 + focus);
    }

    float rapids = simulated * smoothstep(0.32, 2.4, speed);
    float roughness = clamp(body.flow.z + 0.075 * (1.0 - detail) + 0.042 * rapids, 0.025, 0.8);
    vec3 reflected = reflect(-v, n);
    vec3 reflection = reflectedLight(waterPosition, gl_FragCoord, reflected, roughness);
    vec3 lit = mix(refracted, reflection, fresnel);

    float nl = max(dot(n, body.sunDirection.xyz), 0.0);
    if (nl > 0.0 && above)
    {
        vec3 h = normalize(v + body.sunDirection.xyz);
        float nh = max(dot(n, h), 0.0);
        float r2 = roughness * roughness;
        float alpha2 = r2 * r2 + 0.000015;
        float d = nh * nh * (alpha2 - 1.0) + 1.0;
        float visibility = 0.5 / max(nl * sqrt(nv * nv * (1.0 - alpha2) + alpha2)
                                   + nv * sqrt(nl * nl * (1.0 - alpha2) + alpha2), 0.0001);
        float hv = 1.0 - max(dot(h, v), 0.0);
        float f = 0.02037 + 0.97963 * hv * hv * hv * hv * hv;
        lit += body.sunlight.rgb * (nl * f * visibility * alpha2 / (3.14159265 * d * d));
    }

    if (above && body.scattering.w > 0.0)
    {
        float crest = smoothstep(0.14, 0.44, waterCompression);
        float contact = smoothstep(0.008, 0.048, verticalDepth) * (1.0 - smoothstep(0.065, 0.24, verticalDepth))
                      * (1.0 - smoothstep(0.18, 0.65, solidDistance));
        float authoredSpeed = length(body.flow.xy);
        vec2 downstream = body.flow.xy / max(authoredSpeed, 0.01);
        vec2 lateral = vec2(-downstream.y, downstream.x);
        vec2 trail = vec2(dot(advected, lateral) * 0.42, dot(advected, downstream) * 0.11);
        vec4 streaks = rough;
        if (authoredSpeed > 0.4)
            streaks = textureLod(prismTexture2D(none, water.detailMap, water.repeatSampler), trail, max(lod - 0.6, 0.0));
        float current = smoothstep(0.45, 2.4, authoredSpeed) * smoothstep(0.22, 0.58, streaks.a)
                      * (0.16 + 0.40 * contact) * (1.0 - smoothstep(0.14, 0.75, footprint));

        float bubbles = smoothstep(0.14, 0.86, micro.b);
        float holes = smoothstep(0.26, 0.60, rough.a);
        float lace = mix(0.33 + 0.31 * bubbles + 0.36 * holes, 0.58, 1.0 - detail);
        float front = waterSurf * mix(0.55, 1.65, holes);
        float density = 1.0 - exp(-field.z * body.scattering.w);
        float cellular = mix(micro.b, strands.b, streamed * 0.78);
        float grain = mix(rough.a, strands.a, streamed);
        // Loose bubbles leave most of the water visible. Only a higher
        // transported concentration can form a continuous sheet.
        float envelope = smoothstep(0.055, 0.60, density);
        float packed = smoothstep(0.48, 0.86, density);
        float flecks = smoothstep(0.56, 0.91, cellular + 0.31 * density + (grain - 0.50) * (0.12 + 0.46 * detail));
        float closeCoverage = mix(0.58 * flecks, 0.23 + 0.57 * flecks, packed);
        float coverage = envelope * mix(0.075 + 0.25 * packed, closeCoverage, detail);
        // Open small gaps in the lip where its air coverage is thin.
        float pores = smoothstep(0.28, 0.72, cellular * 0.77 + grain * 0.23);
        float breaking = waterSurf * mix(0.58, 0.24 + 0.72 * pores, detail);
        float transported = max(coverage, breaking) * smoothstep(0.01, 0.050, field.y);
        float contactFoam = 0.48 * contact * max(crest, smoothstep(0.45, 1.8, authoredSpeed));
        float fallback = clamp((crest + contactFoam + front + current) * lace * body.scattering.w, 0.0, 1.0);
        float foam = mix(fallback, transported, simulated);
        vec3 light = body.sky.rgb * 0.9 + body.sunlight.rgb * (0.24 * max(body.sunDirection.y, 0.0));
        vec3 foamLight = light * mix(0.76, 0.98 + 0.16 * cellular, simulated);
        lit = mix(lit, foamLight, foam);
    }

    // At a real intersection, the optical film thins into the solid. A low
    // viewing angle can see a shallow bed through a long stretch of water.
    float filmDepth = max(verticalDepth, 0.20 * solidDistance);
    if (above && filmDepth < 0.072)
        lit = mix(waterScene(uv), lit, smoothstep(0.0, mix(0.072, 0.028, simulated), filmDepth));

    fragment = vec4(lit, 1.0);
}
