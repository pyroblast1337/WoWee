#version 450

// The doodad caster side of the shadow map, many instances of one model a draw.
//
// shadow.vert.glsl draws one instance a draw, with the light-space and model
// matrices multiplied together on the CPU. A forest is thousands of trees of a
// dozen kinds, so that was thousands of draws and push-constant writes on the
// main thread every frame. Here each instance's model matrix is read out of
// a buffer by gl_InstanceIndex (the draw's firstInstance is where the model's
// run of instances starts), and the push block carries what every instance
// of the model shares.
//
// The wind is shadow_sway.glsli, the same code shadow.vert.glsl runs.
layout(push_constant) uniform Push {
    mat4 lightSpace;        // the light-space matrix alone; the model is per instance
    vec4 sway;              // z reference height, w amplitude (xy: per instance, below)
    ivec4 flags;            // x useTexture, y alphaTest, z foliageSway
    vec4 wind;              // x windTime
} push;

layout(std430, set = 1, binding = 0) readonly buffer ShadowInstances {
    mat4 instanceModel[];
};

layout(location = 0) in vec3 aPos;
layout(location = 1) in vec2 aTexCoord;
layout(location = 2) in vec4 aBoneWeights;
layout(location = 3) in vec4 aBoneIndicesF;

layout(location = 0) out vec2 TexCoord;

#include "shadow_sway.glsli"

void main() {
    mat4 model = instanceModel[gl_InstanceIndex];
    vec4 pos = vec4(aPos, 1.0);

    // The instance's own origin gives the wind its per-tree phase, as the
    // sway slot's xy does in shadow.vert.glsl.
    if (push.flags.z != 0) {
        pos.xy += shadowFoliageSway(aPos, model[3].xy, push.sway.z, push.sway.w, push.wind.x);
    }

    TexCoord = aTexCoord;
    gl_Position = push.lightSpace * (model * pos);
}
