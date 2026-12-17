struct GatherPoint
{
    vec3 position;
    vec3 normal;
    ivec2 pixel;
    float footprint;
    float error;
    float light;
};

float gatherSimilarity(vec3 position, vec3 normal, GatherPoint point)
{
    return planeSupport(position, normal, point.position, point.normal, point.footprint);
}

// Receiver, surface, pixel data, history, PDF and three lighting moments.
ivec2 proposalCell(ivec2 tile, uint slot)
{
    return tile * ivec2(4, 8) + ivec2(int(slot), 0);
}
