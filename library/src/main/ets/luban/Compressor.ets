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

  static async compress(
    pixelMap: image.PixelMap,
    format: string,
    target: CompressionTarget,
    fixedQuality?: number
  ): Promise<ArrayBuffer> {
    const quality = fixedQuality !== undefined ? Compressor.normalizeQuality(fixedQuality) : undefined;

    if (format !== CompressFormat.JPEG) {
      return await Compressor.packWithQuality(pixelMap, format, quality ?? Compressor.HIGH_QUALITY);
    }

    if (quality !== undefined) {
      return await Compressor.packWithQuality(pixelMap, format, quality);
    }

    if (!target.isLongImage || target.targetSizeKb === undefined) {
      return await Compressor.packWithQuality(pixelMap, format, Compressor.DEFAULT_JPEG_QUALITY);
    }

    const targetSizeBytes = target.targetSizeKb * 1024;
    const testResult = await Compressor.packWithQuality(pixelMap, format, Compressor.HIGH_QUALITY);
    if (testResult.byteLength <= targetSizeBytes) {
      return testResult;
    }

    let currentLow = Compressor.LOW_QUALITY + 1;
    let currentHigh = Compressor.HIGH_QUALITY - 1;
    let bestData: ArrayBuffer | undefined = undefined;

    while (currentLow <= currentHigh) {
      const mid = Math.floor((currentLow + currentHigh) / 2);
      const compressed = await Compressor.packWithQuality(pixelMap, format, mid);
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

    return await Compressor.packWithQuality(pixelMap, format, Compressor.LOW_QUALITY);
  }

  private static async packWithQuality(pixelMap: image.PixelMap, format: string, quality: number): Promise<ArrayBuffer> {
    const imagePackerApi = image.createImagePacker();
    try {
      const packOpts: image.PackingOption = {
        format: format,
        quality: quality
      };
      // 使用 API 12 支持的编码接口。
      return await imagePackerApi.packing(pixelMap, packOpts);
    } catch (error) {
      const message = typeof error === 'string' ? error : (error as Error).message;
      throw new Error(`图片编码失败: ${message}`);
    } finally {
      try {
        await imagePackerApi.release();
      } catch (releaseError) {
        LogUtil.warn(Compressor.TAG, `释放 ImagePacker 失败: ${(releaseError as Error).message}`);
      }
    }
  }

  private static normalizeQuality(quality: number): number {
    if (!Number.isFinite(quality)) {
      return Compressor.DEFAULT_JPEG_QUALITY;
    }

    return Math.min(Compressor.HIGH_QUALITY, Math.max(Compressor.LOW_QUALITY, Math.floor(quality)));
  }
}
