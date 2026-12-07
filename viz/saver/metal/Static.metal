// The static city (S2): main.js programs 1-8, 10-12 line for line (METAL-PORT.md, sections 1.3, 1.4, 3.4).
// PORTED_FROM viz/assets/gl/main.js viz/assets/gl/hologram.js GLSL sha256:f7094d245c2212da68e0c8688e1dcedac43a8a0e7c7852bce89ed4bc12a1b7f8
//   (tests/s2-bake-check.mjs hashes the GLSL template literals of both files and warns when they move past this line)
//   The hash covers main.js `workHalo` (the halo of working-district windows, drawn only while a district works), ported
//   by slice S7 below as work_halo_vs/fs. Every program the static city draws is unchanged since 4aa6d64.
// Compiled as its own library with Common.metal in front. Buffer 1 of every vertex function and buffer 0 of every
// fragment function is ViewU.

struct SolidIn { float3 position [[attribute(0)]]; float3 color [[attribute(1)]]; };
struct StaticOut { float4 position [[position]]; float3 col; float2 world; };
struct CityLift { ushort building; ushort pad; float base; };

// main.js fs: the sky fade at the source frame's edges (terrain only), the vignette, the glow pass keeps only light.
inline float3 sky_of(float2 w) {
  float2 d = (w - float2(900.0, 300.0)) / float2(830.0, 400.0);
  float haze = exp(-dot(d, d));
  return (float3(6.0, 6.0, 16.0) + haze * float3(16.0, 6.0, 30.0)) / 255.0;
}

inline float3 solid_colour(float3 col, float2 world, constant ViewU& v) {
  float3 c = col;
  float a = world.x / 0.75 - 1156.61286238, b = 2.0 * ((world.y + 40.0) / 0.75 - 651.59560046);
  float2 grid = float2(a + b, b - a) * 0.5;
  float2 src = float2(1000.0, 562.5) + float2x2(float2(0.795191, 0.606359), float2(-0.606359, 0.795191)) * grid;
  float edge = gl_smoothstep(0.0, 70.0, min(min(src.x, 2000.0 - src.x), min(src.y, 1125.0 - src.y)));
  c = mix(sky_of(world), c, mix(1.0, edge, v.terrainFade));
  float vig = clamp(1.06 - pow(length((world - float2(900.0, 350.0)) / float2(1188.0, 594.0)), 3.0) * 0.6, 0.3, 1.0);
  c *= vig;
  if (v.emission > 0.0) c *= gl_smoothstep(0.15, 0.55, max(c.r, max(c.g, c.b)));
  return c;
}

vertex StaticOut solid_vs(SolidIn in [[stage_in]], constant ViewU& v [[buffer(1)]]) {
  StaticOut o;
  o.position = project(in.position, v.camera);
  o.col = in.color;
  o.world = in.position.xy;
  return o;
}

// growth.point as a linear lift (section 3.6): lift[building] is the coefficient, base the vertex's height above ground.
vertex StaticOut city_vs(SolidIn in [[stage_in]], uint vid [[vertex_id]], constant ViewU& v [[buffer(1)]],
                         const device CityLift* lifts [[buffer(2)]], const device float* lift [[buffer(3)]]) {
  float3 p = in.position;
  CityLift L = lifts[vid];
  if (L.building != 0xFFFF) p.y -= L.base * lift[L.building];
  StaticOut o;
  o.position = project(p, v.camera);
  o.col = in.color;
  o.world = p.xy;
  return o;
}

fragment float4 solid_fs(StaticOut in [[stage_in]], constant ViewU& v [[buffer(0)]]) {
  return float4(solid_colour(in.col, in.world, v), 1.0);
}

// ---- roads: the light ribbons, brightened by traffic ---------------------------------------------------------------
struct RoadIn { float3 position [[attribute(0)]]; float3 color [[attribute(1)]]; float roadId [[attribute(2)]]; float2 centre [[attribute(3)]]; };

vertex StaticOut road_vs(RoadIn in [[stage_in]], constant ViewU& v [[buffer(1)]], const device float* traffic [[buffer(2)]]) {
  float k = clamp(traffic[int(in.roadId)], 0.0, 1.0);
  StaticOut o;
  o.position = project(in.position, v.camera);
  o.col = in.color * (0.65 + 0.2 * k);
  o.world = in.position.xy;
  return o;
}

// ---- windows: instanced quads, per-instance state ------------------------------------------------------------------
struct WinInst { packed_float3 origin; packed_float4 axes; };             // 28 B
struct WinLift { ushort building; ushort pad; float b0, b1, b3; };        // 16 B

