// 全效果控制器：官网页面上能点的东西，这里都有同名 API
// 数据来源：model.config.json 的 ModelSwitching / CarColors + glTF 动画
import * as THREE from './vendor/three.module.js';
import { OrbitControls } from './vendor/addons/controls/OrbitControls.js';
import { GLTFLoader } from './vendor/addons/loaders/GLTFLoader.js';
import { DRACOLoader } from './vendor/addons/loaders/DRACOLoader.js';
import { MeshoptDecoder } from './vendor/addons/libs/meshopt_decoder.module.js';
import { RGBELoader } from './vendor/addons/loaders/RGBELoader.js';
import { Reflector } from './vendor/addons/objects/Reflector.js';

const qs = new URLSearchParams(location.search);
const MODEL_URL = qs.get('model') || './models/model.glb';
const META_URL = qs.get('meta') || './meta.json';

const post = (p) => { try { window.webkit?.messageHandlers?.carViewer?.postMessage(p); } catch (_) {} };

// ---------- 渲染器 ----------
const host = document.getElementById('app');
const renderer = new THREE.WebGLRenderer({
  antialias: true, precision: 'highp', alpha: true,
  powerPreference: 'high-performance', preserveDrawingBuffer: true,
});
renderer.setPixelRatio(Math.min(devicePixelRatio, 2));
renderer.setSize(innerWidth, innerHeight);
renderer.toneMapping = THREE.ACESFilmicToneMapping;
// v235：曝光 1.0 → 1.35（Lu 报整体偏暗，对齐官网明亮影棚）
renderer.toneMappingExposure = 1.35;
renderer.outputColorSpace = THREE.SRGBColorSpace;
// v236：清屏色 = 舞台中灰作安全网——低机位时环境球/地面盘
// 没盖到的像素也是舞台色，永不露黑
renderer.setClearColor(0xA9AEB3, 1);
host.appendChild(renderer.domElement);

const scene = new THREE.Scene();
scene.background = null;                       // 官网就是 null，背景由模型自带环境球给出
const camera = new THREE.PerspectiveCamera(25, innerWidth / innerHeight, 50, 500000);  // 官网 fov=25, near=50
const controls = new OrbitControls(camera, renderer.domElement);
controls.enableDamping = true;
controls.dampingFactor = 0.08;
controls.minDistance = 5;
controls.maxPolarAngle = THREE.MathUtils.degToRad(86);  // v237：对齐官网仰视上限，不再允许钻到地面附近仰拍
controls.minPolarAngle = 0;
controls.autoRotateSpeed = 1.2;

// ===== 官网光照（Fontre 引擎里写死的）=====
// renderer.toneMapping = ACESFilmic(4), toneMappingExposure = 1, physicallyCorrectLights = true
// Lights 数组：只有一盏 HemisphereLight(#ffffff / #212121, 0.8)
// 其余亮度全部来自 env.hdr 环境贴图（PMREMGenerator.fromEquirectangular）
const hemi = new THREE.HemisphereLight(0xffffff, 0x212121, 0.8);
hemi.position.set(0, 1, 0);
scene.add(hemi);

const hmrLoader = new RGBELoader();
hmrLoader.load('./textures/env.hdr', (hdr) => {
  hdr.mapping = THREE.EquirectangularReflectionMapping;
  const pmrem = new THREE.PMREMGenerator(renderer);
  pmrem.compileEquirectangularShader();
  const env = pmrem.fromEquirectangular(hdr).texture;
  scene.environment = env;               // 车漆那层清漆反射就靠它
  hdr.dispose(); pmrem.dispose();
  post({ event: 'envReady' });
}, undefined, () => post({ event: 'envError', message: 'env.hdr 未找到' }));

// ---------- 状态 ----------
const state = {
  ready: false, door: false, trunk: false, window: false, wheel: false,
  light: false, autoRotate: false, wireframe: false, paint: 0,
  groups: {},                        // ModelSwitching 各组的当前开关
  cameraPreset: 'default',
};
const actions = new Map();
const nodeIndex = new Map();         // 名称 -> Object3D（含后缀匹配）
const materialIndex = new Map();     // 名称 -> Material
const originalMaterials = new Map(); // Object3D -> 原始材质（用于复位）
let root = null, mixer = null, meta = null;
// 首页双机位（v235）：默认距离 D0（resetCamera 落定）、
// 控制层唤起态、相机补间（机位切换/松手回弹共用）
let defaultDistance = 0;
let homePanelExpanded = false;
let camTween = null;
const bbox = new THREE.Box3();
const EXCLUDE = new Set(['Rectangle10', 'plane_map_c', 'car_body_di']);   // 环境球/地面
const ENV_MATERIALS = new Set(['changjing', 'diban', 'di']);
function carBox() {
  const box = new THREE.Box3();
  const tmp = new THREE.Box3();
  const walk = (o) => {
    const mats = o.isMesh ? [].concat(o.material || []) : [];
    const nonBody = EXCLUDE.has(o.name) || o.isSprite ||
      /hotspot|sprite/i.test(o.name || '') ||
      mats.some((m) => m && (ENV_MATERIALS.has(m.name) || m.name === 'changkuangao_size'));
    // v237：居中与取景只量车身本体。尺寸线伸出车外且左右
    // 不对称，旧口径把包围盒中心带偏，正面看车偏右约 5%
    if (o.isMesh && !nonBody) {
      o.geometry.computeBoundingBox();
      tmp.copy(o.geometry.boundingBox).applyMatrix4(o.matrixWorld);
      box.union(tmp);
    }
    (o.children || []).forEach(walk);
  };
  walk(root);
  return box.isEmpty() ? new THREE.Box3().setFromObject(root) : box;
}

