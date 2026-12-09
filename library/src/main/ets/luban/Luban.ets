/**
 * Luban 图片压缩主类
 * 提供链式调用 API，仿照 Android 版本的使用方式
 */

import { DecodedPixelBudget } from './DecodedPixelBudget';
import { LubanEngine } from './LubanEngine';
import { LubanBatchOutputs, LubanOutput } from './LubanOutput';
import { LubanUtils } from './LubanUtils';
import {
  CompressionPredicate,
  CompressConfig,
  CompressResult,
  CompressOptions,
  RenameCallback
} from './LubanTypes';
import { LogUtil } from './LogUtil';

/**
 * Luban 压缩器构建类
 */
export class LubanBuilder {
  private config: CompressConfig;
  private decodedBudgetBytes?: number;

  constructor(paths: string | string[]) {
    this.config = {
      paths: Array.isArray(paths) ? paths.slice() : [paths],
      ignoreBy: 100, // 默认 100KB
      focusAlpha: false, // 默认不保留透明通道
      targetDir: '',
      maxConcurrency: 3
    };
  }

  /**
   * 设置压缩条件过滤器
   * @param predicate 过滤条件
   * @returns 构建器实例
   */
  filter(predicate: CompressionPredicate): LubanBuilder {
    this.config.filter = predicate;
    return this;
  }

  /**
   * 设置忽略压缩的文件大小阈值
   * @param sizeInKB 文件大小阈值（KB）
   * @returns 构建器实例
   */
  ignoreBy(sizeInKB: number): LubanBuilder {
    this.config.ignoreBy = sizeInKB;
    return this;
  }

  /**
   * 设置是否保留透明通道
   * @param focusAlpha 是否保留透明通道
   * @returns 构建器实例
   */
  setFocusAlpha(focusAlpha: boolean): LubanBuilder {
    this.config.focusAlpha = focusAlpha;
    return this;
  }

  /**
   * 设置 JPEG 压缩质量，建议 5-95。值越高越清晰，文件也越大。
   * @param quality JPEG 质量
   * @returns 构建器实例
   */
  setQuality(quality: number): LubanBuilder {
    this.config.quality = quality;
    return this;
  }

  /**
   * 设置目标目录
   * @param targetDir 目标目录路径
   * @returns 构建器实例
   */
  setTargetDir(targetDir: string): LubanBuilder {
    this.config.targetDir = targetDir;
    return this;
  }

  /**
   * 设置批量压缩最大并发数
   * @param count 并发数量，最小为 1
   * @returns 构建器实例
   */
  setMaxConcurrency(count: number): LubanBuilder {
    this.config.maxConcurrency = Number.isFinite(count) ? Math.max(1, Math.floor(count)) : 3;
    return this;
  }

  /**
   * 按目标像素数控制单批同时解码的位图占用。传入 0 可关闭预算。
   * @param mebibytes 解码位图的估算预算（MiB）
   * @returns 构建器实例
   */
  setDecodeMemoryBudget(mebibytes: number): LubanBuilder {
    const bytes = Math.floor(mebibytes * 1024 * 1024);
    this.decodedBudgetBytes = Number.isSafeInteger(bytes) && bytes > 0 ? bytes : undefined;
    return this;
  }

  /**
   * 设置压缩开始回调函数
   * @param callback 开始压缩时的回调函数
   * @returns 构建器实例
   */
  setOnStart(callback: () => void): LubanBuilder {
    this.config.onStart = callback;
    return this;
  }

  /**
   * 设置压缩成功回调函数
   * @param callback 压缩成功时的回调函数
   * @returns 构建器实例
   */
  setOnSuccess(callback: (filePath: string) => void): LubanBuilder {
    this.config.onSuccess = callback;
    return this;
  }

  /**
   * 设置压缩错误回调函数
   * @param callback 压缩出错时的回调函数
   * @returns 构建器实例
   */
  setOnError(callback: (error: Error) => void): LubanBuilder {
    this.config.onError = callback;
    return this;
  }

  /**
   * 设置重命名回调函数
   * @param callback 重命名回调函数
   * @returns 构建器实例
   */
  setOnRename(callback: RenameCallback): LubanBuilder {
    this.config.onRename = callback;
    return this;
  }

  // 为新 API 提供更简洁的别名方法
  /**
   * 设置压缩开始回调函数（别名）
   * @param callback 开始压缩时的回调函数
   * @returns 构建器实例
   */
  onStart(callback: () => void): LubanBuilder {
    return this.setOnStart(callback);
  }

  /**
   * 设置压缩成功回调函数（别名）
   * @param callback 压缩成功时的回调函数
   * @returns 构建器实例
   */
  onSuccess(callback: (filePath: string) => void): LubanBuilder {
    return this.setOnSuccess(callback);
  }

  /**
   * 设置压缩错误回调函数（别名）
   * @param callback 压缩出错时的回调函数
   * @returns 构建器实例
   */
  onError(callback: (error: Error) => void): LubanBuilder {
    return this.setOnError(callback);
  }

