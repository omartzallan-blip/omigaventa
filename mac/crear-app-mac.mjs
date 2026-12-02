// Arma Omigaventa para Mac: las dos apps y sus instaladores.
//   salida/Instalar Omigaventa.dmg            → edición de una sola caja
//   salida/Instalar Omigaventa Multicaja.dmg  → edición multicaja (varias cajas en red)
// Se corre EN UNA MAC (Apple Silicon o Intel) con:   node crear-app-mac.mjs
// Necesita: Node 18 o más nuevo, y las herramientas de Apple (se instalan con:  xcode-select --install).
//
// No necesita tu llave privada ni tus datos: baja la última versión publicada en GitHub y comprueba
// que tenga la firma del autor antes de usarla. También baja Node oficial (Apple Silicon e Intel)
// y comprueba su huella. Las apps quedan firmadas "ad hoc" (sin cuenta de Apple Developer).
import { createHash, createPublicKey, verify } from 'node:crypto';
import { gunzipSync } from 'node:zlib';
import { execFileSync } from 'node:child_process';
import { mkdirSync, rmSync, writeFileSync, readFileSync, existsSync, chmodSync, symlinkSync, copyFileSync, readdirSync } from 'node:fs';
import { join, dirname } from 'node:path';
import { fileURLToPath } from 'node:url';

const AQUI = dirname(fileURLToPath(import.meta.url));
const REPOSITORIO = 'omartzallan-blip/omigaventa';
const URL_MANIFIESTO = `https://github.com/${REPOSITORIO}/releases/latest/download/version.json`;
const NODE = process.env.NODE_MAC || 'v26.13.1'; // el mismo Node que lleva el instalador de Windows
const MAC_MINIMA = '13.5'; // la que pide Node 26
const LLAVE = createPublicKey(`-----BEGIN PUBLIC KEY-----
MCowBQYDK2VwAyEAjRCSBILc+YwespKVmA9XAr2/fFuUwGhyVW8OSzdtolM=
-----END PUBLIC KEY-----`);
const NOMBRE_VALIDO = /^[a-z0-9][a-z0-9-]*\.(mjs|js|html|css|svg|ico|sql)$/;

const TRABAJO = join(AQUI, 'trabajo');
const SALIDA = join(AQUI, 'salida');
const sha256 = (b) => createHash('sha256').update(b).digest('hex');
const correr = (cmd, args, opciones = {}) => execFileSync(cmd, args, { stdio: ['ignore', 'pipe', 'inherit'], encoding: 'utf8', ...opciones });
function falla(texto) { console.error('\n✖ ' + texto); process.exit(1); }
function paso(texto) { console.log('• ' + texto); }

if (process.platform !== 'darwin') falla('Este script se corre en una Mac.');
for (const h of ['swiftc', 'lipo', 'codesign', 'iconutil', 'sips', 'hdiutil']) {
  try { correr('/usr/bin/which', [h]); } catch {
    falla(`Falta la herramienta "${h}". Instala las herramientas de Apple con:  xcode-select --install   y vuelve a correr este script.`);
  }
}

async function bajar(url) {
  const r = await fetch(url, { redirect: 'follow', headers: { 'User-Agent': 'omigaventa-mac' } });
  if (!r.ok) falla(`No se pudo descargar ${url} (${r.status}).`);
  return Buffer.from(await r.arrayBuffer());
}
const firmaValida = (texto, firma) => {
  try { const f = Buffer.from(String(firma ?? ''), 'base64'); return f.length === 64 && verify(null, Buffer.from(texto), LLAVE, f); }
  catch { return false; }
};

rmSync(TRABAJO, { recursive: true, force: true });
mkdirSync(TRABAJO, { recursive: true });
mkdirSync(SALIDA, { recursive: true });

// ── 1. El programa: la última versión publicada, con la firma del autor ──
paso('Bajando la última versión de Omigaventa…');
const m = JSON.parse((await bajar(URL_MANIFIESTO)).toString('utf8'));
if (!/^\d+\.\d+\.\d+$/.test(m?.version ?? '') || !/^[0-9a-f]{64}$/.test(m.sha256 ?? '') || typeof m.paquete !== 'string'
  || !firmaValida(`OMIGAVENTA-ACT1|${m.version}|${m.sha256}`, m.firma)) falla('La versión publicada no tiene la firma del autor.');