const clock = new THREE.Clock();
const draco = new DRACOLoader().setDecoderPath('./vendor/draco/');
const loader = new GLTFLoader();
loader.setDRACOLoader(draco);
loader.setMeshoptDecoder(MeshoptDecoder);

// ---------- 索引 ----------
function buildIndexes(sceneRoot) {
  nodeIndex.clear(); materialIndex.clear(); originalMaterials.clear();
  sceneRoot.traverse((o) => {
    const n = o.name || '';
    if (n) {
      if (!nodeIndex.has(n)) nodeIndex.set(n, o);
      // 兼容官网配置里的 "Scene_xxx_节点名" 写法
      const short = n.replace(/^Scene_[A-Za-z0-9]+_/, '');
      if (short && !nodeIndex.has(short)) nodeIndex.set(short, o);
    }
    if (o.isMesh && o.material) {
      [].concat(o.material).forEach((m) => {
        if (m && m.name && !materialIndex.has(m.name)) materialIndex.set(m.name, m);
      });
      if (!originalMaterials.has(o)) originalMaterials.set(o, o.material);
    }
  });
}

// v236：GLB 里只有黑内饰材质，neishi_brown 目标的四张
// *_white 材质（实为官网黑/棕色图集）不存在，开关静默无效。
// 用包内官方贴图现建同名材质注册进 materialIndex，开关
// 才能解析。flipY=false 对齐 glTF UV 约定（TextureLoader
// 默认 true 会上下翻转）；toneMapped=false 与官网配置一致
function registerBrownInteriorMaterials() {
  const names = ['door_map_c_white', 'seat_map_c_white',
    'zhongkong_map_c_white', 'inner_kuangjia_map_c_white'];
  const texLoader = new THREE.TextureLoader();
  names.forEach((name) => {
    if (materialIndex.has(name)) return;
    const tex = texLoader.load(`./textures/${name}.jpg`);
    tex.colorSpace = THREE.SRGBColorSpace;
    tex.flipY = false;
    tex.wrapS = tex.wrapT = THREE.RepeatWrapping;
    const mat = new THREE.MeshBasicMaterial({ map: tex });
    mat.name = name;
    mat.toneMapped = false;
    materialIndex.set(name, mat);
  });
}

// v237：微镜面展厅地面。原 diban 是烘焙的径向黑影盘，
// v236 为防低机位露黑把它放大 ×2.5 后黑团更重；现在隐藏
// diban，改用平面 Reflector 给车身/车轮一层淡淡倒影，再叠
// 径向渐隐层让倒影融进舞台地面，并保留一层紧贴车底的
// 低透明接触阴影，避免车像浮在镜面上。
function radialGradientTexture(stops) {
  const canvas = document.createElement('canvas');
  canvas.width = canvas.height = 256;
  const ctx = canvas.getContext('2d');
  const gradient = ctx.createRadialGradient(128, 128, 0, 128, 128, 128);
  stops.forEach(([offset, color]) => gradient.addColorStop(offset, color));
  ctx.fillStyle = gradient;
  ctx.fillRect(0, 0, 256, 256);
  const texture = new THREE.CanvasTexture(canvas);
  texture.colorSpace = THREE.SRGBColorSpace;
  return texture;
}

function visibleCarBox() {
  const box = new THREE.Box3();
  const tmp = new THREE.Box3();
  root.updateMatrixWorld(true);
  root.traverse((o) => {
    if (!o.isMesh || EXCLUDE.has(o.name)) return;
    let p = o;
    while (p) {
      if (!p.visible) return;
      p = p.parent;
    }
    const mats = [].concat(o.material || []);
    if (mats.some((m) => m && (ENV_MATERIALS.has(m.name) || m.name === 'changkuangao_size'))) return;
    o.geometry.computeBoundingBox();
    tmp.copy(o.geometry.boundingBox).applyMatrix4(o.matrixWorld);
    box.union(tmp);
  });
  return box.isEmpty() ? carBox() : box;
}

