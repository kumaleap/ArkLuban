import { fileIo } from '@kit.CoreFileKit';
import { image } from '@kit.ImageKit';
export const MIXED_FILES: string[] = [
  'noise-alpha.png',
  'camera-24mp.jpg',
  'soft-alpha.png',
  'standard.jpg',
  'camera-24mp-copy.jpg',
  'standard-copy.jpg'
];

export const LONG_JPEG = 'noise-long.jpg';

function jpegPixels(width: number, height: number, noise: boolean): ArrayBuffer {
  const pixels = new Uint8Array(width * height * 4);
  let seed = 0x675e3313;
  let offset = 0;
  for (let y = 0; y < height; y++) {
    const green = Math.floor(y * 208 / height);
    for (let x = 0; x < width; x++) {
      seed ^= seed << 13;
      seed ^= seed >>> 17;
      seed ^= seed << 5;
      if (noise) {
        pixels[offset++] = seed & 255;
        pixels[offset++] = (seed >>> 8) & 255;
        pixels[offset++] = (seed >>> 16) & 255;
      } else {
        // Include texture as well as broad color gradients in the camera-size sample.
        const red = Math.floor(x * 208 / width);
        const texture = seed & 31;
        pixels[offset++] = red + texture;
        pixels[offset++] = green + texture;
        pixels[offset++] = ((red + green) >> 1) + texture;
      }
      pixels[offset++] = 255;
    }
  }
  return pixels.buffer;
}

async function createJpeg(
  path: string,
  width: number,
  height: number,
  noise: boolean = false,
  scale: number = 1
): Promise<void> {
  const pixels = await image.createPixelMap(jpegPixels(width, height, noise), {
    size: { width: width, height: height },
    srcPixelFormat: image.PixelMapFormat.RGBA_8888,
    pixelFormat: image.PixelMapFormat.RGBA_8888,
    alphaType: image.AlphaType.UNPREMUL,
    editable: scale !== 1
  });
  try {
    if (scale !== 1) {
      await pixels.scale(scale, scale);
    }
    const file = await fileIo.open(path, fileIo.OpenMode.READ_WRITE | fileIo.OpenMode.CREATE | fileIo.OpenMode.TRUNC);
    try {
      const packer = image.createImagePacker();
      try {
        await packer.packToFile(pixels, file.fd, { format: 'image/jpeg', quality: 95 });
      } finally {
        await packer.release();
      }
    } finally {
      await fileIo.close(file);
    }
  } finally {
    await pixels.release();
  }
}

export async function createJpegFixtures(directory: string): Promise<void> {
  await createJpeg(`${directory}/standard.jpg`, 1600, 1200);
  await fileIo.copyFile(`${directory}/standard.jpg`, `${directory}/standard-copy.jpg`);
  await createJpeg(`${directory}/${LONG_JPEG}`, 1440, 5760, true);
}

export async function createCameraFixtures(directory: string): Promise<void> {
  // Scale in ImageKit to avoid allocating a second 6000 × 4000 RGBA buffer in ArkTS.
  const path = `${directory}/camera-24mp.jpg`;
  await createJpeg(path, 1500, 1000, false, 4);
  await fileIo.copyFile(path, `${directory}/camera-24mp-copy.jpg`);
}
