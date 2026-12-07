// A recording WebGL2 stub and a loader that runs the page's ES modules in a Node vm context (METAL-PORT.md, sections
// 2.2 and 3.10). bake.mjs uses it to run the real main.js and keep the buffers it hands to the GPU; the parity tests of
// later slices load their JS modules the same way, with their own globals.
//
//   import {ensureVmModules, createPage} from './stub-webgl.mjs';
//   ensureVmModules(import.meta.url);                       // re-runs this script with --experimental-vm-modules if needed
//   const page = createPage({assets: 'viz/assets/gl'});    // a context with document, fetch (files), Image, matchMedia...
//   const {createGPUCity} = await page.import('main.js');
//   const api = await createGPUCity(page.canvas, {auto: false, controls: false});
//   page.gl.buffers                                         // every ARRAY_BUFFER in creation order, with data and format
import fs from 'node:fs';
import path from 'node:path';
import vm from 'node:vm';
import {spawnSync} from 'node:child_process';
import {fileURLToPath, pathToFileURL} from 'node:url';

/// vm.SourceTextModule needs --experimental-vm-modules. Without it, re-run the calling script with the flag and exit
/// with its status, so `node bake.mjs` works as written.
export function ensureVmModules() {
  if (typeof vm.SourceTextModule === 'function') return;
  const r = spawnSync(process.execPath, ['--experimental-vm-modules', '--no-warnings', ...process.execArgv, ...process.argv.slice(1)],
    {stdio: 'inherit'});
  process.exit(r.status ?? 1);
}

// ---- WebGL2 --------------------------------------------------------------------------------------------------------
// The constants main.js and its modules compare or pass on. Unknown upper-case names get a stable unique number.
const GL = {
  ARRAY_BUFFER: 0x8892, ELEMENT_ARRAY_BUFFER: 0x8893, STATIC_DRAW: 0x88e4, DYNAMIC_DRAW: 0x88e8, STREAM_DRAW: 0x88e0,
  FLOAT: 0x1406, UNSIGNED_BYTE: 0x1401, TRIANGLES: 0x0004, VERTEX_SHADER: 0x8b31, FRAGMENT_SHADER: 0x8b30,
  COMPILE_STATUS: 0x8b81, LINK_STATUS: 0x8b82, TEXTURE_2D: 0x0de1, RGBA: 0x1908, RGB: 0x1907, RGBA8: 0x8058,
  FRAMEBUFFER: 0x8d40, FRAMEBUFFER_COMPLETE: 0x8cd5, RENDERBUFFER: 0x8d41, DEPTH_COMPONENT16: 0x81a5,
  COLOR_ATTACHMENT0: 0x8ce0, DEPTH_ATTACHMENT: 0x8d00, SAMPLES: 0x80a9, RENDERER: 0x1f01,
};

/** @typedef {{loc:number,size:number,type:number,stride:number,offset:number,divisor:number}} Attrib */
/** @typedef {{id:number,data:Uint8Array,usage:number,attribs:Attrib[],subData:number}} RecordedBuffer */

