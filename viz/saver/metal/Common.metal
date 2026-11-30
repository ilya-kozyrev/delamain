// Shared by every shader of the saver: each other .metal file is compiled as its own library with this text in front
// (METAL-PORT.md, section 3.4), so that a mistake in one slice's shaders cannot take another's down.
#include <metal_stdlib>
using namespace metal;

struct ViewU { float4 camera; float time; float emission; float terrainFade; float impulse; };

// GL clip z is -1...1 and Metal's is 0...1; the depth order is the same, so offsets like -0.000002 survive.
inline float4 project(float3 p, float4 camera) {
  float2 xy = (p.xy - camera.xy) * camera.zw * float2(2.0, -2.0) + float2(-1.0, 1.0);
  return float4(xy, p.z * 0.5 + 0.5, 1.0);
}

// GLSL semantics where MSL differs or leaves the case undefined.
inline float gl_mod(float x, float y) { return x - y * floor(x / y); }   // fmod truncates towards zero
inline float gl_smoothstep(float e0, float e1, float x) {                // e0 > e1 is used by the fog and painter modes 8, 10
  float t = clamp((x - e0) / (e1 - e0), 0.0, 1.0);
  return t * t * (3.0 - 2.0 * t);
}
