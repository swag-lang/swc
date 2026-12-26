float terrainMacroCorner(uint x, uint z, uint mask, uint seed)
{
    uint word = ((x & mask) * 0x9E3779B9u) ^ ((z & mask) * 0x85EBCA6Bu) ^ seed;
    word = (word ^ (word >> 16)) * 0x7FEB352Du;
    return float((word ^ (word >> 15)) & 65535u) / 65535.0;
}

float terrainMacroBand(vec2 at, uint mask, uint seed)
{
    vec2 origin = floor(at);
    uvec2 cell = uvec2(ivec2(origin));
    vec2 f = at - origin;
    vec2 t = f * f * (3.0 - 2.0 * f);
    float a = terrainMacroCorner(cell.x, cell.y, mask, seed);
    float b = terrainMacroCorner(cell.x + 1u, cell.y, mask, seed);
    float c = terrainMacroCorner(cell.x, cell.y + 1u, mask, seed);
    float d = terrainMacroCorner(cell.x + 1u, cell.y + 1u, mask, seed);
    return mix(mix(a, b, t.x), mix(c, d, t.x), t.y);
}

float terrainMacroGain(vec2 uv, float strength)
{
    if (strength <= 0.0)
        return 1.0;

    vec2 phase = uv - floor(uv / 256.0) * 256.0;
    float broad = terrainMacroBand(phase / 32.0, 7u, 87211u);
    float local = terrainMacroBand(phase / 8.0, 31u, 17027u);
    return 1.0 + strength * (1.3 * broad + 0.7 * local - 1.0);
}

vec2 terrainDetailUv(vec2 uv, float strength)
{
    if (strength <= 0.0)
        return uv;

    vec2 phase = (uv - floor(uv / 256.0) * 256.0) / 8.0;
    float u = terrainMacroBand(phase, 31u, 31039u);
    float v = terrainMacroBand(phase, 31u, 57457u);
    return uv + (vec2(u, v) - 0.5) * (3.0 * strength);
}
