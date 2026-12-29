#global #[Swag.StrictSafety]
#global internal
#global namespace Shading

// Tells whether the vertices of the traced scene can be in several ranges of a buffer, each with its descriptor.
//
// Most devices reach them all by one descriptor, and their shaders hold nothing to find another. [[Prism.RayVertexStorage.stageOf]]
// writes this constant again for the others.
const HasVertexPages = false
