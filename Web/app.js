// 离线版车模查看器：不依赖任何 CDN，全部走相对路径
import * as THREE from './vendor/three.module.js';
import { OrbitControls } from './vendor/addons/controls/OrbitControls.js';
import { GLTFLoader } from './vendor/addons/loaders/GLTFLoader.js';
import { DRACOLoader } from './vendor/addons/loaders/DRACOLoader.js';
import { MeshoptDecoder } from './vendor/addons/libs/meshopt_decoder.module.js';

const qs = new URLSearchParams(location.search);
const MODEL_URL = qs.get('model') || './models/model.glb';
const META_URL = qs.get('meta') || './meta.json';

const post = (payload) => {
  try { window.webkit?.messageHandlers?.carViewer?.postMessage(payload); } catch (_) {}
};
const fail = (msg) => { post({ event: 'error', message: String(msg) }); console.error(msg); };

// ---------- 渲染基础 ----------
const canvasHost = document.getElementById('app');
const renderer = new THREE.WebGLRenderer({ antialias: true, alpha: false, powerPreference: 'high-performance' });
renderer.setPixelRatio(Math.min(devicePixelRatio, 2));
renderer.setSize(innerWidth, innerHeight);
renderer.toneMapping = THREE.ACESFilmicToneMapping;
renderer.toneMappingExposure = 1.0;
renderer.outputColorSpace = THREE.SRGBColorSpace;
canvasHost.appendChild(renderer.domElement);

const scene = new THREE.Scene();
scene.background = new THREE.Color(0x0d1016);
const camera = new THREE.PerspectiveCamera(30, innerWidth / innerHeight, 0.1, 8000);
camera.position.set(900, 700, 1500);

const controls = new OrbitControls(camera, renderer.domElement);
controls.enableDamping = true;
controls.dampingFactor = 0.08;
controls.maxPolarAngle = Math.PI * 0.52;
controls.autoRotateSpeed = 1.2;

scene.add(new THREE.HemisphereLight(0xdfeaff, 0x14161c, 1.1));
const key = new THREE.DirectionalLight(0xffffff, 2.2); key.position.set(800, 1400, 900); scene.add(key);
const fill = new THREE.DirectionalLight(0x9fc8ff, 1.1); fill.position.set(-1200, 700, -900); scene.add(fill);
const rim = new THREE.DirectionalLight(0xffe6c2, 1.0); rim.position.set(0, 500, -1400); scene.add(rim);

const ground = new THREE.Mesh(new THREE.CircleGeometry(3000, 64),
  new THREE.MeshStandardMaterial({ color: 0x14181f, roughness: 0.9, metalness: 0.05 }));
ground.rotation.x = -Math.PI / 2; ground.position.y = -2; scene.add(ground);

// ---------- 加载 ----------
const draco = new DRACOLoader();
draco.setDecoderPath('./vendor/draco/');
const loader = new GLTFLoader();
loader.setDRACOLoader(draco);
loader.setMeshoptDecoder(MeshoptDecoder);

let root = null, mixer = null;
const actions = new Map();
const clock = new THREE.Clock();
const state = { door: false, trunk: false, window: false, wheel: false, light: false, rotate: false, wire: false };
let paintTargets = [];
let paints = [];
let isReady = false;

const GROUPS = {
  door: { open: ['open_lf_door', 'open_lr_door', 'open_rf_door', 'open_rr_door'], close: ['off_lf_door', 'off_lr_door', 'off_rf_door', 'off_rr_door'] },
  trunk: { open: ['trunk_open'], close: ['trunk_off'] },
  window: { open: ['open_window'], close: ['off_window'] },
};

loader.load(MODEL_URL, (gltf) => {
  root = gltf.scene;
  scene.add(root);

  const box = new THREE.Box3().setFromObject(root);
  const size = box.getSize(new THREE.Vector3());
  const center = box.getCenter(new THREE.Vector3());
  root.position.sub(center);
  root.position.y += size.y / 2;
  const r = Math.max(size.x, size.z);
  controls.target.set(0, size.y * 0.4, 0);
  camera.position.set(r * 0.85, size.y * 0.75, r * 1.0);
  camera.far = r * 12; camera.updateProjectionMatrix();
  controls.update();

  // 默认藏：配置里 visible:false 的高低配备件 + 开灯副本
  root.traverse((o) => {
    const u = o.userData || {};
    if (u.cfgVisible === false) o.visible = false;
    if (u.onLight) o.visible = false;
  });
  collectTargets(root);

  // 动画
  if (gltf.animations.length) {
    mixer = new THREE.AnimationMixer(root);
    gltf.animations.forEach((clip) => {
      const a = mixer.clipAction(clip);
      a.setLoop(THREE.LoopOnce, 1);
      a.clampWhenFinished = true;
      a.play(); a.paused = true; a.time = 0;
      actions.set(clip.name, a);
    });
  }

  // 车漆
  fetch(META_URL).then((r) => r.json()).then((meta) => {
    paints = meta.paints || [];
    post({ event: 'ready', paints: paints.map((p) => p.name), animations: [...actions.keys()] });
    isReady = true;
  }).catch(() => { post({ event: 'ready', paints: [], animations: [...actions.keys()] }); isReady = true; });

  document.body.classList.add('loaded');
}, undefined, (e) => fail('模型加载失败: ' + (e?.message || e)));