  /**
   * 设置重命名回调函数（别名）
   * @param callback 重命名回调函数
   * @returns 构建器实例
   */
  onRename(callback: RenameCallback): LubanBuilder {
    return this.setOnRename(callback);
  }

  /**
   * 启动异步压缩，并按输入顺序派发结果。
   */
  async launch(): Promise<void> {
    const onStart = this.config.onStart;
    const onSuccess = this.config.onSuccess;
    const onError = this.config.onError;
    onStart?.();
    let results: CompressResult[];
    try {
      results = await this.getResults();
    } catch (error) {
      LogUtil.error('压缩流程失败', error);
      onError?.(error as Error);
      return;
    }
    if (results.length === 0) {
      onError?.(new Error('没有需要压缩的文件'));
      return;
    }

    for (const result of results) {
      if (result.success && result.filePath !== undefined) {
        try {
          onSuccess?.(result.filePath);
        } catch (error) {
          LogUtil.error('压缩成功回调执行失败', error);
          onError?.(error as Error);
        }
      } else {
        onError?.(result.error ?? new Error('压缩失败'));
      }
    }
  }

  /**
   * 获取成功输出路径，任何输入失败时抛出该错误。
   */
  async get(): Promise<string[]> {
    const results = await this.getResults();
    const paths: string[] = [];
    for (const result of results) {
      if (!result.success || result.filePath === undefined) {
        throw result.error ?? new Error('压缩失败');
      }
      paths.push(result.filePath);
    }
    return paths;
  }

  /**
   * 按输入顺序返回通过过滤器的每张图片的结果。
   */
  async getResults(): Promise<CompressResult[]> {
    const filter = this.config.filter;
    const paths = filter === undefined ? this.config.paths : this.config.paths.filter(filter);
    if (paths.length === 0) {
      return [];
    }

    const focusAlpha = this.config.focusAlpha;
    const ignoreBy = this.config.ignoreBy;
    const quality = this.config.quality;
    const onRename = this.config.onRename;
    const count = Math.min(this.config.maxConcurrency ?? 3, paths.length);
    const decodedBudget = this.decodedBudgetBytes !== undefined && count > 1
      ? new DecodedPixelBudget(this.decodedBudgetBytes) : undefined;
    let targetDir: string;
    try {
      targetDir = this.config.targetDir || LubanUtils.getDefaultOutputDir();
      await LubanOutput.ensureDirectory(targetDir);
    } catch (error) {
      return paths.map((sourcePath: string): CompressResult => {
        return { success: false, sourcePath: sourcePath, error: error as Error };
      });
    }

    const outputs = new LubanBatchOutputs(this.config.paths, count, decodedBudget);
    const results: CompressResult[] = new Array<CompressResult>(paths.length);
    let nextIndex = 0;
    const worker = async (): Promise<void> => {
      while (nextIndex < paths.length) {
        const index = nextIndex++;
        const sourcePath = paths[index];
        try {
          const customName = onRename?.(sourcePath);
          if (customName !== undefined &&
            (!customName.trim() || customName === '.' || customName === '..' || customName.includes('/'))) {
            throw new Error('onRename 必须返回文件名');
          }
          const targetPath = LubanEngine.generateCompressedFileName(sourcePath, targetDir, customName);
          results[index] = await LubanEngine.compressSingle(sourcePath, targetPath, focusAlpha, ignoreBy, quality,
            outputs);
        } catch (error) {
          results[index] = { success: false, sourcePath: sourcePath, error: error as Error };
        }
      }
    };

    const workers: Promise<void>[] = [];
    for (let index = 0; index < count; index++) {
      workers.push(worker());
    }
    await Promise.all(workers);
    return results;
  }
}

export class Luban {
  static with(paths: string | string[]): LubanBuilder {
    return new LubanBuilder(paths);
  }

  /**
   * 快速压缩单张图片。结果中的 filePath 是实际写入的路径。
   */
  static async compress(
    sourcePath: string,
    targetPath?: string,
    options?: CompressOptions
  ): Promise<CompressResult> {
    try {
      if (targetPath && LubanUtils.isUri(targetPath)) {
        throw new Error('压缩目标必须是应用可写的普通文件路径');
      }
      let targetDir: string;
      let fileName: string | undefined;
      const slashIndex = targetPath?.lastIndexOf('/') ?? -1;
      if (targetPath && slashIndex >= 0) {
        targetDir = targetPath.substring(0, slashIndex) || '/';
        fileName = targetPath.substring(slashIndex + 1);
      } else {
        targetDir = LubanUtils.getCacheDirPath('luban');
        fileName = targetPath || undefined;
      }
      if (fileName !== undefined && (!fileName.trim() || fileName === '.' || fileName === '..')) {
        throw new Error('压缩目标必须是文件路径');
      }

      await LubanOutput.ensureDirectory(targetDir);
      const finalTargetPath = LubanEngine.generateCompressedFileName(sourcePath, targetDir, fileName);
      return await LubanEngine.compressSingle(
        sourcePath, finalTargetPath, options?.focusAlpha, options?.ignoreBy, options?.quality);
    } catch (error) {
      return { success: false, sourcePath: sourcePath, error: error as Error };
    }
  }
}