function createMirrorFloor() {
  if (!root || scene.getObjectByName('mirrorFloor')) return;
  const car = visibleCarBox();
  const size = car.getSize(new THREE.Vector3());
  const center = car.getCenter(new THREE.Vector3());

  // 地面高度取原 diban 盘面；找不到时退回车轮最低点。
  let floorY = car.min.y;
  root.traverse((o) => {
    if (!o.isMesh) return;
    const mats = [].concat(o.material || []);
    if (mats.some((m) => m && m.name === 'diban')) {
      floorY = new THREE.Box3().setFromObject(o).max.y;
    }
  });

  // v238（Lu：单独一块镜面格格不入）：反射盘放大到车身
  // 占地 ×4（半径 ×2），并给 Reflector 换自定义 shader——
  // 反射强度按椭圆归一化距离径向衰减到 0（alpha 渐隐，
  // 不是叠一层猜色的渐隐盘），衰减区外透出的是环境球
  // 本身的舞台地面，任何机位都拼不出补丁边界；倒影只在
  // 车底/车周以柔光 sheen 出现
  const radiusX = size.x * 2.0;
  const radiusZ = size.z * 2.0;
  const mirrorGeometry = new THREE.CircleGeometry(1, 96);
  mirrorGeometry.scale(radiusX, radiusZ, 1);
  const mirrorShader = {
    name: 'MirrorFloorShader',
    uniforms: {
      color: { value: null },
      tDiffuse: { value: null },
      textureMatrix: { value: null },
      uCenter: { value: new THREE.Vector2(center.x, center.z) },
      uRadii: { value: new THREE.Vector2(radiusX, radiusZ) },
      uFadeStart: { value: 0.30 },
      uFadeEnd: { value: 0.72 },
      uStrength: { value: 0.45 },
    },
    vertexShader: /* glsl */`
      uniform mat4 textureMatrix;
      varying vec4 vUv;
      varying vec3 vWorldPosition;
      #include <common>
      #include <logdepthbuf_pars_vertex>
      void main() {
        vUv = textureMatrix * vec4( position, 1.0 );
        vec4 wp = modelMatrix * vec4( position, 1.0 );
        vWorldPosition = wp.xyz;
        gl_Position = projectionMatrix * viewMatrix * wp;
        #include <logdepthbuf_vertex>
      }`,
    fragmentShader: /* glsl */`
      uniform vec3 color;
      uniform sampler2D tDiffuse;
      uniform vec2 uCenter;
      uniform vec2 uRadii;
      uniform float uFadeStart;
      uniform float uFadeEnd;
      uniform float uStrength;
      varying vec4 vUv;
      varying vec3 vWorldPosition;
      #include <logdepthbuf_pars_fragment>
      float blendOverlay( float base, float blend ) {
        return( base < 0.5 ? ( 2.0 * base * blend ) : ( 1.0 - 2.0 * ( 1.0 - base ) * ( 1.0 - blend ) ) );
      }
      vec3 blendOverlay( vec3 base, vec3 blend ) {
        return vec3( blendOverlay( base.r, blend.r ), blendOverlay( base.g, blend.g ), blendOverlay( base.b, blend.b ) );
      }
      void main() {
        #include <logdepthbuf_fragment>
        vec4 base = texture2DProj( tDiffuse, vUv );
        float d = length( ( vWorldPosition.xz - uCenter ) / uRadii );
        float alpha = uStrength * ( 1.0 - smoothstep( uFadeStart, uFadeEnd, d ) );
        if ( alpha < 0.003 ) discard;
        gl_FragColor = vec4( blendOverlay( base.rgb, color ), alpha );
        #include <tonemapping_fragment>
        #include <colorspace_fragment>
      }`,
  };
  const mirror = new Reflector(mirrorGeometry, {
    clipBias: 0.003,
    textureWidth: 1024,
    textureHeight: 1024,
    multisample: 0,
    color: 0x8a9094,
    shader: mirrorShader,
  });
  mirror.name = 'mirrorFloor';
  mirror.material.transparent = true;
  mirror.material.depthWrite = false;
  mirror.rotation.x = -Math.PI / 2;
  mirror.position.set(center.x, floorY, center.z);
  mirror.renderOrder = 1;
  scene.add(mirror);

  // 接触阴影只给主相机看（layer 1）：Reflector 的虚拟相机
  // 只渲 layer 0，不会把阴影再倒映一遍
  camera.layers.enable(1);

  const contactGeometry = new THREE.CircleGeometry(1, 96);
  contactGeometry.scale(size.x * 0.56, size.z * 0.62, 1);
  const contact = new THREE.Mesh(contactGeometry, new THREE.MeshBasicMaterial({
    map: radialGradientTexture([
      [0, 'rgba(0,0,0,0.26)'],
      [0.55, 'rgba(0,0,0,0.18)'],
      [0.82, 'rgba(0,0,0,0.07)'],
      [1, 'rgba(0,0,0,0)'],
    ]),
    transparent: true,
    depthWrite: false,
    side: THREE.DoubleSide,
  }));
  contact.name = 'contactShadow';
  contact.material.toneMapped = false;
  contact.rotation.x = -Math.PI / 2;
  contact.position.set(center.x, floorY + 0.008, center.z);
  contact.renderOrder = 3;
  contact.layers.set(1);
  scene.add(contact);
}

function findNode(name) {
  if (!name) return null;
  if (nodeIndex.has(name)) return nodeIndex.get(name);
  const hit = [...nodeIndex.entries()].find(([k]) => k.endsWith('_' + name) || name.endsWith('_' + k));
  return hit ? hit[1] : null;
}

