import { image } from '@kit.ImageKit';
import { CompressFormat, CompressionTarget } from './LubanTypes';
import { LogUtil } from './LogUtil';

/**
 * ImagePacker 压缩策略，迁移 Android 当前非长图固定质量和长图目标体积搜索行为。
 */
export class Compressor {
  private static readonly TAG = 'Compressor';
  private static readonly DEFAULT_JPEG_QUALITY: number = 60;
  private static readonly LOW_QUALITY: number = 5;
  private static readonly HIGH_QUALITY: number = 95;
  private static readonly DEFAULT_PNG_BUFFER_BYTES: number = 25 * 1024 * 1024;
  private static readonly MAX_PACKING_BUFFER_BYTES: number = 0xFFFFFFFF;

  static shouldPackPngToFile(pixelMap: image.PixelMap): boolean {
    return Compressor.getPngBufferBound(pixelMap) > Compressor.DEFAULT_PNG_BUFFER_BYTES;
  }

  static async packPngToFile(pixelMap: image.PixelMap, fd: number, fixedQuality?: number): Promise<void> {
    const options: image.PackingOption = {
      format: CompressFormat.PNG,
      quality: fixedQuality === undefined ? Compressor.HIGH_QUALITY : Compressor.normalizeQuality(fixedQuality)
    };
    await Compressor.withPacker<void>((packer: image.ImagePacker): Promise<void> => {
      return packer.packToFile(pixelMap, fd, options);
    });
  }

  static async compress(
    pixelMap: image.PixelMap,
    format: string,
    target: CompressionTarget,
    fixedQuality?: number,
    onEncode?: () => void
  ): Promise<ArrayBuffer> {
    const quality = fixedQuality !== undefined ? Compressor.normalizeQuality(fixedQuality) : undefined;

    if (format !== CompressFormat.JPEG) {
      return await Compressor.packWithQuality(pixelMap, format, quality ?? Compressor.HIGH_QUALITY, onEncode);
    }

    if (quality !== undefined) {
      return await Compressor.packWithQuality(pixelMap, format, quality, onEncode);
    }

    if (!target.isLongImage || target.targetSizeKb === undefined) {
      return await Compressor.packWithQuality(pixelMap, format, Compressor.DEFAULT_JPEG_QUALITY, onEncode);
    }

    const targetSizeBytes = target.targetSizeKb * 1024;
    const testResult = await Compressor.packWithQuality(pixelMap, format, Compressor.HIGH_QUALITY, onEncode);
    if (testResult.byteLength <= targetSizeBytes) {
      return testResult;
    }

    let currentLow = Compressor.LOW_QUALITY + 1;
    let currentHigh = Compressor.HIGH_QUALITY - 1;
    let bestData: ArrayBuffer | undefined = undefined;

    while (currentLow <= currentHigh) {
      const mid = Math.floor((currentLow + currentHigh) / 2);
      const compressed = await Compressor.packWithQuality(pixelMap, format, mid, onEncode);
      if (compressed.byteLength <= targetSizeBytes) {
        bestData = compressed;
        currentLow = mid + 1;
      } else {
        currentHigh = mid - 1;
      }
    }

    if (bestData !== undefined) {
      return bestData;
    }

    return await Compressor.packWithQuality(pixelMap, format, Compressor.LOW_QUALITY, onEncode);
  }

  private static async packWithQuality(
    pixelMap: image.PixelMap,
    format: string,
    quality: number,
    onEncode?: () => void
  ): Promise<ArrayBuffer> {
    return await Compressor.withPacker<ArrayBuffer>((packer: image.ImagePacker): Promise<ArrayBuffer> => {
      const packOpts: image.PackingOption = {
        format: format,
        quality: quality
      };
      if (format === CompressFormat.PNG) {
        const bound = Compressor.getPngBufferBound(pixelMap);
        if (bound > Compressor.MAX_PACKING_BUFFER_BYTES) {
          throw new Error('PNG 编码缓冲区超过系统限制');
        }
        if (bound > Compressor.DEFAULT_PNG_BUFFER_BYTES) {
          packOpts.bufferSize = bound;
        }
      }
      // 使用 API 12 支持的编码接口。
      onEncode?.();
      return packer.packing(pixelMap, packOpts);
    });
  }

  private static async withPacker<T>(encode: (packer: image.ImagePacker) => Promise<T>): Promise<T> {
    const packer = image.createImagePacker();
    try {
      return await encode(packer);
    } catch (error) {
      const message = typeof error === 'string' ? error : (error as Error).message;
      throw new Error(`图片编码失败: ${message}`);
    } finally {
      try {
        await packer.release();
      } catch (releaseError) {
        LogUtil.warn(Compressor.TAG, `释放 ImagePacker 失败: ${(releaseError as Error).message}`);
      }
    }
  }

  private static getPngBufferBound(pixelMap: image.PixelMap): number {
    const size = pixelMap.getImageInfoSync().size;
    const pixelBytes = Math.max(pixelMap.getPixelBytesNumber(), size.width * size.height * 4);
    // 每行包含一个过滤器字节，再为 zlib 数据、PNG 块头和元数据预留空间。
    const filteredBytes = pixelBytes + size.height;
    const deflatedBytes = filteredBytes + Math.floor(filteredBytes / 4096) +
      Math.floor(filteredBytes / 16384) + Math.floor(filteredBytes / 33554432) + 13;
    return deflatedBytes + Math.ceil(deflatedBytes / 8192) * 12 + 64 * 1024;
  }

  private static normalizeQuality(quality: number): number {
    if (!Number.isFinite(quality)) {
      return Compressor.DEFAULT_JPEG_QUALITY;
    }

    return Math.min(Compressor.HIGH_QUALITY, Math.max(Compressor.LOW_QUALITY, Math.floor(quality)));
  }
}