const paquete = await bajar(new URL(m.paquete, URL_MANIFIESTO).href);
if (sha256(paquete) !== m.sha256) falla('La descarga del programa llegó incompleta. Vuelve a intentar.');
const datos = JSON.parse(gunzipSync(paquete));
const nombres = Object.keys(datos?.archivos ?? {});
if (datos.version !== m.version || !nombres.includes('servidor.mjs') || !nombres.every((n) => NOMBRE_VALIDO.test(n))) falla('El paquete del programa está incompleto.');
const PROGRAMA = join(TRABAJO, 'programa');
mkdirSync(PROGRAMA);
// Van todos, tal cual: el programa revisa que estén completos y sin cambios (integridad.mjs).
for (const n of nombres) {
  writeFileSync(join(PROGRAMA, n), Buffer.from(String(datos.archivos[n]), 'base64'));
}
const VERSION = m.version;
paso(`Programa versión ${VERSION} (firma correcta).`);

// ── 2. Node oficial para Apple Silicon (arm64) e Intel (x64), juntos en un solo archivo ──
paso(`Bajando Node ${NODE}…`);
const sumas = (await bajar(`https://nodejs.org/dist/${NODE}/SHASUMS256.txt`)).toString('utf8');
const partesNode = [], arquitecturas = [];
for (const arq of ['arm64', 'x64']) {
  const archivo = `node-${NODE}-darwin-${arq}.tar.gz`;
  const esperado = sumas.split('\n').find((l) => l.trim().endsWith('  ' + archivo))?.split(/\s+/)[0];
  if (!esperado) { console.warn(`  (no hay Node para ${arq}; se omite)`); continue; }
  const tgz = await bajar(`https://nodejs.org/dist/${NODE}/${archivo}`);
  if (sha256(tgz) !== esperado) falla(`La descarga de Node (${arq}) llegó dañada. Vuelve a intentar.`);
  const carpeta = join(TRABAJO, 'node-' + arq);
  mkdirSync(carpeta);
  writeFileSync(join(carpeta, archivo), tgz);
  correr('/usr/bin/tar', ['-xzf', join(carpeta, archivo), '-C', carpeta, `node-${NODE}-darwin-${arq}/bin/node`]);
  partesNode.push(join(carpeta, `node-${NODE}-darwin-${arq}`, 'bin', 'node'));
  arquitecturas.push(arq === 'x64' ? 'x86_64' : 'arm64');
}
if (!partesNode.length) falla('No se pudo bajar Node.');
const NODE_UNIVERSAL = join(TRABAJO, 'node');
correr('lipo', ['-create', ...partesNode, '-output', NODE_UNIVERSAL]);

// ── 3. La ventana (Swift), para Apple Silicon e Intel ──
paso('Compilando la ventana…');
const partesApp = [];
for (const arq of arquitecturas) { // solo donde también hay Node
  const salida = join(TRABAJO, 'ventana-' + arq);
  try {
    correr('swiftc', ['-O', '-swift-version', '5', '-target', `${arq}-apple-macos${MAC_MINIMA}`, join(AQUI, 'main.swift'),
      '-o', salida, '-framework', 'Cocoa', '-framework', 'WebKit'], { stdio: 'inherit' });
    partesApp.push(salida);
  } catch { console.warn(`  (no se pudo compilar para ${arq}; se omite)`); }
}
if (!partesApp.length) falla('No se pudo compilar la ventana. Revisa que las herramientas de Apple estén instaladas.');
const VENTANA = join(TRABAJO, 'Omigaventa');
correr('lipo', ['-create', ...partesApp, '-output', VENTANA]);

// ── 4. El ícono ──
paso('Preparando el ícono…');
const iconset = join(TRABAJO, 'Omigaventa.iconset');
mkdirSync(iconset);
for (const t of [16, 32, 128, 256, 512]) {
  correr('sips', ['-z', String(t), String(t), join(AQUI, 'icono-omigaventa.png'), '--out', join(iconset, `icon_${t}x${t}.png`)]);
  correr('sips', ['-z', String(t * 2), String(t * 2), join(AQUI, 'icono-omigaventa.png'), '--out', join(iconset, `icon_${t}x${t}@2x.png`)]);
}
const ICNS = join(TRABAJO, 'Omigaventa.icns');
correr('iconutil', ['-c', 'icns', iconset, '-o', ICNS]);