// ---------- 加载 ----------
loader.load(MODEL_URL, (gltf) => {
  root = gltf.scene;
  scene.add(root);
  buildIndexes(root);

  // 尺寸线整族关：34_car_size_map_* 的材质是 changkuangao_size，
  // 装配时 extras 没给它们标 cfgVisible，默认会画出穿车的虚线
  // 尺寸标注——按材质名整族隐藏（原 cfgVisible 隐藏逻辑不动）
  root.traverse((o) => {
    if (!o.isMesh) return;
    const mats = [].concat(o.material || []);
    if (mats.some((m) => m && m.name === 'changkuangao_size')) o.visible = false;
    // v236：环境球（changjing）放大 ×2.5，任意允许距离/
    // 低机位都包住相机（球面渐变与尺度无关，外观不变）。
    // v237：diban 是烘焙黑影盘，不再放大、直接隐藏，地面
    // 改由 createMirrorFloor 的微镜面反射 + 渐隐层承担
    if (mats.some((m) => m && m.name === 'changjing')) {
      o.scale.multiplyScalar(2.5);
    }
    if (mats.some((m) => m && m.name === 'diban')) o.visible = false;
  });
  // 车漆法线减噪：烘焙的 car_body_normal 全强度在 three.js 里
  // 渲成砂纸颗粒感，normalScale 压到 0.2 才与官网平滑度对齐
  const cheqiMat = materialIndex.get('cheqi');
  if (cheqiMat && cheqiMat.normalScale) cheqiMat.normalScale.set(0.2, 0.2);
  // v236：格栅/车标镀铬——官网 metal 材质反射专用亮色环境
  // 立方体 "glass"（引擎预设，包内没有），我们只反射灰影棚
  // env.hdr，金属度 1 的表面近黑。提 envMapIntensity 补亮：
  // metal 4.0、yaguang_metal 按官网配置值 2.15；车标单独
  // 克隆材质拉到 6.0，正面读得出徽标（v237，Lu v236 反馈）
  const metalMat = materialIndex.get('metal');
  if (metalMat) metalMat.envMapIntensity = 4.0;
  const yaguangMat = materialIndex.get('yaguang_metal');
  if (yaguangMat) yaguangMat.envMapIntensity = 2.15;
  const logoNode = findNode('qiangeshan_logo_zi');
  if (logoNode && logoNode.isMesh) {
    const cloneLogoMaterial = (m) => {
      if (!m || m.name !== 'metal') return m;
      const cloned = m.clone();
      cloned.envMapIntensity = 6.0;
      return cloned;
    };
    logoNode.material = Array.isArray(logoNode.material)
      ? logoNode.material.map(cloneLogoMaterial)
      : cloneLogoMaterial(logoNode.material);
  }

  root.updateMatrixWorld(true);
  const box = carBox();
  const size = box.getSize(new THREE.Vector3());
  const center = box.getCenter(new THREE.Vector3());
  root.position.x -= center.x;          // 只居中 X/Z，Y 保持官方原始高度
  root.position.z -= center.z;
  root.updateMatrixWorld(true);
  const diag = size.length();
  camera.near = Math.max(0.5, diag / 100); camera.far = diag * 30;
  camera.updateProjectionMatrix();
  resetCamera();

  // 默认状态：配置里 visible:false 的备件、开灯副本先藏
  root.traverse((o) => {
    const u = o.userData || {};
    if (u.cfgVisible === false) o.visible = false;
    if (u.onLight) o.visible = false;
  });

  if (gltf.animations.length) {
    mixer = new THREE.AnimationMixer(root);
    gltf.animations.forEach((clip) => {
      const a = mixer.clipAction(clip);
      a.setLoop(THREE.LoopOnce, 1);
      a.clampWhenFinished = true;
      a.play(); a.paused = true;
      // 默认关态：off_* 拨到末帧（关），其余停在首帧
      a.time = clip.name.startsWith('off_') || clip.name === 'trunk_off' ? clip.duration : 0;
      actions.set(clip.name, a);
    });
  }

  if (mixer) mixer.update(0);
  // 关态已落定：开侧 action 整个停掉，只留 off 侧姿态
  // applied（v235）——否则播放时与对侧残姿 50/50 混合，
  // 车门只开到片段角度的一半（实测 35° 而非 70°）
  actions.forEach((a, name) => {
    if (name.startsWith('open_') || name === 'trunk_open') a.stop();
  });
  // 默认显隐与关态都落定后再量可见车身，镜面地面才贴合
  // 实际车身占地（尺寸线/备件不进包围盒）
  createMirrorFloor();
  fetch(META_URL).then((r) => r.json()).then((m) => {
    meta = m;
    // 官网默认配置线（v235）：黑/棕内饰 + 5 座——页面此前
    // 从不落内饰开关，露的是 GLB 烘焙的黑内饰，与官网不符
    registerBrownInteriorMaterials();
    applySwitch('neishi_brown');
    applySwitch('seat_5zuo');
    // 默认漆先落一遍全套官网参数：GLB 烘焙的 cheqi 是拼凑混合
    // 体（色值/金属/清漆/envMapIntensity 互不对版），不落这遍
    // 首帧漆面就不对。官网默认色 = key 'gray'（磨砂灰）；原生
    // 侧 ready 后会再按用户所选色整包重推，两边不冲突
    const defIdx = (meta.paints || []).findIndex((p) => p.key === 'gray');
    if (defIdx >= 0) setPaint(defIdx);
    state.ready = true;
    document.body.classList.add('loaded');
    post({
      event: 'ready',
      paints: (meta.paints || []).map((p) => p.name),
      animations: [...actions.keys()],
      switches: Object.keys(meta.switching || {}),
      nodes: [...nodeIndex.keys()].length,
      materials: [...materialIndex.keys()].length,
    });
  }).catch(() => {
    meta = { paints: [], switching: {} };
    state.ready = true;
    document.body.classList.add('loaded');
    post({ event: 'ready', paints: [], animations: [...actions.keys()], switches: [] });
  });
}, undefined, (e) => post({ event: 'error', message: String(e?.message || e) }));

