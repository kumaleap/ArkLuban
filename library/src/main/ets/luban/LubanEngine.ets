import { image } from '@kit.ImageKit';
import { fileIo } from '@kit.CoreFileKit';
import { CompressCopyReason, CompressFormat, CompressResult, CompressionTarget } from './LubanTypes';
import { LubanUtils } from './LubanUtils';
import { LogUtil } from './LogUtil';
import { CompressionCalculator } from './CompressionCalculator';
import { Compressor } from './Compressor';
import { ImageLoader } from './ImageLoader';
import { EncodedOutput, LubanBatchOutputs, LubanOutput, OutputSource } from './LubanOutput';
import { DecodedPixelBudget, ReleaseDecodedPixels } from './DecodedPixelBudget';

interface CompressionInput {
  file: fileIo.File;
  stat: fileIo.Stat;
  source: image.ImageSource;
  target: CompressionTarget;
  originalDimensions: image.Size;
  mimeType: string;
  copyReason?: CompressCopyReason;
  pixelMap?: image.PixelMap;
  releaseDecodedPixels?: ReleaseDecodedPixels;
}

export class LubanEngine {
  private static readonly TAG = 'LubanEngine';

  static async compressSingle(
    sourcePath: string,
    targetPath: string,
    focusAlpha: boolean = false,
    ignoreBy: number = 100,
    quality?: number,
    batch?: Set<string> | LubanBatchOutputs
  ): Promise<CompressResult> {
    let input: CompressionInput | undefined;
    let tempPath: string | undefined;
    try {
      const sourceIsUri = LubanUtils.isUri(sourcePath);
      const fileName = targetPath.substring(targetPath.lastIndexOf('/') + 1);
      if (!fileName.trim() || fileName === '.' || fileName === '..' || LubanUtils.isUri(targetPath)) {
        throw new Error('压缩目标必须是应用可写的普通文件路径');
      }
      if (sourcePath === targetPath) {
        throw new Error('压缩目标与原图是同一个文件');
      }

      let originalInode: bigint | undefined;
      const decodedBudget = batch instanceof LubanBatchOutputs ? batch.decodedPixelBudget : undefined;
      const sourceFile = await fileIo.open(sourcePath, fileIo.OpenMode.READ_ONLY);
      try {
        input = await LubanEngine.readInput(sourceFile, ignoreBy, decodedBudget, sourceIsUri, (inode: bigint): void => {
          originalInode = inode;
        });
      } catch (error) {
        if (!sourceIsUri) {
          throw error as Error;
        }
        try {
          tempPath = await LubanUtils.createTempCopy(sourcePath);
          const tempFile = await fileIo.open(tempPath, fileIo.OpenMode.READ_ONLY);
          input = await LubanEngine.readInput(tempFile, ignoreBy, decodedBudget);
        } catch (fallbackError) {
          LogUtil.warn(LubanEngine.TAG, '读取 URI 临时副本失败', fallbackError);
          throw error as Error;
        }
      }

      let encoded: EncodedOutput | undefined;
      const format = LubanEngine.getCompressFormat(sourcePath, focusAlpha, input.mimeType);
      const pixelMap = input.pixelMap;
      let decodedDimensions: image.Size | undefined;
      if (pixelMap !== undefined) {
        try {
          decodedDimensions = pixelMap.getImageInfoSync().size;
        } catch (error) {
          LogUtil.warn(LubanEngine.TAG, '无法读取输出位图的像素尺寸', error);
        }
      }
      if (pixelMap !== undefined && format === CompressFormat.PNG && Compressor.shouldPackPngToFile(pixelMap)) {
        const decodedInput = input;
        encoded = async (fd: number): Promise<void> => {
          try {
            await Compressor.packPngToFile(pixelMap, fd, quality);
          } finally {
            await LubanEngine.releasePixelMap(decodedInput);
          }
        };
      } else if (pixelMap !== undefined) {
        try {
          const data = await Compressor.compress(pixelMap, format, input.target, quality);
          if (data.byteLength === 0) {
            throw new Error('图片编码未生成数据');
          }
          if (data.byteLength < input.stat.size) {
            encoded = data;
          }
        } finally {
          await LubanEngine.releasePixelMap(input);
        }
      }

      const sourceExtension = LubanUtils.getExtensionByMime(
        input.mimeType, LubanUtils.getFileExtension(sourcePath) || 'img');
      const extension = encoded === undefined ? sourceExtension : LubanUtils.getExtensionByMime(format);
      const filePath = LubanEngine.resolveTargetPath(targetPath, extension);
      if (filePath !== targetPath) {
        await LubanOutput.statTargetFile(targetPath);
      }
      const outputSource: OutputSource = {
        fd: input.file.fd,
        size: input.stat.size,
        inode: originalInode ?? input.stat.ino,
        isUri: sourceIsUri && tempPath === undefined,
        isJpeg: sourceExtension === 'jpg' || sourceExtension === 'jpeg'
      };
      const compressedSize = await LubanOutput.save(filePath, outputSource, encoded, batch);
      // Both encoders publish their candidate only when it is smaller than the original.
      const copied = compressedSize === input.stat.size;
      const outputDimensions = copied ? input.originalDimensions : decodedDimensions;
      const originalMimeType = input.mimeType || undefined;
      return {
        success: true,
        sourcePath: sourcePath,
        filePath: filePath,
        originalSize: input.stat.size,
        compressedSize: compressedSize,
        originalWidth: input.originalDimensions.width,
        originalHeight: input.originalDimensions.height,
        outputWidth: outputDimensions?.width,
        outputHeight: outputDimensions?.height,
        originalMimeType: originalMimeType,
        outputMimeType: copied ? originalMimeType : format,
        copyReason: copied ? input.copyReason ?? 'encodedNotSmaller' : undefined
      };
    } catch (error) {
      const failure = error as Error;
      LogUtil.error(LubanEngine.TAG, `压缩失败: ${failure.message}`);
      return { success: false, sourcePath: sourcePath, error: failure };
    } finally {
      if (input !== undefined) {
        await LubanEngine.releasePixelMap(input);
        await LubanEngine.closeInput(input.file, input.source);
      }
      if (tempPath !== undefined) {
        await LubanUtils.releaseTempCopy(tempPath);
      }
    }
  }