// ---------- 交互实现 ----------
let onNodes = [], offNodes = [], coverNodes = [];
function collectTargets(sceneRoot) {
  onNodes = []; offNodes = []; coverNodes = []; paintTargets = [];
  sceneRoot.traverse((o) => {
    const u = o.userData || {};
    if (u.onLight) onNodes.push(o);
    if (u.offLight) offNodes.push(o);
    if (u.coverGlass) coverNodes.push(o);
    if (o.isMesh && o.material) {
      [].concat(o.material).forEach((m) => {
        if (m && (m.name === 'cheqi' || m.name === 'M_Ext_Paint' || m.name === 'Car_Paint') && !paintTargets.includes(m)) {
          paintTargets.push(m);
        }
      });
    }
  });
}

function setLight(on) {
  state.light = on;
  onNodes.forEach((o) => { o.visible = on; });
  offNodes.forEach((o) => { o.visible = !on && o.userData.cfgVisible !== false; });
  coverNodes.forEach((o) => { o.visible = !on; });
}

function playOnce(name, forward) {
  const a = actions.get(name);
  if (!a) return;
  const dur = a.getClip().duration;
  a.stop(); a.enabled = true; a.paused = false;
  a.timeScale = forward ? 1 : -1;
  a.time = forward ? 0 : dur;
  a.play();
}

function setGroup(group, on) {
  if (group === 'wheel') {
    const a = actions.get('lungu_zhuan');
    if (a) {
      a.setLoop(on ? THREE.LoopRepeat : THREE.LoopOnce, on ? Infinity : 1);
      a.clampWhenFinished = false;
      a.paused = !on;
      if (on) a.play();
    }
    state.wheel = on;
    return;
  }
  const g = GROUPS[group];
  if (!g) return;
  state[group] = on;
  if (on) g.open.forEach((n) => playOnce(n, true));
  else {
    g.close.forEach((n) => playOnce(n, true));
    g.open.forEach((n) => { const a = actions.get(n); if (a) { const t = a.time; a.stop(); a.time = t; } });
  }
}

function setPaint(index) {
  const p = paints[index];
  if (!p) return false;
  paintTargets.forEach((m) => {
    m.color.set(p.albedoColor || '#ffffff');
    if (typeof p.metallic === 'number') m.metalness = p.metallic;
    if (typeof p.roughness === 'number') m.roughness = p.roughness;
    if (typeof p.clearCoat === 'number' && m.clearcoat !== undefined) m.clearcoat = p.clearCoat;
    m.needsUpdate = true;
  });
  return true;
}

function resetCamera() {
  if (!root) return;
  const box = new THREE.Box3().setFromObject(root);
  const size = box.getSize(new THREE.Vector3());
  const r = Math.max(size.x, size.z);
  camera.position.set(r * 0.85, size.y * 0.75, r * 1.0);
  controls.target.set(0, size.y * 0.4, 0);
  controls.update();
}

// ---------- 给原生调用的 API ----------
window.api = {
  isReady: () => isReady,
  listPaints: () => paints.map((p, i) => ({ index: i, name: p.name, color: p.albedoColor })),
  listAnimations: () => [...actions.keys()],
  setPaint,
  setLight: (on) => { setLight(!!on); return true; },
  toggleLight: () => { setLight(!state.light); return state.light; },
  setDoor: (on) => { setGroup('door', !!on); return true; },
  setTrunk: (on) => { setGroup('trunk', !!on); return true; },
  setWindow: (on) => { setGroup('window', !!on); return true; },
  setWheel: (on) => { setGroup('wheel', !!on); return true; },
  setAutoRotate: (on) => { controls.autoRotate = !!on; return true; },
  setWireframe: (on) => {
    scene.traverse((o) => { if (o.isMesh && o.material) [].concat(o.material).forEach((m) => (m.wireframe = !!on)); });
    return true;
  },
  resetCamera,
  getState: () => ({ ...state, ready: isReady }),
};

// ---------- 循环 ----------
addEventListener('resize', () => {
  camera.aspect = innerWidth / innerHeight;
  camera.updateProjectionMatrix();
  renderer.setSize(innerWidth, innerHeight);
});
renderer.setAnimationLoop(() => {
  const dt = clock.getDelta();
  if (mixer) mixer.update(dt);
  controls.update();
  renderer.render(scene, camera);
});

// 原生可发消息进来：{"cmd":"setPaint","index":1}
window.nativeCall = (json) => {
  try {
    const m = typeof json === 'string' ? JSON.parse(json) : json;
    const fn = window.api[m.cmd];
    if (typeof fn === 'function') return fn(m.value ?? m.on ?? m.index);
    return false;
  } catch (e) { return false; }
};