// ---------- 车漆 ----------
function setPaint(index) {
  const p = (meta?.paints || [])[index];
  if (!p) return false;
  const targets = [...materialIndex.values()].filter((m) => /^(cheqi|M_Ext_Paint|Car_Paint|M_Int_Paint)$/.test(m.name || ''));
  targets.forEach((m) => {
    m.color.set(p.albedoColor || '#ffffff');
    if (typeof p.metallic === 'number') m.metalness = p.metallic;
    if (typeof p.roughness === 'number') m.roughness = p.roughness;
    if (typeof p.clearCoat === 'number' && m.clearcoat !== undefined) m.clearcoat = p.clearCoat;
    if (typeof p.envMapIntensity === 'number') m.envMapIntensity = p.envMapIntensity;
    m.needsUpdate = true;
  });
  state.paint = index;
  return true;
}

// ---------- 动画 ----------
// 开/关成对片段的对侧名（v235）：播放其一必须停掉对侧
// action——两侧同时 applied（哪怕对侧 paused 在末帧）时
// three.js 把两姿态 50/50 混合，车门/后备箱/车窗只走到
// 一半角度。停掉对侧后恰一个 action 写每个目标
function counterpartClip(name) {
  if (name.startsWith('open_')) return 'off_' + name.slice(5);
  if (name.startsWith('off_')) return 'open_' + name.slice(4);
  if (name === 'trunk_open') return 'trunk_off';
  if (name === 'trunk_off') return 'trunk_open';
  return null;
}
function playClip(name, opts = {}) {
  const a = actions.get(name);
  if (!a) return false;
  const opp = counterpartClip(name);
  if (opp) { const oa = actions.get(opp); if (oa) oa.stop(); }
  const { reverse = false, loop = false } = opts;
  const dur = a.getClip().duration;
  a.stop();
  a.enabled = true;
  a.paused = false;
  a.setLoop(loop ? THREE.LoopRepeat : THREE.LoopOnce, loop ? Infinity : 1);
  a.clampWhenFinished = !loop;
  a.timeScale = reverse ? -1 : 1;
  a.time = reverse ? dur : 0;
  a.play();
  return true;
}

const GROUP_CLIPS = {
  door: { open: 'open_lf_door', close: 'off_lf_door' },
  trunk: { open: 'trunk_open', close: 'trunk_off' },
  window: { open: 'open_window', close: 'off_window' },
};
const DOOR_SUFFIX = ['lf', 'lr', 'rf', 'rr'];

// v238（Lu：操控车门后备箱跟着开关一次，反之亦然）：
// 原生侧任一信号变化都整包重推全部通道，旧 setGroupMotion
// 不看值有没有变、无条件重播片段——开车门时后备箱的
// setTrunk(原值) 把后备箱片段又播了一遍。现在按通道记
// 上次落定值：同值直接返回；每通道首次落定只摆姿态
// 不播动画（加载时车门本就开着也应静默呈现开态）
const appliedMotion = new Map();   // group -> bool（已落定值）
function snapClip(name, on) {
  const a = actions.get(name);
  if (!a) return;
  const opp = counterpartClip(name);
  if (opp) { const oa = actions.get(opp); if (oa) oa.stop(); }
  a.stop();
  a.enabled = true;
  a.setLoop(THREE.LoopOnce, 1);
  a.clampWhenFinished = true;
  a.timeScale = 1;
  a.play();
  a.paused = true;
  a.time = a.getClip().duration;   // open/off 片段末帧即各自落定姿态
}
function groupClipNames(group, on) {
  if (group === 'door') return DOOR_SUFFIX.map((x) => on ? `open_${x}_door` : `off_${x}_door`);
  const g = GROUP_CLIPS[group];
  return g ? [on ? g.open : g.close] : [];
}
function setGroupMotion(group, on) {
  on = !!on;
  if (group === 'wheel') {
    if (appliedMotion.get('wheel') === on) return true;
    appliedMotion.set('wheel', on);
    state.wheel = on;
    if (on) playClip('lungu_zhuan', { loop: true });
    else { const a = actions.get('lungu_zhuan'); if (a) a.paused = true; }
    return true;
  }
  if (!GROUP_CLIPS[group]) return false;
  if (appliedMotion.get(group) === on) return true;   // 同值重推：不重播
  const first = !appliedMotion.has(group);
  appliedMotion.set(group, on);
  state[group] = on;
  if (first) {
    groupClipNames(group, on).forEach((n) => snapClip(n, on));
    if (mixer) mixer.update(0);
  } else {
    groupClipNames(group, on).forEach((n) => playClip(n));
  }
  return true;
}