vertex StaticOut win_vs(uint vid [[vertex_id]], uint iid [[instance_id]], const device float2* quad [[buffer(0)]],
                        constant ViewU& v [[buffer(1)]], const device WinInst* inst [[buffer(2)]],
                        const device float4* state [[buffer(3)]], const device packed_float3* timing [[buffer(4)]],
                        const device WinLift* wl [[buffer(5)]], const device float* lift [[buffer(6)]]) {
  float2 uv = quad[vid];
  WinInst w = inst[iid];
  WinLift L = wl[iid];
  float k = L.building == 0xFFFF ? 0.0 : lift[L.building];
  float3 origin = float3(w.origin);
  float4 axes = float4(w.axes);
  float2 o = origin.xy - float2(0.0, L.b0 * k);
  float2 ax = axes.xy - float2(0.0, (L.b1 - L.b0) * k);
  float2 ay = axes.zw - float2(0.0, (L.b3 - L.b0) * k);
  float2 p = o + uv.x * ax + uv.y * ay;
  float4 s = state[iid];
  float3 t = float3(timing[iid]);
  float life = s.a;
  // sparse, short, hard centre blinks
  if (life < 0.0) { float tick = gl_mod(v.time + t.x, 13.0); life = step(tick, 0.16) * t.y; }
  if (v.impulse >= 0.0 && t.z < 0.5) { float age = v.time - v.impulse - t.x * 0.025; life = max(life, step(0.0, age) * step(age, 0.42)); }
  StaticOut out;
  out.col = s.rgb * max(0.0, life);
  out.world = p;
  out.position = project(float3(p, origin.z), v.camera);
  if (life <= 0.0) out.position = float4(3.0, 3.0, 3.0, 1.0);
  return out;
}

fragment float4 win_fs(StaticOut in [[stage_in]], constant ViewU& v [[buffer(0)]]) {
  return float4(solid_colour(in.col, in.world, v) * (v.emission > 0.0 ? 0.06 : 1.0), 1.0);
}

// ---- workHalo (main.js, slice S7): each lit window of a working district carries its own soft halo, at its wall's depth --
struct HaloOut { float4 position [[position]]; float3 col; float2 q; };

vertex HaloOut work_halo_vs(uint vid [[vertex_id]], uint iid [[instance_id]], const device float2* quad [[buffer(0)]],
                            constant ViewU& v [[buffer(1)]], const device WinInst* inst [[buffer(2)]], const device float4* state [[buffer(3)]]) {
  const float size = 5.0;
  float2 uv = quad[vid];
  WinInst w = inst[iid];
  float3 origin = float3(w.origin);
  float4 axes = float4(w.axes);
  float4 s = state[iid];
  float2 p = origin.xy + 0.5 * (axes.xy + axes.zw) + (uv.x - 0.5) * size * axes.xy + (uv.y - 0.5) * size * axes.zw;
  HaloOut o;
  o.q = uv - 0.5;
  o.col = s.rgb * max(0.0, s.a);
  o.position = project(float3(p, origin.z), v.camera);
  if (s.a <= 0.0) o.position = float4(3.0, 3.0, 3.0, 1.0);
  return o;
}

fragment float4 work_halo_fs(HaloOut in [[stage_in]]) {
  float r = dot(in.q, in.q) * 4.0;
  return float4(in.col * 0.2 * exp(-r * 5.0) * gl_smoothstep(1.0, 0.5, r), 1.0);
}

// ---- ads: textured quads; the frame clock picks the texture ------------------------------------------------------------
struct TexIn { float3 position [[attribute(0)]]; float2 texcoord [[attribute(1)]]; };
struct TexOut { float4 position [[position]]; float2 uv; };

vertex TexOut ad_vs(TexIn in [[stage_in]], constant ViewU& v [[buffer(1)]]) {
  TexOut o;
  o.position = project(in.position, v.camera);
  o.uv = in.texcoord;
  return o;
}

fragment float4 ad_fs(TexOut in [[stage_in]], texture2d<float> art [[texture(0)]], sampler s [[sampler(0)]]) {
  return art.sample(s, in.uv);
}

// ---- reflections in the water ------------------------------------------------------------------------------------------
struct ReflIn { float3 position [[attribute(0)]]; float2 local [[attribute(1)]]; float3 color [[attribute(2)]]; float2 detail [[attribute(3)]]; };
struct ReflOut { float4 position [[position]]; float2 uv; float3 col; float2 source [[flat]]; };

vertex ReflOut reflect_vs(ReflIn in [[stage_in]], constant ViewU& v [[buffer(1)]]) {
  ReflOut o;
  o.position = project(in.position, v.camera);
  o.uv = in.local;
  o.col = in.color;
  o.source = in.detail;
  return o;
}

