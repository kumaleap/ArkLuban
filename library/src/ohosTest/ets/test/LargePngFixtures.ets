import { fileIo } from '@kit.CoreFileKit';
import { image } from '@kit.ImageKit';
import { util } from '@kit.ArkTS';
import { writeAll } from '../../../main/ets/luban/LubanFileIO';

interface FixtureSpec {
  name: string;
  width: number;
  height: number;
  pattern: 'soft' | 'noise' | 'indexed';
}

export interface LargePngFixture {
  name: string;
  path: string;
  originalSize: number;
  width: number;
  height: number;
}

const fixtures: FixtureSpec[] = [
  { name: 'soft-alpha.png', width: 1600, height: 5500, pattern: 'soft' },
  { name: 'noise-alpha.png', width: 1536, height: 5600, pattern: 'noise' },
  { name: 'indexed-alpha.png', width: 1440, height: 4608, pattern: 'indexed' }
];

function createPixels(spec: FixtureSpec): ArrayBuffer {
  const buffer = new ArrayBuffer(spec.width * spec.height * 4);
  const pixels = new Uint8Array(buffer);
  let offset = 0;

  if (spec.pattern === 'noise') {
    let seed = 0x41c6ce57;
    while (offset < pixels.length) {
      seed ^= seed << 13;
      seed ^= seed >>> 17;
      seed ^= seed << 5;
      pixels[offset++] = seed & 0xff;
      pixels[offset++] = (seed >>> 8) & 0xff;
      pixels[offset++] = (seed >>> 16) & 0xff;
      pixels[offset++] = seed >>> 24;
    }
    return buffer;
  }

  for (let y = 0; y < spec.height; y++) {
    for (let x = 0; x < spec.width; x++) {
      pixels[offset++] = x >>> 3;
      pixels[offset++] = y >>> 5;
      pixels[offset++] = ((x >>> 6) + (y >>> 6)) & 0xff;
      pixels[offset++] = 64 + (((x >>> 7) ^ (y >>> 7)) & 3) * 48;
    }
  }
  return buffer;
}

function indexedPng(): ArrayBuffer {
  // The decoded 1440 × 4608 raster needs over 25 MiB, but a single palette entry with alpha 128
  // packs into 916 bytes. Re-encoding an RGBA PixelMap is expected to take the original-copy path.
  const encoded = 'iVBORw0KGgoAAAANSUhEUgAABaAAABIAAQMAAAApC8UlAAAAA1BMVEUAAACnej3aAAAAAXRSTlOArV5bRgAAA' +
    'z9JREFUeNrtwQENAAAAwqD3T20ON6' + 'A'.repeat(1078) + 'vg26tAABwU2l/AAAAABJRU5ErkJggg==';
  const decoded = new util.Base64Helper().decodeSync(encoded);
  const buffer = new ArrayBuffer(decoded.length);
  new Uint8Array(buffer).set(decoded);
  return buffer;
}

async function encodeFixture(fd: number, spec: FixtureSpec): Promise<void> {
  if (spec.pattern === 'indexed') {
    await writeAll(fd, indexedPng());
    return;
  }

  const pixelMap = await image.createPixelMap(createPixels(spec), {
    size: { width: spec.width, height: spec.height },
    srcPixelFormat: image.PixelMapFormat.RGBA_8888,
    pixelFormat: image.PixelMapFormat.RGBA_8888,
    alphaType: image.AlphaType.UNPREMUL
  });
  try {
    const packer = image.createImagePacker();
    try {
      await packer.packToFile(pixelMap, fd, { format: 'image/png', quality: 95 });
    } finally {
      await packer.release();
    }
  } finally {
    await pixelMap.release();
  }
}

export async function createLargePngFixtures(directory: string): Promise<LargePngFixture[]> {
  for (const spec of fixtures) {
    const path = `${directory}/${spec.name}`;
    const pending = `${path}.part`;
    const file = await fileIo.open(pending, fileIo.OpenMode.READ_WRITE | fileIo.OpenMode.CREATE | fileIo.OpenMode.TRUNC);
    try {
      await encodeFixture(file.fd, spec);
    } finally {
      await fileIo.close(file);
    }
    await fileIo.rename(pending, path);
  }
  return await loadLargePngFixtures(directory);
}

export async function loadLargePngFixtures(directory: string): Promise<LargePngFixture[]> {
  const files: LargePngFixture[] = [];
  for (const spec of fixtures) {
    const path = `${directory}/${spec.name}`;
    const stat = await fileIo.stat(path);
    if (!stat.isFile() || stat.size < 45) {
      throw new Error(`Missing or incomplete PNG fixture ${path}`);
    }
    files.push({ name: spec.name, path: path, originalSize: stat.size, width: spec.width, height: spec.height });
  }
  return files;
}