// ---------- ModelSwitching：网页上的所有「切换」效果 ----------
function applySwitch(name, value = true) {
  const groups = meta?.switching || {};
  const g = groups[name];
  if (!g) return false;

  const show = g.show || [];
  const hide = g.hide || [];
  const mats = g.material || [];

  if (value) {
    show.forEach((n) => { const o = findNode(n); if (o) o.visible = true; });
    hide.forEach((n) => { const o = findNode(n); if (o) o.visible = false; });
    mats.forEach(({ name: nodeName, material }) => {
      const o = findNode(nodeName);
      const m = materialIndex.get(material);
      if (o && m) [].concat(o.material).forEach(() => { o.material = m; });
    });
  } else {
    // 反向：隐藏 show 列表、恢复 hide 列表、还原材质
    show.forEach((n) => { const o = findNode(n); if (o) o.visible = false; });
    hide.forEach((n) => { const o = findNode(n); if (o) o.visible = true; });
    mats.forEach(({ name: nodeName }) => {
      const o = findNode(nodeName);
      const orig = originalMaterials.get(o);
      if (o && orig) o.material = orig;
    });
  }
  state.groups[name] = value;
  return true;
}

// 语义化快捷方式（对应官网 UI 上的功能）
const ALIASES = {
  setInterior: { brown: 'neishi_brown', black: 'neishi_black', zise: 'inner_zise' },
  setSeats: { 5: 'seat_5zuo', 7: 'seat_7zuo' },
  setRoof: { black: 'heicheding', body: 'cheqiding' },
  setWheelStyle: { 1: 'lungu1', 2: 'lungu2' },
  setDrive: { '4wd': 'siqu', '2wd': 'fei_siqu' },
  setTrim: { high: 'gaopei_qianzhuangshi', low: 'dipei_qianzhuangshi' },
};
function applyAlias(kind, key) {
  const map = ALIASES[kind];
  if (!map) return false;
  // 先把同类其他项关掉（互斥组）
  Object.values(map).forEach((n) => applySwitch(n, false));
  const target = map[String(key)];
  return target ? applySwitch(target, true) : false;
}

// 开灯：走 kaideng 组；关灯：走 guandeng 组
let appliedLight = null;
function setLight(on) {
  on = !!on;
  if (appliedLight === on) return true;   // v238：同值重推不重复落开关
  appliedLight = on;
  applySwitch(on ? 'kaideng' : 'guandeng', true);
  // 反向清理另一组，避免双份叠加
  applySwitch(on ? 'guandeng' : 'kaideng', false);
  state.light = on;
  return true;
}

function setSizeLine(on) {
  applySwitch(on ? 'changkuangao_chicun_open' : 'changkuangao_chicun_off', true);
  return true;
}
function setHotspots(on) {
  applySwitch(on ? 'showActionHotSpot' : 'HideActionHotSpot', true);
  return true;
}
function setOneKeyStart(on) {
  applySwitch(on ? 'yijianqidong' : 'yijianqidong_huanyuan', true);
  return true;
}

