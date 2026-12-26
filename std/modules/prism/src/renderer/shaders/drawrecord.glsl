// The transforms and deformation range of one draw, as Prism.DrawRecord packs them.
struct DrawRecord
{
    mat4 model;
    mat3x4 normalMatrix;   // The first W is one when the model has an inverse.
    uvec4 deformation;
    vec4 wind;
};

PRISM_BUFFER(DrawRecords) { DrawRecord records[]; } PRISM_BUFFER_INSTANCE(prismDrawTables);
