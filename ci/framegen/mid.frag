#version 450
// The frame half way between the previous and the current one.
layout(set = 0, binding = 0) uniform sampler2D previousFrame;
layout(set = 0, binding = 1) uniform sampler2D currentFrame;
layout(set = 0, binding = 2, std430) readonly buffer Fine { vec2 fine[]; };
layout(push_constant) uniform Constants {
  layout(offset = 16) ivec2 outputOffset;
  vec2 outputSizeInv;
  ivec2 size;
  ivec2 fineGrid;
};
layout(location = 0) out vec4 colour;

vec2 vectorAt(ivec2 b) {
  b = clamp(b, ivec2(0), fineGrid - 1);
  return fine[b.y * fineGrid.x + b.x];
}

void main() {
  vec2 uv = (gl_FragCoord.xy - vec2(outputOffset)) * outputSizeInv;
  vec2 g = uv * vec2(size) / 16.0 - 0.5;
  ivec2 b = ivec2(floor(g));
  vec2 f = g - floor(g);
  vec2 d = mix(mix(vectorAt(b), vectorAt(b + ivec2(1, 0)), f.x),
               mix(vectorAt(b + ivec2(0, 1)), vectorAt(b + ivec2(1, 1)), f.x), f.y);
  vec2 half_d = d * 0.5 / vec2(size);
  vec3 now = textureLod(currentFrame, uv, 0.0).rgb;
  vec3 still = textureLod(previousFrame, uv, 0.0).rgb;
  vec3 from = textureLod(previousFrame, uv + half_d, 0.0).rgb;
  vec3 to = textureLod(currentFrame, uv - half_d, 0.0).rgb;
  // Where the two warped frames disagree the vector is wrong: show the current frame.
  float mismatch = dot(abs(from - to), vec3(0.333));
  vec3 result = mix(mix(from, to, 0.5), now, smoothstep(0.08, 0.22, mismatch));
  // Pixels that did not change at all (HUD, crosshair, subtitles) must not be dragged along.
  float unchanged = 1.0 - smoothstep(0.006, 0.03, dot(abs(now - still), vec3(0.333)));
  colour = vec4(mix(result, now, unchanged), 1.0);
}
