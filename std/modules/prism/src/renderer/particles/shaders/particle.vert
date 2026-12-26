struct ParticleRecord
{
    vec4 sphere;
    vec4 color;
    vec4 effect;
};
PRISM_BUFFER(ParticleRecords) { ParticleRecord items[]; } PRISM_BUFFER_INSTANCE(particleRecords);
PRISM_BUFFER(ParticlePaneMasks) { uint items[]; } PRISM_BUFFER_INSTANCE(particlePaneMasks);

layout(location = 0) out vec3 particlePlace;
layout(location = 1) out vec2 particleCorner;
layout(location = 2) out vec4 particleColor;
layout(location = 3) flat out vec3 particleEffect;

void main()
{
    const vec2 corners[6] = vec2[6](vec2(-1, -1), vec2(1, -1), vec2(1, 1),
                                     vec2(-1, -1), vec2(1, 1), vec2(-1, 1));
    uint record = uint(gl_VertexIndex) / 6u;
    if (prismPush.visibilityDraw != 0u &&
        (prismBuffer(particlePaneMasks, prismPush.visibilityDraw).items[record] & prismPush.drawIndex) == 0u)
    {
        gl_Position = vec4(0, 0, 2, 1);
        return;
    }
    ParticleRecord particle = prismBuffer(particleRecords, prismPush.drawTable).items[record];
    vec2 corner = corners[uint(gl_VertexIndex) % 6u];
    uint trail = uint(particle.effect.z);
    particleColor = particle.color;
    if (trail != 0u)
    {
        ParticleRecord tip = prismBuffer(particleRecords, prismPush.drawTable).items[trail];
        if (corner.y > 0.0)
        {
            vec3 side = prismBuffer(particleRecords, prismPush.drawTable).items[trail + 1u].sphere.xyz;
            particlePlace = tip.sphere.xyz + side * corner.x;
            particleColor = tip.color;
        }
        else
            particlePlace = particle.sphere.xyz + tip.effect.xyz * corner.x;
    }
    else
    {
        vec3 right = normalize(vec3(viewProjection[0].x, viewProjection[1].x, viewProjection[2].x));
        vec3 up    = normalize(vec3(viewProjection[0].y, viewProjection[1].y, viewProjection[2].y));
        particlePlace = particle.sphere.xyz + (right * corner.x + up * corner.y) * particle.sphere.w;
    }
    particleCorner = corner;
    particleEffect = vec3(particle.effect.xy, trail != 0u ? 1.0 : 0.0);
    gl_Position    = strictTransform(viewProjection, vec4(particlePlace, 1));
}
