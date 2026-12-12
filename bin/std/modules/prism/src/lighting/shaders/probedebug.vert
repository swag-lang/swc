// Vertices of the debug views of the probe volume: in the probe view, the sphere of each probe the
// volume reads, vertex after vertex, a sphere per ProbeDebugVertices; in the atlas views, one
// triangle that covers the viewport at the near plane, in front of the scene.

layout(location = 0) out vec3 debugNormal;
layout(location = 1) flat out uint debugProbe;

void main()
{
    if (push.view != 1u)
    {
        vec2 corner = vec2((gl_VertexIndex << 1) & 2, gl_VertexIndex & 2);
        debugNormal = vec3(corner, 0.0);
        debugProbe  = 0u;
        gl_Position = vec4(corner * 2.0 - 1.0, -1.0, 1.0);
        return;
    }

    uint vertex = uint(gl_VertexIndex);
    uint probe  = vertex / ProbeDebugVertices;
    uint corner = vertex % 6u;
    uint cell   = (vertex % ProbeDebugVertices) / 6u;

    // A probe that gives no light at its place draws nothing, nor one of a coarse cascade at the
    // place of a probe of the finer one: its triangles have no area.
    uint  cascade = probe / probesPerCascade();
    ivec3 grid    = probeGridOf(probe);
    bool  hidden  = cascade > 0u && probeInCascade(cascade - 1u, grid * 2);
    if (hidden || !probeIsCurrent(probe, grid) || probeState(probe) == ProbeStatePending)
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