// ---------- 相机 ----------
function applyCameraPose(target, azimuth, polar, distance) {
  const t = new THREE.Vector3(...target);
  controls.target.copy(t);
  camera.position.set(
    t.x + distance * Math.sin(polar) * Math.sin(azimuth),
    t.y + distance * Math.cos(polar),
    t.z + distance * Math.sin(polar) * Math.cos(azimuth)
  );
  controls.update();
}
// 首页双机位（v235，Lu 定）：控制层未唤起 = 车中心 ≈ 屏
// 高 45%、极角 72°（v237 对齐 Lu 参考图：更平的左前 3/4，车顶只露一点）、默认距离 D0；唤起 =
// 车中心 ≈ 30%（上移让位）、极角 78°、距离 1.12×D0。
// 方位取车头左前 3/4（车牌端为头）——旧 resetCamera 的
// +0.25π 是车尾右后，翻转 π 即左前
const HOME_POSES = {
  collapsed: { azimuth: Math.PI * 1.25, polar: THREE.MathUtils.degToRad(72), distFactor: 1, centerFrac: 0.45 },
  expanded: { azimuth: Math.PI * 1.25, polar: THREE.MathUtils.degToRad(78), distFactor: 1.12, centerFrac: 0.30 },
};
function poseTransform(azimuth, polar, distance, centerFrac) {
  const size = carBox().getSize(new THREE.Vector3());
  // 垂直构图：目标点下移 shift，车中心在画面里相应上移
  // （按该距离处画面半高换算；centerFrac = 车中心在屏高
  // 中的位置，0.5 = 正中）
  const halfH = distance * Math.tan(THREE.MathUtils.degToRad(camera.fov / 2));
  const shift = (0.5 - centerFrac) * 2 * halfH;
  const target = new THREE.Vector3(0, size.y * 0.45 - shift, 0);
  const pos = new THREE.Vector3(
    target.x + distance * Math.sin(polar) * Math.sin(azimuth),
    target.y + distance * Math.cos(polar),
    target.z + distance * Math.sin(polar) * Math.cos(azimuth));
  return { target, pos };
}
// v238（Lu：旋转车模会上下跳动）：补间改球坐标插值
// （半径/极角/方位角 + target 一起插），且补间期间挂起
// controls.update()——旧实现每帧先 controls.update()（阻尼
// 残量 + autoRotate 继续写相机）再用位置 lerp 覆盖，且
// lerp 后不 lookAt，相机朝向恒滞后一帧，松手回弹时车在
// 画面里上下窜、补间结束帧再跳一下。本地 harness 实测
// lookErr（朝向与 target 方向夹角）峰值 7.9°。现在补间
// 独占相机：开始时清掉阻尼/平移残量（否则补间后残量
// 一次性释放又是一跳），每帧球坐标落位后立即 lookAt；
// autoRotate/阻尼在补间结束后恢复
function cameraSpherical() {
  const off = camera.position.clone().sub(controls.target);
  const radius = Math.max(off.length(), 0.001);
  return {
    radius,
    polar: Math.acos(THREE.MathUtils.clamp(off.y / radius, -1, 1)),
    azimuth: Math.atan2(off.x, off.z),
  };
}
function clearControlsResidual() {
  if (controls._sphericalDelta) controls._sphericalDelta.set(0, 0, 0);
  if (controls._panOffset) controls._panOffset.set(0, 0, 0);
  controls._scale = 1;
}
function endCameraTween() {
  if (!camTween) return;
  controls.autoRotate = camTween.restoreAutoRotate;
  controls.enableDamping = camTween.restoreDamping;
  camTween = null;
}
function tweenCamera(toPos, toTarget, dur = 0.6) {
  const from = cameraSpherical();
  const off = toPos.clone().sub(toTarget);
  const radius = Math.max(off.length(), 0.001);
  let dAz = Math.atan2(off.x, off.z) - from.azimuth;
  dAz = Math.atan2(Math.sin(dAz), Math.cos(dAz));   // 最短弧
  const restoreAutoRotate = camTween ? camTween.restoreAutoRotate : controls.autoRotate;
  const restoreDamping = camTween ? camTween.restoreDamping : controls.enableDamping;
  clearControlsResidual();
  controls.autoRotate = false;
  controls.enableDamping = false;
  camTween = {
    t: 0, dur, restoreAutoRotate, restoreDamping,
    from, fromTg: controls.target.clone(), toTg: toTarget.clone(),
    to: {
      radius,
      polar: Math.acos(THREE.MathUtils.clamp(off.y / radius, -1, 1)),
      azimuth: from.azimuth + dAz,
    },
  };
}
function stepCameraTween(dt) {
  if (!camTween) return;
  camTween.t += dt;
  const k = Math.min(camTween.t / camTween.dur, 1);
  const e = k < 0.5 ? 4 * k * k * k : 1 - Math.pow(-2 * k + 2, 3) / 2;
  const { from, to } = camTween;
  const radius = from.radius + (to.radius - from.radius) * e;
  const polar = from.polar + (to.polar - from.polar) * e;
  const azimuth = from.azimuth + (to.azimuth - from.azimuth) * e;
  controls.target.lerpVectors(camTween.fromTg, camTween.toTg, e);
  camera.position.set(
    controls.target.x + radius * Math.sin(polar) * Math.sin(azimuth),
    controls.target.y + radius * Math.cos(polar),
    controls.target.z + radius * Math.sin(polar) * Math.cos(azimuth));
  camera.lookAt(controls.target);
  if (k >= 1) endCameraTween();
}
// 首页控制层唤起/收起（v235）：双机位补间切换；用户已
// 手动转过的方位保留，只换极角/距离/垂直构图
function setHomePanel(expanded) {
  homePanelExpanded = !!expanded;
  if (!root || !defaultDistance) return true;
  const pose = homePanelExpanded ? HOME_POSES.expanded : HOME_POSES.collapsed;
  const off = camera.position.clone().sub(controls.target);
  const azimuth = Math.atan2(off.x, off.z);
  const { target, pos } = poseTransform(azimuth, pose.polar,
    pose.distFactor * defaultDistance, pose.centerFrac);
  tweenCamera(pos, target, 0.6);
  return true;
}
// 手势接管即取消补间；松手回弹（v235/v237，Lu 定）：距离
// 回到当前机位的默认距离、极角回到当前机位默认极角
// （收起 72° / 唤起 78°），方位角保留用户横向旋转结果。
// 捏合限位在 resetCamera 落定（0.6×D0–1.7×D0）
controls.addEventListener('start', () => { endCameraTween(); clearControlsResidual(); });
controls.addEventListener('end', () => {
  if (!defaultDistance) return;
  const pose = homePanelExpanded ? HOME_POSES.expanded : HOME_POSES.collapsed;
  const defDist = pose.distFactor * defaultDistance;
  const off = camera.position.clone().sub(controls.target);
  const cur = off.length();
  const curPolar = Math.acos(THREE.MathUtils.clamp(off.y / cur, -1, 1));
  if (Math.abs(cur - defDist) < defaultDistance * 0.005 &&
      Math.abs(curPolar - pose.polar) < 0.002) return;
  const azimuth = Math.atan2(off.x, off.z);
  // target-y 随半径一起回到该机位构图（poseTransform 按
  // 距离换算垂直偏移），回弹全程车中心屏高单调平滑
  const { target, pos } = poseTransform(azimuth, pose.polar,
    defDist, pose.centerFrac);
  tweenCamera(pos, target, 0.5);
});
function resetCamera() {
  if (!root) return;
  const box = carBox();
  // v236：D0 按包围球 + 水平 FOV 算（竖屏 aspect≈0.46 时
  // 旧 max(size)*1.9 的可见宽只有约 2.2，车被裁成巨图）；
  // 用当前 camera.aspect，整车约占屏宽 85%
  const sphere = box.getBoundingSphere(new THREE.Sphere());
  const fit = Math.tan(THREE.MathUtils.degToRad(camera.fov / 2)) *
    Math.min(1, camera.aspect);
  defaultDistance = sphere.radius / fit * 0.92;
  controls.minDistance = defaultDistance * 0.6;
  controls.maxDistance = defaultDistance * 1.7;
  endCameraTween();
  clearControlsResidual();
  homePanelExpanded = false;
  const pose = HOME_POSES.collapsed;
  const { target, pos } = poseTransform(pose.azimuth, pose.polar,
    defaultDistance, pose.centerFrac);
  controls.target.copy(target);
  camera.position.copy(pos);
  controls.update();
  state.cameraPreset = 'default';
}
const CAMS = {
  front: () => applyCameraPose([0, carBox().getSize(new THREE.Vector3()).y * 0.45, 0], 0, Math.PI * 0.45, viewDist()),
  front45: () => applyCameraPose([0, carBox().getSize(new THREE.Vector3()).y * 0.45, 0], -Math.PI * 0.25, Math.PI * 0.45, viewDist()),
  side: () => applyCameraPose([0, carBox().getSize(new THREE.Vector3()).y * 0.45, 0], Math.PI * 0.5, Math.PI * 0.46, viewDist()),
  rear: () => applyCameraPose([0, carBox().getSize(new THREE.Vector3()).y * 0.45, 0], Math.PI, Math.PI * 0.45, viewDist()),
  top: () => applyCameraPose([0, 0, 0], Math.PI * 0.25, 0.12, viewDist()),
  interior: () => {
    const box = carBox();
    const s = box.getSize(new THREE.Vector3());
    applyCameraPose([0, s.y * 0.55, 0], Math.PI * 0.5, Math.PI * 0.5, s.z * 0.6);
  },
};
function viewDist() {
  const box = carBox();
  const s = box.getSize(new THREE.Vector3());
  return Math.max(s.x, s.z) * 1.35;
}
function setCameraPreset(name) {
  const fn = CAMS[name];
  if (!fn) return false;
  fn();
  state.cameraPreset = name;
  return true;
}