fragment float4 reflect_fs(ReflOut in [[stage_in]], constant ViewU& v [[buffer(0)]]) {
  float2 uv = in.uv;
  float time = v.time, phase = in.source.x, shore = in.source.y;
  float sway = 0.065 * sin(uv.y * 23.0 + time * 0.47 + phase) + 0.035 * sin(uv.y * 47.0 - time * 0.31 + phase * 1.7);
  float offset = uv.x + sway;
  float wave = sin(uv.y * 151.0 + 0.8 * sin(uv.y * 37.0 + phase) + time * 0.72 + phase);
  float glint = pow(0.5 + 0.5 * wave, 10.0) * (0.65 + 0.35 * sin(uv.y * 19.0 - time * 0.43 + phase));
  float body = 0.50 + 0.045 * sin(uv.y * 43.0 - time * 0.38 + phase);
  float bank = (uv.y - 0.42) * 3.5;
  float tail = mix(pow(1.0 - uv.y, 1.45), exp(-bank * bank) * gl_smoothstep(0.0, 0.18, uv.y), shore);
  float a = exp(-offset * offset * 4.0) * tail * (body + mix(0.18, 0.28, shore) * glint);
  return float4(in.col * a * 0.78, 1.0);
}

// ---- the glow-only fog around the ads ----------------------------------------------------------------------------------
struct FogIn { float3 position [[attribute(0)]]; float2 local [[attribute(1)]]; float3 color [[attribute(2)]]; };
struct FogOut { float4 position [[position]]; float2 uv; float3 col; };

vertex FogOut fog_vs(FogIn in [[stage_in]], constant ViewU& v [[buffer(1)]]) {
  FogOut o;
  o.position = project(in.position, v.camera);
  o.uv = in.local;
  o.col = in.color;
  return o;
}

fragment float4 fog_fs(FogOut in [[stage_in]]) {
  float r = dot(in.uv, in.uv);
  float a = exp(-r * 5.0) * gl_smoothstep(1.0, 0.6, r);
  return float4(in.col * a * 0.15, 1.0);
}

// ---- the plaza hologram (hologram.js) -----------------------------------------------------------------------------------
struct HoloU { float2 center; };

vertex TexOut holo_vs(uint vid [[vertex_id]], constant ViewU& v [[buffer(1)]], constant HoloU& h [[buffer(2)]]) {
  const float2 corners[6] = { float2(-1, -1), float2(1, -1), float2(-1, 1), float2(-1, 1), float2(1, -1), float2(1, 1) };
  float2 corner = corners[vid];
  TexOut o;
  o.uv = corner * 0.5 + 0.5;
  o.position = project(float3(h.center + corner * float2(57.0, 57.0), -0.9), v.camera);
  return o;
}

fragment float4 holo_fs(TexOut in [[stage_in]], constant ViewU& v [[buffer(0)]], texture2d<float> art [[texture(0)]], sampler s [[sampler(0)]]) {
  float3 c = art.sample(s, in.uv).rgb;
  float light = max(c.r, max(c.g, c.b));
  float alpha = gl_smoothstep(0.035, 0.42, light) * 0.64;
  float scan = 0.88 + 0.12 * sin(in.uv.y * 420.0 - v.time * 0.65);
  return float4(c * scan * (v.emission > 0.0 ? 0.55 : 1.0), alpha);
}

// ---- full-screen passes: uv keeps the GL convention (y up); render targets are read at (uv.x, 1 - uv.y) --------------
struct FullOut { float4 position [[position]]; float2 uv; };

vertex FullOut full_vs(uint vid [[vertex_id]]) {
  float2 p = float2(float((vid << 1) & 2), float(vid & 2));
  FullOut o;
  o.uv = p;
  o.position = float4(p * 2.0 - 1.0, 0.0, 1.0);
  return o;
}

fragment float4 ground_fs(FullOut in [[stage_in]], constant ViewU& v [[buffer(0)]]) {
  float2 p = v.camera.xy + float2(in.uv.x, 1.0 - in.uv.y) / v.camera.zw;
  return float4(sky_of(p), 1.0);
}

fragment float4 blur_fs(FullOut in [[stage_in]], texture2d<float> art [[texture(0)]], sampler s [[sampler(0)]],
                        constant float2& direction [[buffer(1)]]) {
  float2 uv = float2(in.uv.x, 1.0 - in.uv.y), dir = float2(direction.x, -direction.y);
  float3 c = art.sample(s, uv).rgb * 0.227027;
  c += (art.sample(s, uv + dir * 1.384615).rgb + art.sample(s, uv - dir * 1.384615).rgb) * 0.316216;
  c += (art.sample(s, uv + dir * 3.230769).rgb + art.sample(s, uv - dir * 3.230769).rgb) * 0.070270;
  return float4(c, 1.0);
}

// `fragHeight` turns Metal's top-left [[position]] into GL's bottom-left gl_FragCoord, so the dither is the browser's.
fragment float4 combine_fs(FullOut in [[stage_in]], texture2d<float> art [[texture(0)]], sampler s [[sampler(0)]],
                           constant float& fragHeight [[buffer(1)]]) {
  float2 frag = float2(in.position.x, fragHeight - in.position.y);
  float d = (fract(sin(dot(frag, float2(12.9898, 78.233))) * 43758.5453) - 0.5) / 255.0;
  return float4(max(float3(0.0), art.sample(s, float2(in.uv.x, 1.0 - in.uv.y)).rgb * 0.9 + d), 1.0);
}