/// Records what matters for baking: every buffer's bytes and the attribute pointers that read it; shader sources;
/// draw calls (for the frame count). Everything else is accepted and ignored.
export function createRecordingGL() {
  let nextId = 1, arrayBuffer = null, vao = null;
  const rec = {buffers: [], shaders: [], draws: [], textures: 0};
  const handle = kind => ({kind, id: nextId++});
  const methods = {
    createBuffer() { const b = {...handle('buffer'), data: new Uint8Array(0), usage: 0, attribs: [], subData: 0}; rec.buffers.push(b); return b; },
    bindBuffer(target, b) { if (target === GL.ARRAY_BUFFER) arrayBuffer = b; },
    bufferData(target, data, usage) {
      if (target !== GL.ARRAY_BUFFER || !arrayBuffer) return;
      arrayBuffer.data = typeof data === 'number' ? new Uint8Array(data)
        : new Uint8Array(data.buffer, data.byteOffset, data.byteLength).slice();
      arrayBuffer.usage = usage;
    },
    bufferSubData(target, offset, data) {
      if (target !== GL.ARRAY_BUFFER || !arrayBuffer) return;
      const src = new Uint8Array(data.buffer, data.byteOffset, data.byteLength);
      if (offset + src.length > arrayBuffer.data.length) throw Error(`stub-webgl: bufferSubData past the end of buffer ${arrayBuffer.id}`);
      arrayBuffer.data.set(src, offset); arrayBuffer.subData++;
    },
    createVertexArray() { return {...handle('vao'), attribs: new Map()}; },
    bindVertexArray(v) { vao = v; },
    vertexAttribPointer(loc, size, type, normalized, stride, offset) {
      if (!arrayBuffer) throw Error('stub-webgl: vertexAttribPointer without an ARRAY_BUFFER');
      const a = {loc, size, type, stride, offset, divisor: 0};
      arrayBuffer.attribs.push(a);
      if (vao) vao.attribs.set(loc, a);
    },
    vertexAttribDivisor(loc, divisor) { const a = vao?.attribs.get(loc); if (a) a.divisor = divisor; },
    shaderSource(s, source) { rec.shaders.push(source); },
    createShader: () => handle('shader'), createProgram: () => handle('program'), createTexture() { rec.textures++; return handle('texture'); },
    createFramebuffer: () => handle('framebuffer'), createRenderbuffer: () => handle('renderbuffer'),
    getUniformLocation: (p, name) => ({kind: 'uniform', name}),
    getShaderParameter: () => true, getProgramParameter: () => true, getShaderInfoLog: () => '', getProgramInfoLog: () => '',
    checkFramebufferStatus: () => GL.FRAMEBUFFER_COMPLETE,
    getParameter: p => p === GL.SAMPLES ? 4 : p === GL.RENDERER ? 'stub-webgl' : 0,
    getExtension: () => null, isContextLost: () => false,
    drawArrays(mode, first, count) { rec.draws.push({count, instances: 1}); },
    drawArraysInstanced(mode, first, count, instances) { rec.draws.push({count, instances}); },
  };
  const named = new Map();
  const gl = new Proxy({}, {
    get(_, prop) {
      if (prop === 'record') return rec;
      if (prop === 'buffers') return rec.buffers;
      if (typeof prop !== 'string') return undefined;
      if (prop in GL) return GL[prop];
      if (prop in methods) return methods[prop];
      if (/^[A-Z0-9_]+$/.test(prop)) { if (!named.has(prop)) named.set(prop, 0x10000 + named.size); return named.get(prop); }
      if (prop === 'canvas' || prop === 'drawingBufferWidth' || prop === 'drawingBufferHeight') return undefined;
      return () => undefined;
    },
  });
  return gl;
}

/// The format signature of a recorded buffer: "loc:size@offset[:divisor]/stride", attributes in pointer order.
/// bake.mjs and the bake check pick buffers by this signature and their order of creation.
export function signature(b) {
  if (!b.attribs.length) return '';
  const stride = b.attribs[0].stride;
  return b.attribs.map(a => `${a.loc}:${a.size}@${a.offset}${a.divisor ? ':d' + a.divisor : ''}`).join(',') + '/' + stride;
}

// ---- the page ------------------------------------------------------------------------------------------------------
function pngSize(file) {
  const b = fs.readFileSync(file);
  if (b.toString('latin1', 1, 4) !== 'PNG') throw Error(`stub-webgl: ${file} is not a PNG`);
  return {width: b.readUInt32BE(16), height: b.readUInt32BE(20)};
}