// ---------- 其他 ----------
function setWireframe(on) {
  scene.traverse((o) => { if (o.isMesh && o.material) [].concat(o.material).forEach((m) => (m.wireframe = !!on)); });
  state.wireframe = on; return true;
}
function setAutoRotate(on) {
  state.autoRotate = !!on;
  // 补间期间 autoRotate 被挂起：只更新补间结束后的恢复值
  if (camTween) camTween.restoreAutoRotate = !!on;
  else controls.autoRotate = !!on;
  return true;
}

// ---------- 原生可调 API ----------
window.api = {
  isReady: () => state.ready,
  getState: () => JSON.parse(JSON.stringify(state)),

  // 清单：原生可以直接拿这些去动态生成按钮
  listPaints: () => (meta?.paints || []).map((p, i) => ({ index: i, name: p.name, color: p.albedoColor })),
  listAnimations: () => [...actions.keys()],
  listSwitches: () => Object.entries(meta?.switching || {}).map(([k, v]) => ({
    name: k, show: (v.show || []).length, hide: (v.hide || []).length, materials: (v.material || []).length,
  })),
  listCameraPresets: () => Object.keys(CAMS),
  dumpHierarchy: () => [...nodeIndex.keys()],

  // 动作
  setPaint,
  playClip: (name, reverse = false, loop = false) => playClip(name, { reverse, loop }),

  // 开关（网页上所有效果）
  applySwitch,
  setLight,
  setDoor: (on) => setGroupMotion('door', !!on),
  setTrunk: (on) => setGroupMotion('trunk', !!on),
  setWindow: (on) => setGroupMotion('window', !!on),
  setWheel: (on) => setGroupMotion('wheel', !!on),
  setInterior: (k) => applyAlias('setInterior', k),
  setSeats: (k) => applyAlias('setSeats', k),
  setRoof: (k) => applyAlias('setRoof', k),
  setWheelStyle: (k) => applyAlias('setWheelStyle', k),
  setDrive: (k) => applyAlias('setDrive', k),
  setTrim: (k) => applyAlias('setTrim', k),
  setOneKeyStart,
  setSizeLine,
  setHotspots,

  // 相机与展示
  setCameraPreset, resetCamera, setHomePanel,
  setAutoRotate, setWireframe,
};

// 原生字符串入口：{"cmd":"setDooor","value":true}
window.nativeCall = (json) => {
  try {
    const m = typeof json === 'string' ? JSON.parse(json) : json;
    const fn = window.api[m.cmd];
    if (typeof fn !== 'function') return false;
    return fn(m.value ?? m.on ?? m.index ?? m.name);
  } catch (e) { return false; }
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
  // v238：补间期间不跑 controls.update()（阻尼/autoRotate
  // 与补间抢写相机是上下跳动的根源），补间独占落位+lookAt
  if (camTween) stepCameraTween(dt);
  else controls.update();
  renderer.render(scene, camera);
});
