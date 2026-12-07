// The vector painter (S3): painter.js program 9 line for line (METAL-PORT.md, sections 1.3, 1.5).
// PORTED_FROM viz/assets/gl/painter.js GLSL sha256:c0802961d172b775eab2b996ab2d3b3604f2ccfc8d391162e1bbc9612e9cb1de
//   (the hash is of the whole painter.js file). Modes 3 (gpuBeam) and 12 (smoke) are out of the port: nothing in the
//   saver emits them (Contracts.swift). Mode 6 (drawImageOutline, the flying taxi's outline) is in since the S8 merge.
// Compiled as its own library with Common.metal in front. Vertex buffer 0: pos3 rgba4 uv2 mode1 (40 B); buffer 1: ViewU.

struct PainterIn { float3 position [[attribute(0)]]; float4 color [[attribute(1)]]; float2 local [[attribute(2)]]; float kind [[attribute(3)]]; };
struct PainterOut { float4 position [[position]]; float4 col; float2 uv; float mode [[flat]]; };

vertex PainterOut painter_vs(PainterIn in [[stage_in]], constant ViewU& v [[buffer(1)]]) {
  PainterOut o;
  o.position = project(in.position, v.camera);
  o.col = in.color;
  o.uv = in.local;
  o.mode = in.kind;
  return o;
}

fragment float4 painter_fs(PainterOut in [[stage_in]], texture2d<float> art [[texture(0)]], sampler s [[sampler(0)]]) {
  float4 c = in.col;
  float2 uv = in.uv;
  float mode = in.mode;
  if (mode == 1.0) { float r = length(uv); c.a *= pow(max(0.0, 1.0 - r), 2.0); }
  if (mode == 2.0) c.a *= clamp(1.0 - uv.y, 0.0, 1.0);
  if (mode == 4.0) c *= art.sample(s, uv);
  if (mode == 5.0) c.a *= pow(clamp(uv.y, 0.0, 1.0), 1.7);
  if (mode == 6.0) {
    float2 px = 4.0 / float2(art.get_width(0), art.get_height(0));
    float a = art.sample(s, uv).a, edge = 0.0;
    for (int x = -1; x <= 1; x++) for (int y = -1; y <= 1; y++) edge = max(edge, art.sample(s, uv + float2(x, y) * px).a);
    c.a *= max(0.0, edge - a);
  }
  if (mode == 7.0) { float r = length(uv); c.a *= 1.0 - smoothstep(1.0 - fwidth(r), 1.0, r); }
  if (mode == 8.0) c.a *= exp(-uv.y * uv.y * 3.0) * gl_smoothstep(1.0, 0.8, abs(uv.y));
  if (mode == 10.0) c.a *= exp(-dot(uv, uv) * 3.0) * gl_smoothstep(1.0, 0.8, length(uv));
  if (mode == 9.0) c.a *= 1.0 - smoothstep(1.0 - max(fwidth(uv.y), 0.05), 1.0, abs(uv.y));
  if (c.a < 0.002) discard_fragment();
  return c;
}