/// A vm context that looks enough like the browser page for main.js: files are served from disk, the clock is a plain
/// number the caller owns, reduced motion is off unless asked.
export function createPage({width = 1728, height = 1117, dpr = 2, reducedMotion = false, now = () => 0, globals = {}} = {}) {
  const gl = createRecordingGL();
  const listeners = () => ({addEventListener() {}, removeEventListener() {}});
  const element = () => ({...listeners(), style: {}, dataset: {}, classList: {add() {}, remove() {}, toggle() {}, contains: () => false},
    appendChild() {}, remove() {}, setAttribute() {}, getContext: () => null, textContent: ''});
  const canvas = {...element(), width: 0, height: 0, clientWidth: width, clientHeight: height, focus() {}, setPointerCapture() {},
    getContext: type => type === 'webgl2' ? gl : null, getBoundingClientRect: () => ({left: 0, top: 0, width, height})};
  const document = {...listeners(), querySelector: () => null, querySelectorAll: () => [], getElementById: () => null,
    createElement: () => element(), body: element(), visibilityState: 'visible', hasFocus: () => true};
  class Image {
    constructor() { this.width = 0; this.height = 0; this.naturalWidth = 0; this.naturalHeight = 0; this._src = ''; this.onload = null; }
    set src(v) {
      this._src = String(v);
      const s = pngSize(fileURLToPath(this._src));
      this.width = this.naturalWidth = s.width; this.height = this.naturalHeight = s.height;
      queueMicrotask(() => this.onload?.());
    }
    get src() { return this._src; }
    get complete() { return !!this.width; }
    decode() { return Promise.resolve(); }
  }
  const context = vm.createContext({
    console, URL, TextEncoder, TextDecoder, queueMicrotask, setTimeout, clearTimeout, setInterval, clearInterval, structuredClone,
    performance: {now}, devicePixelRatio: dpr, navigator: {userAgent: 'stub-webgl'}, location: {search: '', href: 'file:///'},
    document, Image, matchMedia: q => ({matches: reducedMotion && /reduced-motion: reduce/.test(q), media: q, ...listeners()}),
    addEventListener() {}, removeEventListener() {}, requestAnimationFrame: () => 0, cancelAnimationFrame() {},
    ...globals,
  });
  context.window = context; context.self = context; context.globalThis = context;
  const ctxJSON = vm.runInContext('JSON', context);
  // fetch reads files; JSON is parsed inside the context, so its arrays are the page's own (instanceof and prototypes hold).
  context.fetch = async url => {
    const file = fileURLToPath(String(url));
    if (!fs.existsSync(file)) return {ok: false, status: 404, json: async () => { throw Error('404 ' + url); }, text: async () => ''};
    const text = fs.readFileSync(file, 'utf8');
    return {ok: true, status: 200, json: async () => ctxJSON.parse(text), text: async () => text};
  };

  const modules = new Map();
  async function load(url) {
    if (modules.has(url)) return modules.get(url);
    const m = new vm.SourceTextModule(fs.readFileSync(fileURLToPath(url), 'utf8'), {
      identifier: url, context, initializeImportMeta(meta) { meta.url = url; },
    });
    modules.set(url, m);
    return m;
  }
  const linker = async (specifier, referencing) => {
    if (!/^\.{0,2}\//.test(specifier)) throw Error(`stub-webgl: only relative imports are served (${specifier} in ${referencing.identifier})`);
    return load(new URL(specifier, referencing.identifier).href);
  };

  return {
    gl, canvas, context,
    /// Runs a classic script (vendor/earcut.js) with the context as its global.
    script(file) { vm.runInContext(fs.readFileSync(file, 'utf8'), context, {filename: file}); },
    /// Imports an ES module file and its relative imports inside the context; returns its namespace.
    async import(file) {
      const m = await load(pathToFileURL(path.resolve(file)).href);
      if (m.status === 'unlinked') await m.link(linker);
      if (m.status === 'linked') await m.evaluate();
      if (m.status === 'errored') throw m.error;
      return m.namespace;
    },
  };
}

/// Loads the city exactly as live.js does (`createGPUCity(canvas, {auto:false, controls:false})`), from `assets` (the
/// viz/assets/gl directory). Returns the page, main.js's api and the build time in ms.
export async function loadCity(assets, options = {}) {
  const page = createPage(options);
  page.script(path.join(assets, 'vendor/earcut.js'));
  const t0 = performance.now();
  const {createGPUCity} = await page.import(path.join(assets, 'main.js'));
  const api = await createGPUCity(page.canvas, {auto: false, controls: false});
  return {page, api, buildMs: performance.now() - t0};
}
