package renderer

TEX_R8 :: 0
TEX_RGBA8 :: 1
// In dui's format, for passes to draw into.
TEX_TARGET :: 2

// Textures one draw can sample besides the gradient ramp: ramp + 15 is the 16 sampled textures
// per shader stage SDL's GPU API allows. More distinct textures split the batch.
TEX_SLOTS :: 15
