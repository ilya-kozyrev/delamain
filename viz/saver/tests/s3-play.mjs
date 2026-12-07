// Plays an S3 painter scenario (tests/s3-scenario.json, or a random one from s3-painter-parity.mjs) on painter.js's `g`.
// Shared by the Node parity (s3-painter-parity.mjs) and the WebGL reference page (s3-ref.html); s3-scenario.swift is
// the same interpreter for the Swift port. One entry = [method, ...arguments]; besides painter.js's own methods:
//   ["set", property, value]               a property of g; a value {"gradient": id} is a gradient made earlier
//   ["radial"|"linear", id, ...arguments]  createRadialGradient / createLinearGradient, kept under id
//   ["stop", id, t, colour]                addColorStop
//   ["drawImage"|"preload", image, ...]    image is a name of `images` (the sprite in assets/gl/art)
export function play(g, scenario, images) {
  const grads = {};
  const style = s => s && typeof s === 'object' && !Array.isArray(s) && 'gradient' in s ? grads[s.gradient] : s;
  for (const [op, ...a] of scenario.calls) {
    switch (op) {
      case 'set': g[a[0]] = style(a[1]); break;
      case 'radial': grads[a[0]] = g.createRadialGradient(...a.slice(1)); break;
      case 'linear': grads[a[0]] = g.createLinearGradient(...a.slice(1)); break;
      case 'stop': grads[a[0]].addColorStop(a[1], style(a[2])); break;
      case 'drawImage': g.drawImage(images[a[0]], ...a.slice(1)); break;
      case 'preload': g.preload(images[a[0]]); break;
      case 'uplight': g.uplight(a[0], a[1], a[2], a[3] ?? null); break;
      case 'stroke': if (a.length) g.stroke(a[0]); else g.stroke(); break;
      case 'ribbon': g.ribbon(a[0], style(a[1]), a[2], a[3], ...a.slice(4)); break;
      case 'trail': g.trail(a[0], style(a[1]), a[2]); break;
      default:
        if (typeof g[op] !== 'function') throw Error(`s3-play: unknown call ${op}`);
        g[op](...a);
    }
  }
}