  private static async readInput(
    file: fileIo.File,
    ignoreBy: number,
    decodedBudget?: DecodedPixelBudget,
    isUri: boolean = false,
    recordInode?: (inode: bigint) => void
  ): Promise<CompressionInput> {
    let source: image.ImageSource | undefined;
    let releaseDecodedPixels: ReleaseDecodedPixels | undefined;
    try {
      const fd = file.fd;
      const stat = await fileIo.stat(fd);
      if (!stat.isFile()) {
        throw new Error('输入不是可定位的图片文件');
      }
      recordInode?.(stat.ino);
      if (stat.size <= 0) {
        throw new Error('无法读取图片文件大小');
      }
      if (isUri) {
        fileIo.lseek(fd, 0, fileIo.WhenceType.SEEK_SET);
      }

      source = image.createImageSource(fd);
      const info = await ImageLoader.getImageInfo(source);
      const target = CompressionCalculator.calculateTarget(info.size.width, info.size.height);
      if (target.width <= 0 || target.height <= 0) {
        throw new Error('无效的图片尺寸');
      }

      const threshold = Number.isFinite(ignoreBy) ? Math.max(0, ignoreBy) : 100;
      const targetPixels = target.width * target.height;
      let copyReason: CompressCopyReason | undefined;
      if (stat.size < threshold * 1024) {
        copyReason = 'belowSizeThreshold';
      } else if (targetPixels < 320000) {
        copyReason = 'belowPixelThreshold';
      }

      let pixelMap: image.PixelMap | undefined;
      if (copyReason === undefined) {
        if (decodedBudget !== undefined) {
          releaseDecodedPixels = await decodedBudget.reserve(targetPixels * 4);
        }
        pixelMap = (await ImageLoader.load(source, target, info)).pixelMap;
      }
      return {
        file: file,
        stat: stat,
        source: source,
        target: target,
        originalDimensions: info.size,
        mimeType: info.mimeType || '',
        copyReason: copyReason,
        pixelMap: pixelMap,
        releaseDecodedPixels: releaseDecodedPixels
      };
    } catch (error) {
      try {
        await LubanEngine.closeInput(file, source);
      } finally {
        releaseDecodedPixels?.();
      }
      throw error as Error;
    }
  }

  private static async closeInput(file: fileIo.File, source?: image.ImageSource): Promise<void> {
    try {
      await source?.release();
    } catch (error) {
      LogUtil.warn(LubanEngine.TAG, '释放 ImageSource 失败', error);
    } finally {
      try {
        await fileIo.close(file);
      } catch (error) {
        LogUtil.warn(LubanEngine.TAG, '关闭源图文件失败', error);
      }
    }
  }

  private static async releasePixelMap(input: CompressionInput): Promise<void> {
    const pixelMap = input.pixelMap;
    const releaseDecodedPixels = input.releaseDecodedPixels;
    input.pixelMap = undefined;
    input.releaseDecodedPixels = undefined;
    try {
      if (pixelMap !== undefined) {
        await pixelMap.release();
      }
    } catch (error) {
      LogUtil.warn(LubanEngine.TAG, '释放 PixelMap 失败', error);
    } finally {
      releaseDecodedPixels?.();
    }
  }

  static getCompressFormat(sourcePath: string, focusAlpha: boolean, mimeType?: string): string {
    const extension = mimeType
      ? LubanUtils.getExtensionByMime(mimeType, '')
      : LubanUtils.getFileExtension(sourcePath);
    if (focusAlpha && (extension === 'png' || extension === 'webp')) {
      return extension === 'webp' ? CompressFormat.WEBP : CompressFormat.PNG;
    }
    return CompressFormat.JPEG;
  }

  static getOutputExtension(sourcePath: string, focusAlpha: boolean): string {
    return LubanUtils.getExtensionByMime(LubanEngine.getCompressFormat(sourcePath, focusAlpha));
  }

  private static resolveTargetPath(targetPath: string, extension: string): string {
    const current = LubanUtils.getFileExtension(targetPath);
    if (current === extension || (extension === 'jpg' && current === 'jpeg')) {
      return targetPath;
    }
    return LubanUtils.replaceFileExtension(targetPath, extension);
  }

  static generateCompressedFileName(originalPath: string, targetDir: string, customName?: string): string {
    const fileName = customName || LubanUtils.generateOutputFileName(originalPath, 'jpg');
    const directory = targetDir.endsWith('/') ? targetDir : `${targetDir}/`;
    return `${directory}${fileName}`;
  }
}
