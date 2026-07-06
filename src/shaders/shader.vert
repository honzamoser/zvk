#version 450
layout(location = 0) in vec2 inPosition;
layout(location = 1) in vec3 inColor;

layout(location = 0) out vec3 fragColor;

// --- NEW: Define the Push Constant Block ---
layout(push_constant) uniform PushConstants {
    vec2 offset;
    vec2 scale;
} pcs;

void main() {
    // Multiply position by scale, then add the offset
    vec2 finalPosition = (inPosition * pcs.scale) + pcs.offset;

    gl_Position = vec4(finalPosition, 0.0, 1.0);
    fragColor = inColor;
}