// ── 5. Las dos apps y sus instaladores (.dmg) ──
const plist = (nombre, id, edicion) => `<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleName</key><string>${nombre}</string>
  <key>CFBundleDisplayName</key><string>${nombre}</string>
  <key>CFBundleIdentifier</key><string>${id}</string>
  <key>CFBundleExecutable</key><string>Omigaventa</string>
  <key>CFBundleIconFile</key><string>Omigaventa</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>${VERSION}</string>
  <key>CFBundleVersion</key><string>${VERSION}</string>
  <key>CFBundleDevelopmentRegion</key><string>es</string>
  <key>LSMinimumSystemVersion</key><string>${MAC_MINIMA}</string>
  <key>LSApplicationCategoryType</key><string>public.app-category.business</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSPrincipalClass</key><string>NSApplication</string>
  <key>NSHumanReadableCopyright</key><string>Omigaventa</string>
  <key>NSAppTransportSecurity</key><dict>
    <key>NSAllowsLocalNetworking</key><true/>
    <key>NSAllowsArbitraryLoadsInWebContent</key><true/>
  </dict>
  <key>OmigaventaEdicion</key><string>${edicion}</string>
</dict></plist>
`;

function copiarCarpeta(origen, destino) {
  mkdirSync(destino, { recursive: true });
  for (const n of readdirSync(origen)) copyFileSync(join(origen, n), join(destino, n));
}

for (const multi of [false, true]) {
  const nombre = multi ? 'Omigaventa Multicaja' : 'Omigaventa';
  paso(`Armando ${nombre}.app…`);
  const app = join(TRABAJO, 'apps', multi ? 'multi' : 'una', `${nombre}.app`);
  const contenido = join(app, 'Contents');
  mkdirSync(join(contenido, 'MacOS'), { recursive: true });
  mkdirSync(join(contenido, 'Resources'), { recursive: true });
  writeFileSync(join(contenido, 'Info.plist'), plist(nombre, multi ? 'com.omigaventa.multicaja' : 'com.omigaventa.app', multi ? 'multicaja' : 'una'));
  writeFileSync(join(contenido, 'PkgInfo'), 'APPL????');
  copyFileSync(VENTANA, join(contenido, 'MacOS', 'Omigaventa'));
  copyFileSync(NODE_UNIVERSAL, join(contenido, 'MacOS', 'node'));
  chmodSync(join(contenido, 'MacOS', 'Omigaventa'), 0o755);
  chmodSync(join(contenido, 'MacOS', 'node'), 0o755);
  copyFileSync(ICNS, join(contenido, 'Resources', 'Omigaventa.icns'));
  copiarCarpeta(PROGRAMA, join(contenido, 'Resources', 'programa'));
  // Firma "ad hoc": sin cuenta de Apple. Primero Node y luego la app completa.
  correr('xattr', ['-cr', app]);
  correr('codesign', ['--force', '--sign', '-', join(contenido, 'MacOS', 'node')]);
  correr('codesign', ['--force', '--sign', '-', app]);
  correr('codesign', ['--verify', '--strict', app]);

  // El instalador: una imagen de disco con la app y un acceso a Aplicaciones (se arrastra una a la otra).
  const disco = join(TRABAJO, 'disco-' + (multi ? 'multi' : 'una'));
  mkdirSync(disco);
  correr('/bin/cp', ['-R', app, disco]);
  symlinkSync('/Applications', join(disco, 'Aplicaciones'));
  const dmg = join(SALIDA, `Instalar ${nombre}.dmg`);
  rmSync(dmg, { force: true });
  correr('hdiutil', ['create', '-volname', `Instalar ${nombre}`, '-srcfolder', disco, '-ov', '-format', 'UDZO', dmg]);
  paso(`Listo: ${dmg}`);
}

rmSync(TRABAJO, { recursive: true, force: true });
console.log(`\n✔ Omigaventa ${VERSION} para Mac quedó en la carpeta "salida".`);
console.log('  Para instalar: abre el .dmg y arrastra la app a "Aplicaciones".');
console.log('  La primera vez: clic derecho en la app → Abrir (o Ajustes del Sistema → Privacidad y seguridad → "Abrir de todos modos").');
