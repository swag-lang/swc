// Vertices of the debug views of the probe volume: in the probe view, the sphere of each probe the
// volume reads, vertex after vertex, a sphere per ProbeDebugVertices; in the atlas views, one
// triangle that covers the viewport at the near plane, in front of the scene.

layout(location = 0) out vec3 debugNormal;
layout(location = 1) flat out uint debugProbe;

void drawInstanceBounds(uint vertex)
{
    uint node = vertex / 36u;
    uint face = (vertex % 36u) / 6u;
    const vec2 corners[6] = vec2[6](vec2(0, 0), vec2(1, 0), vec2(1, 1),
                                    vec2(0, 0), vec2(1, 1), vec2(0, 1));
    vec2 uv = corners[vertex % 6u];
    uvec4 lo = prismBuffer(probeDebugBuffers, push.bounds).texels[node * 2u];
    uvec4 hi = prismBuffer(probeDebugBuffers, push.bounds).texels[node * 2u + 1u];
    uint axis = face / 2u;
    vec3 corner = vec3(0.0);
    corner[axis] = float(face % 2u);
    corner[(axis + 1u) % 3u] = uv.x;
    corner[(axis + 2u) % 3u] = uv.y;
    debugNormal = vec3(uv, 0.0);
    debugProbe = hi.w; // Zero for an internal node, number of instances for a leaf.
    gl_Position = push.viewProjection * vec4(mix(uintBitsToFloat(lo.xyz), uintBitsToFloat(hi.xyz), corner), 1.0);
}

void main()
{
    if (push.view == ProbeDebugInstanceBvh)
    {
        drawInstanceBounds(uint(gl_VertexIndex));
        return;
    }

    if (push.view != ProbeDebugIrradiance && push.view != ProbeDebugState)
    {
        vec2 corner = vec2((gl_VertexIndex << 1) & 2, gl_VertexIndex & 2);
        debugNormal = vec3(corner, 0.0);
        debugProbe  = 0u;
        gl_Position = vec4(corner * 2.0 - 1.0, -1.0, 1.0);
        return;
    }

    uint vertex = uint(gl_VertexIndex);
    uint corner = vertex % 6u;
    uint cell   = (vertex % ProbeDebugVertices) / 6u;

    // A probe that gives no light at its place draws nothing, nor one of a coarse cascade at the
    // place of a probe of the finer one: its triangles have no area.
    ivec3 grid;
    uint  probe   = probeActiveIndex(vertex / ProbeDebugVertices, grid);
    uint  cascade = probe / probesPerCascade();
    bool  hidden  = cascade > 0u && probeInCascade(cascade - 1u, grid * 2);
    bool current  = probeIsCurrent(probe, grid);
    bool hasTile  = current && probeState(probe) != ProbeStatePending;
    if (hidden || (push.view == ProbeDebugIrradiance && !hasTile))
    {
        gl_Position = vec4(0.0, 0.0, -2.0, 1.0);
        debugNormal = vec3(0.0, 1.0, 0.0);
        debugProbe  = probe;
        return;
    }

    const uint slices[6] = uint[6](0u, 1u, 1u, 0u, 1u, 0u);
    const uint stacks[6] = uint[6](0u, 0u, 1u, 0u, 1u, 1u);
    float around = float(cell % ProbeDebugSlices + slices[corner]) / float(ProbeDebugSlices) * 2.0 * ProbePi;
    float up     = float(cell / ProbeDebugSlices + stacks[corner]) / float(ProbeDebugStacks) * ProbePi;
    vec3  normal = vec3(sin(up) * cos(around), cos(up), sin(up) * sin(around));

    float radius  = push.radius * probeCascadeSpacing(cascade).x;
    debugNormal = normal;
    debugProbe  = probe;
    gl_Position = push.viewProjection * vec4(probePosition(probe, grid) + normal * radius, 1.0);
}
