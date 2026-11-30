// The S1 test card: proves that a CAMetalLayer composites inside legacyScreenSaver and calibrates the budget with a load
// shaped like the city (250k triangles, MSAA 4x, the 960x540 glow and blur passes of METAL-PORT.md, section 3.2).

struct ProbeU { float2 size; float time; float emission; uint counter; };   // the drawable's pixels, seconds, the shown frame number
struct ProbeMeshIn { float3 position [[attribute(0)]]; float3 color [[attribute(1)]]; };
struct ProbeOut { float4 position [[position]]; float3 col; };
struct ProbeFullOut { float4 position [[position]]; float2 uv; };

// The mesh is the card's gradient: vertex colours over two layers of small triangles, drawn back to front for real overdraw.
vertex ProbeOut probe_mesh_vs(ProbeMeshIn in [[stage_in]], constant ViewU& v [[buffer(1)]]) {
  ProbeOut o;
  o.position = project(in.position, v.camera);
  o.col = in.color;
  return o;
}

fragment float4 probe_mesh_fs(ProbeOut in [[stage_in]], constant ViewU& v [[buffer(0)]]) {
  float3 c = in.col;
  if (v.emission > 0.0) c *= gl_smoothstep(0.02, 0.3, max(c.r, max(c.g, c.b)));
  return float4(c, 1.0);
}

// The moving square. The harness recomputes this path to find the square in a dump, so keep the two in step.
vertex ProbeOut probe_square_vs(uint vid [[vertex_id]], constant ProbeU& u [[buffer(0)]]) {
  const float2 corners[6] = { float2(-1, -1), float2(1, -1), float2(1, 1), float2(-1, -1), float2(1, 1), float2(-1, 1) };
  float2 centre = float2(cos(u.time * 0.9) * 0.72, sin(u.time * 1.3) * 0.62);
  float2 extent = float2(0.11 * u.size.y / u.size.x, 0.11);
  ProbeOut o;
  o.position = float4(centre + corners[vid] * extent, 0.05, 1.0);
  o.col = float3(0.2, 1.0, 0.85);
  return o;
}

fragment float4 probe_solid_fs(ProbeOut in [[stage_in]]) { return float4(in.col, 1.0); }

// A full-screen triangle; uv keeps the GL convention (y up), so textures are read at (uv.x, 1 - uv.y).
vertex ProbeFullOut probe_fullscreen_vs(uint vid [[vertex_id]]) {
  float2 uv = float2(float((vid << 1) & 2), float(vid & 2));
  ProbeFullOut o;
  o.position = float4(uv * 2.0 - 1.0, 0.0, 1.0);
  o.uv = uv;
  return o;
}

// The grid, and a border on the outermost pixels: if the compositor crops or scales the layer, the border shows it.
fragment float4 probe_card_fs(ProbeFullOut in [[stage_in]], constant ProbeU& u [[buffer(0)]]) {
  float2 p = in.position.xy;
  float cell = u.size.y / 12.0;
  float line = (gl_mod(p.x, cell) < 2.0 || gl_mod(p.y, cell) < 2.0) ? 0.1 : 0.0;
  float edge = min(min(p.x, u.size.x - p.x), min(p.y, u.size.y - p.y));
  float3 c = float3(0.25, 0.75, 1.0) * line + float3(1.0, 0.2, 0.6) * (edge < 6.0 ? 1.0 : 0.0);
  return float4(c, 1.0);
}

constant uint PROBE_DIGITS[10] = { 0x3f, 0x06, 0x5b, 0x4f, 0x66, 0x6d, 0x7d, 0x07, 0x7f, 0x6f };

// Eight seven-segment digits in the middle of the drawable: drawn by Metal, so reading them on screen proves Metal pixels.
fragment float4 probe_digits_fs(ProbeFullOut in [[stage_in]], constant ProbeU& u [[buffer(0)]]) {
  float unit = min(u.size.x * 0.66 / 9.75, u.size.y * 0.26 / 2.0);
  float2 q = (in.position.xy - (u.size * 0.5 - float2(4.875, 1.0) * unit)) / unit;
  if (q.x < -0.25 || q.x > 10.0 || q.y < -0.25 || q.y > 2.25) discard_fragment();
  float4 plate = float4(0.0, 0.0, 0.0, 0.55);
  int slot = int(floor(q.x / 1.25));
  float x = q.x - float(slot) * 1.25;
  if (slot < 0 || slot > 7 || x > 1.0) return plate;
  uint div = 1;
  for (int i = 0; i < 7 - slot; i++) div *= 10;
  uint on = PROBE_DIGITS[(u.counter / div) % 10];
  float y = q.y;
  bool upper = y < 1.0;
  bool lit = ((on & 0x01) && y < 0.18)                                       // top
          || ((on & 0x02) && x > 0.82 && upper)                              // upper right
          || ((on & 0x04) && x > 0.82 && !upper)                             // lower right
          || ((on & 0x08) && y > 1.82)                                       // bottom
          || ((on & 0x10) && x < 0.18 && !upper)                             // lower left
          || ((on & 0x20) && x < 0.18 && upper)                              // upper left
          || ((on & 0x40) && abs(y - 1.0) < 0.09);                           // middle
  return (lit && y >= 0.0 && y <= 2.0) ? float4(1.0, 0.86, 0.35, 1.0) : plate;
}

fragment float4 probe_blur_fs(ProbeFullOut in [[stage_in]], texture2d<float> art [[texture(0)]], sampler s [[sampler(0)]],
                              constant float2& dir [[buffer(0)]]) {
  float2 uv = float2(in.uv.x, 1.0 - in.uv.y);
  float3 c = art.sample(s, uv).rgb * 0.227027;
  c += (art.sample(s, uv + dir * 1.384615).rgb + art.sample(s, uv - dir * 1.384615).rgb) * 0.316216;
  c += (art.sample(s, uv + dir * 3.230769).rgb + art.sample(s, uv - dir * 3.230769).rgb) * 0.070270;
  return float4(c, 1.0);
}

fragment float4 probe_combine_fs(ProbeFullOut in [[stage_in]], texture2d<float> art [[texture(0)]], sampler s [[sampler(0)]]) {
  float dither = (fract(sin(dot(in.position.xy, float2(12.9898, 78.233))) * 43758.5453) - 0.5) / 255.0;
  return float4(max(float3(0.0), art.sample(s, float2(in.uv.x, 1.0 - in.uv.y)).rgb * 0.9 + dither), 1.0);
}
