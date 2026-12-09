/**
 * Luban 工具类
 * 提供文件检查、格式判断等实用功能
 */

import { fileIo } from '@kit.CoreFileKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { LogUtil } from './LogUtil';
import { copyContents } from './LubanFileIO';
import { FilterCollection, CompressionPredicate, LubanContext, PreprocessedImageFile } from './LubanTypes';

/**
 * Luban 工具类
 */
export class LubanUtils {
  private static appContext: LubanContext | undefined = undefined;
  private static readonly activeTempCopies: Map<string, string> = new Map<string, string>();

  /**
   * 注入应用 Context，避免库内部依赖已废弃的全局 getContext。
   */
  static setContext(context: LubanContext): void {
    LubanUtils.appContext = context;
  }

  static getContext(): LubanContext {
    if (LubanUtils.appContext !== undefined) {
      return LubanUtils.appContext;
    }

    throw new Error('LubanContext 未初始化，请在应用启动时调用 LubanUtils.setContext(this.context)');
  }

  /**
   * 支持的图片格式
   */
  private static readonly SUPPORTED_FORMATS = [
    'jpg', 'jpeg', 'png', 'webp', 'bmp', 'gif'
  ];

  /**
   * @deprecated 此方法已废弃，请使用 preprocessImageFile 方法
   * 检测并转换 URI 路径
   * 处理鸿蒙系统中的 file:// URI
   * @param uriOrPath URI 或普通路径
   * @returns 转换后的文件路径
   */
  static resolveFilePath(uriOrPath: string): string {
    LogUtil.warn('⚠️ resolveFilePath 方法已废弃，建议使用 preprocessImageFile 方法');
    
    if (!uriOrPath) {
      throw new Error('路径或URI不能为空');
    }

    // 如果不是 URI，直接返回原路径
    if (!LubanUtils.isUri(uriOrPath)) {
      return uriOrPath;
    }

    // 对于 URI，抛出错误提示使用正确的方法
    throw new Error('URI 需要使用 preprocessImageFile 方法进行预处理，不能直接转换路径');
  }

  /**
   * 检查是否为 URI 格式
   * @param path 路径字符串
   * @returns 是否为 URI
   */
  static isUri(path: string): boolean {
    if (!path) {
      return false;
    }
    return path.startsWith('file://') || path.startsWith('content://') || path.startsWith('datashare://');
  }

  /**
   * 检查文件是否为支持的图片格式
   * @param filePath 文件路径或URI
   * @returns 是否为支持的图片格式
   */
  static isImage(filePath: string): boolean {
    if (!filePath) {
      return false;
    }

    const extension = LubanUtils.getFileExtension(filePath);
    return LubanUtils.SUPPORTED_FORMATS.includes(extension);
  }

  /**
   * 获取文件扩展名
   * @param filePath 文件路径
   * @returns 文件扩展名（小写）
   */
  static getFileExtension(filePath: string): string {
    const fileName = LubanUtils.getFileName(filePath);
    const dotIndex = fileName.lastIndexOf('.');

    if (dotIndex <= 0 || dotIndex === fileName.length - 1) {
      return '';
    }

    return fileName.substring(dotIndex + 1).toLowerCase();
  }

  /**
   * 获取文件名（不包含扩展名）
   * @param filePath 文件路径
   * @returns 文件名
   */
  static getFileNameWithoutExtension(filePath: string): string {
    const fileName = LubanUtils.getFileName(filePath);
    const dotIndex = fileName.lastIndexOf('.');

    if (dotIndex <= 0) {
      return fileName || 'compressed';
    }

    return fileName.substring(0, dotIndex);
  }

  private static getFileName(filePath: string): string {
    if (LubanUtils.isUri(filePath)) {
      const uriPath = LubanUtils.stripQueryAndFragment(filePath);
      const authorityStart = uriPath.indexOf('://') + 3;
      const lastSlash = uriPath.lastIndexOf('/');
      return lastSlash >= authorityStart ? uriPath.substring(lastSlash + 1) : '';
    }

    return filePath.substring(filePath.lastIndexOf('/') + 1);
  }

  /**
   * 移除 URI 查询参数和 fragment，便于解析扩展名和文件名
   */
  static stripQueryAndFragment(filePath: string): string {
    const queryIndex = filePath.indexOf('?');
    const fragmentIndex = filePath.indexOf('#');
    let endIndex = filePath.length;

    if (queryIndex !== -1) {
      endIndex = Math.min(endIndex, queryIndex);
    }
    if (fragmentIndex !== -1) {
      endIndex = Math.min(endIndex, fragmentIndex);
    }

    return filePath.substring(0, endIndex);
  }

  /**
   * 根据 MIME 格式获取推荐文件扩展名
   */
  static getExtensionByMime(format: string, fallback: string = 'jpg'): string {
    const mime = format.split(';')[0].trim().toLowerCase();
    switch (mime) {
      case 'image/jpeg':
      case 'image/jpg':
      case 'image/pjpeg':
        return 'jpg';
      case 'image/png':
      case 'image/x-png':
      case 'image/apng':
        return 'png';
      case 'image/webp':
        return 'webp';
      case 'image/gif':
        return 'gif';
      case 'image/bmp':
      case 'image/x-bmp':
      case 'image/x-ms-bmp':
        return 'bmp';
      case 'image/heif':
      case 'image/heif-sequence':
        return 'heif';
      case 'image/heic':
      case 'image/heic-sequence':
        return 'heic';
      case 'image/avif':
        return 'avif';
      case 'image/ico':
      case 'image/x-icon':
      case 'image/vnd.microsoft.icon':
        return 'ico';
      case 'image/tiff':
      case 'image/x-tiff':
        return 'tiff';
      case 'image/svg+xml':
        return 'svg';
      case 'image/dng':
      case 'image/x-adobe-dng':
        return 'dng';
      default:
        return fallback;
    }
  }

  /**
   * 替换文件扩展名
   */
  static replaceFileExtension(fileName: string, extension: string): string {
    const normalizedName = LubanUtils.isUri(fileName) ? LubanUtils.stripQueryAndFragment(fileName) : fileName;
    const baseNameStart = normalizedName.lastIndexOf('/') + 1;
    const dotIndex = normalizedName.lastIndexOf('.');

    if (dotIndex <= baseNameStart) {
      return `${normalizedName}.${extension}`;
    }

    return `${normalizedName.substring(0, dotIndex)}.${extension}`;
  }

  /**
   * 生成压缩输出文件名
   */
  static generateOutputFileName(originalPath: string, extension: string, prefix: string = 'luban'): string {
    const nameWithoutExt = LubanUtils.getFileNameWithoutExtension(originalPath);
    const timestamp = Date.now();
    const random = Math.floor(Math.random() * 10000);

    return `${nameWithoutExt}_${prefix}_${timestamp}_${random}.${extension}`;
  }

  /**
   * 获取文件大小（字节）- 支持 URI 和普通路径
   * @param filePath 文件路径或 URI
   * @returns 文件大小（字节）
   */
  static async getFileSizeInBytes(filePath: string): Promise<number> {
    try {
      if (!LubanUtils.isUri(filePath)) {
        return (await fileIo.stat(filePath)).size;
      }

      const file = await fileIo.open(filePath, fileIo.OpenMode.READ_ONLY);
      try {
        return (await fileIo.stat(file.fd)).size;
      } finally {
        await fileIo.close(file);
      }
    } catch (error) {
      LogUtil.error('获取文件大小失败:', error);
      return 0;
    }
  }

  /**
   * 获取文件大小（KB）- 支持 URI 和普通路径
   * @param filePath 文件路径或 URI
   * @returns 文件大小（KB）
   */
  static async getFileSizeInKB(filePath: string): Promise<number> {
    const sizeInBytes = await LubanUtils.getFileSizeInBytes(filePath);
    return Math.round(sizeInBytes / 1024);
  }

  /**
   * 获取文件大小（KB）- 同步版本，只支持普通文件路径，不支持 URI
   * @deprecated 建议使用异步版本 getFileSizeInKB
   * @param filePath 文件路径（不支持 URI）
   * @returns 文件大小（KB）
   */
  static getFileSizeInKBSync(filePath: string): number {
    try {
      // 检查是否为 URI
      if (LubanUtils.isUri(filePath)) {
        LogUtil.error('❌ getFileSizeInKBSync 不支持 URI，请使用异步版本 getFileSizeInKB');
        return 0;
      }

      const size = fileIo.statSync(filePath).size;
      return Math.round(size / 1024);
    } catch (error) {
      LogUtil.error('获取文件大小失败:', error);
      return 0;
    }
  }

  /**
   * 格式化文件大小
   * @param sizeInBytes 文件大小（字节）
   * @returns 格式化后的文件大小字符串
   */
  static formatFileSize(sizeInBytes: number): string {
    if (sizeInBytes < 1024) {
      return `${sizeInBytes} B`;
    } else if (sizeInBytes < 1024 * 1024) {
      return `${Math.round(sizeInBytes / 1024)} KB`;
    } else {
      return `${Math.round(sizeInBytes / (1024 * 1024) * 100) / 100} MB`;
    }
  }

  /**
   * 检查文件是否存在
   * 注意：此方法只支持普通文件路径，不支持 URI
   * @param filePath 文件路径（不支持 URI）
   * @returns 文件是否存在
   */
  static fileExists(filePath: string): boolean {
    try {
      // 检查是否为 URI
      if (LubanUtils.isUri(filePath)) {
        LogUtil.error('❌ fileExists 不支持 URI，请先使用 preprocessImageFile 预处理');
        return false;
      }

      return fileIo.accessSync(filePath);
    } catch (error) {
      return false;
    }
  }

  /**
   * 确保目录存在
   * @param dirPath 目录路径
   * @returns 是否成功创建或已存在
   */
  static ensureDirectoryExists(dirPath: string): boolean {
    try {
      if (!fileIo.accessSync(dirPath)) {
        fileIo.mkdirSync(dirPath, true);
      }
      return true;
    } catch (error) {
      LogUtil.error('创建目录失败:', error);
      return false;
    }
  }

  /**
   * 删除文件
   * @param filePath 文件路径
   * @returns 是否删除成功
   */
  static deleteFile(filePath: string): boolean {
    try {
      if (fileIo.accessSync(filePath)) {
        fileIo.unlinkSync(filePath);
        return true;
      }
      return false;
    } catch (error) {
      LogUtil.error('删除文件失败:', error);
      return false;
    }
  }

  /**
   * 获取默认的压缩输出目录
   * @returns 默认输出目录路径（filesDir/luban/）
   */
  static getDefaultOutputDir(): string {
    const context = LubanUtils.getContext();
    const outputDir = context.getApplicationContext().filesDir + '/luban';

    try {
      if (!fileIo.accessSync(outputDir)) {
        fileIo.mkdirSync(outputDir, true);
      }
    } catch (error) {
      throw new Error(`无法创建默认输出目录: ${outputDir}`);
    }

    return outputDir;
  }

  /**
   * 生成唯一的文件名
   * @param originalPath 原文件路径
   * @param prefix 前缀（可选）
   * @returns 唯一的文件名
   */
  static generateUniqueFileName(originalPath: string, prefix: string = 'luban'): string {
    return LubanUtils.generateOutputFileName(originalPath, 'jpg', prefix);
  }

  /**
   * 计算压缩比
   * @param originalSize 原文件大小
   * @param compressedSize 压缩后文件大小
   * @returns 压缩比百分比
   */
  static calculateCompressionRatio(originalSize: number, compressedSize: number): number {
    if (originalSize === 0) {
      return 0;
    }

    const ratio = ((originalSize - compressedSize) / originalSize) * 100;
    return Math.round(ratio * 100) / 100;
  }

  /**
   * 预设的压缩过滤器
   */
  static readonly FILTERS: FilterCollection = {
    /**
     * 只压缩图片文件。没有扩展名的 URI 交给解码器验证。
     */
    IMAGES_ONLY: (path: string): boolean => {
      return LubanUtils.isImage(path) || (LubanUtils.isUri(path) &&
        LubanUtils.getFileName(path) !== '' && LubanUtils.getFileExtension(path) === '');
    },

    /**
     * 排除 GIF 文件
     */
    EXCLUDE_GIF: (path: string): boolean => {
      const extension = LubanUtils.getFileExtension(path);
      return LubanUtils.isImage(path) && extension !== 'gif';
    },

    /**
     * 只压缩大于指定大小的文件
     * @param minSizeKB 最小文件大小（KB）
     */
    MIN_SIZE: (minSizeKB: number): CompressionPredicate => {
      return (path: string): boolean => {
        if (LubanUtils.isUri(path)) {
          return true;
        }
        try {
          return fileIo.statSync(path).size > minSizeKB * 1024;
        } catch (error) {
          LogUtil.error('获取文件大小失败:', error);
          return false;
        }
      };
    },

    /**
     * 组合过滤器：只压缩图片且排除 GIF 且大于指定大小
     * @param minSizeKB 最小文件大小（KB）
     */
    DEFAULT: (minSizeKB: number = 100): CompressionPredicate => {
      return (path: string): boolean => {
        return LubanUtils.FILTERS.EXCLUDE_GIF(path) &&
          LubanUtils.FILTERS.MIN_SIZE(minSizeKB)(path);
      };
    }
  };

    /**
   * 获取临时目录下的文件夹路径或文件路径
   * @param dirPath 文件路径；支持完整路径和相对路径（download/wps/doc）；dirPath传空字符串表示根目录
   * @param fileName 文件名（test.text）；fileName传空字符串表示文件夹路径
   * @param blHap true：HAP级别文件路径、 false：App级别文件路径
   * @returns 临时目录路径
   */
  static getTempDirPath(dirPath: string = "", fileName: string = "", blHap: boolean = true): string {
    try {
      const context = LubanUtils.getContext();
      let filePath = blHap ? context.tempDir : context.getApplicationContext().tempDir; // 根目录

      if (dirPath && dirPath.trim() !== "") {
        if (LubanUtils.hasDirPath(dirPath)) { 
          // 路径中包含根目录，是完整路径
          filePath = dirPath;
        } else { 
          // 路径中不包含根目录，拼接成完整路径
          filePath = filePath + LubanUtils.separator + dirPath;
        }
        
        if (!fileIo.accessSync(filePath)) {
          fileIo.mkdirSync(filePath, true); // 如果文件夹不存在就创建
        }
      }
      
      if (fileName && fileName.trim() !== "") {
        filePath = filePath + LubanUtils.separator + fileName;
      }
      
      return filePath;
    } catch (error) {
      LogUtil.error('获取临时目录路径失败:', error);
      throw new Error(`获取临时目录失败: ${error}`);
    }
  }

  /**
   * 获取缓存目录下的文件夹路径或文件路径（保留用于缓存清理等功能）
   * @param dirPath 文件路径；支持完整路径和相对路径（download/wps/doc）；dirPath传空字符串表示根目录
   * @param fileName 文件名（test.text）；fileName传空字符串表示文件夹路径
   * @param blHap true：HAP级别文件路径、 false：App级别文件路径
   * @returns 缓存目录路径
   */
  static getCacheDirPath(dirPath: string = "", fileName: string = "", blHap: boolean = true): string {
    try {
      const context = LubanUtils.getContext();
      let filePath = blHap ? context.cacheDir : context.getApplicationContext().cacheDir; // 根目录

      if (dirPath && dirPath.trim() !== "") {
        if (LubanUtils.hasDirPath(dirPath)) { 
          // 路径中包含根目录，是完整路径
          filePath = dirPath;
        } else { 
          // 路径中不包含根目录，拼接成完整路径
          filePath = filePath + LubanUtils.separator + dirPath;
        }
        
        if (!fileIo.accessSync(filePath)) {
          fileIo.mkdirSync(filePath, true); // 如果文件夹不存在就创建
        }
      }
      
      if (fileName && fileName.trim() !== "") {
        filePath = filePath + LubanUtils.separator + fileName;
      }
      
      return filePath;
    } catch (error) {
      LogUtil.error('获取缓存目录路径失败:', error);
      throw new Error(`获取缓存目录失败: ${error}`);
    }
  }

  /**
   * 检查路径是否包含目录路径（是否为绝对路径）
   * @param path 路径字符串
   * @returns 是否包含目录路径
   */
  private static hasDirPath(path: string): boolean {
    return path.startsWith('/') || path.includes('://');
  }

  /**
   * 文件路径分隔符
   */
  private static readonly separator = '/';

  /**
   * 将受权限限制的文件复制到应用临时目录
   * 解决从相册选择图片权限有限的问题
   * @param srcFileUri 源文件 URI（如相册图片的 file:// URI）
   * @param targetDir 目标目录（可选，默认为 luban）
   * @returns 复制后的文件路径
   */
  static async copyToTemp(srcFileUri: string, targetDir: string = "luban"): Promise<string> {
    return await LubanUtils.copyTempFile(srcFileUri, targetDir, false);
  }

  /** @internal 持有压缩过程中的临时副本，直到引擎释放。 */
  static async createTempCopy(srcFileUri: string): Promise<string> {
    return await LubanUtils.copyTempFile(srcFileUri, 'luban', true);
  }

  /** @internal 关闭图片源后删除引擎持有的临时副本。 */
  static async releaseTempCopy(path: string): Promise<void> {
    const fileName = LubanUtils.getFileName(path);
    if (LubanUtils.activeTempCopies.get(fileName) !== path) {
      return;
    }

    try {
      await fileIo.unlink(path);
    } catch (error) {
      if ((error as BusinessError).code !== 13900002) {
        LogUtil.warn('删除压缩临时副本失败:', error);
      }
    } finally {
      LubanUtils.activeTempCopies.delete(fileName);
    }
  }

  private static async copyTempFile(srcFileUri: string, targetDir: string, protect: boolean): Promise<string> {
    let stagingDir: string | undefined;
    let stagingPath: string | undefined;
    let protectedName: string | undefined;
    try {
      let destinationDir = LubanUtils.getContext().tempDir;
      if (targetDir.trim() !== '') {
        destinationDir = LubanUtils.hasDirPath(targetDir) ? targetDir : `${destinationDir}/${targetDir}`;
        try {
          await fileIo.mkdir(destinationDir, true);
        } catch (error) {
          if ((error as BusinessError).code !== 13900015 || !(await fileIo.stat(destinationDir)).isDirectory()) {
            throw error as Error;
          }
        }
      }

      stagingDir = await fileIo.mkdtemp(`${destinationDir}/temp_XXXXXX`);
      stagingPath = `${stagingDir}/source`;
      const extension = LubanUtils.getFileExtension(srcFileUri) || 'tmp';
      const tempFilePath = `${stagingDir}.${extension}`;
      const source = await fileIo.open(srcFileUri, fileIo.OpenMode.READ_ONLY);
      try {
        const destination = await fileIo.open(stagingPath, fileIo.OpenMode.CREATE | fileIo.OpenMode.WRITE_ONLY);
        let copied = false;
        try {
          await copyContents(source.fd, destination.fd);
          copied = true;
        } finally {
          try {
            await fileIo.close(destination);
          } catch (closeError) {
            if (copied) {
              throw closeError as Error;
            }
            LogUtil.warn('关闭失败的临时副本失败:', closeError);
          }
        }
      } finally {
        try {
          await fileIo.close(source);
        } catch (closeError) {
          LogUtil.warn('关闭临时副本的源文件失败:', closeError);
        }
      }

      if (protect) {
        const fileName = LubanUtils.getFileName(tempFilePath);
        if (LubanUtils.activeTempCopies.has(fileName)) {
          throw new Error('压缩临时副本名称冲突');
        }
        // Publish the reservation before the file becomes visible to cache cleanup.
        LubanUtils.activeTempCopies.set(fileName, tempFilePath);
        protectedName = fileName;
      }

      await fileIo.moveFile(stagingPath, tempFilePath, 1);
      stagingPath = undefined;
      return tempFilePath;
    } catch (error) {
      LogUtil.error('复制文件到临时目录失败:', error);
      throw new Error(`复制文件到临时目录失败: ${error}`);
    } finally {
      if (stagingPath !== undefined) {
        if (protectedName !== undefined) {
          LubanUtils.activeTempCopies.delete(protectedName);
        }
        try {
          await fileIo.unlink(stagingPath);
        } catch (error) {
          if ((error as BusinessError).code !== 13900002) {
            LogUtil.warn('删除未完成的临时副本失败:', error);
          }
        }
      }
      if (stagingDir !== undefined) {
        try {
          await fileIo.rmdir(stagingDir);
        } catch (error) {
          LogUtil.warn('删除临时工作目录失败:', error);
        }
      }
    }
  }


  /**
   * @deprecated 请使用 copyToTemp 方法
   * 将受权限限制的文件复制到应用缓存目录
   */
  static async copyToCache(srcFileUri: string, targetDir: string = "luban_temp"): Promise<string> {
    LogUtil.warn('⚠️ copyToCache 方法已废弃，请使用 copyToTemp 方法');
    return await LubanUtils.copyToTemp(srcFileUri, targetDir);
  }

  /**
   * 预处理图片文件路径
   * 对于 URI，直接复制到临时目录；对于普通路径，直接返回
   * @param filePath 原文件路径或 URI
   * @returns 处理后的可访问文件路径
   */
  static async preprocessImageFile(filePath: string): Promise<string> {
    const result = await LubanUtils.preprocessImageFileWithCleanup(filePath);
    return result.path;
  }

  /**
   * 预处理图片文件路径，并返回是否需要清理临时副本。
   */
  static async preprocessImageFileWithCleanup(filePath: string): Promise<PreprocessedImageFile> {
    try {
      LogUtil.debug(`🔧 预处理图片文件: ${filePath}`);

      // 如果不是 URI，直接返回
      if (!LubanUtils.isUri(filePath)) {
        LogUtil.debug('📁 普通路径，直接返回');
        return {
          path: filePath,
          shouldClean: false
        };
      }

      // 对于 URI，直接复制到临时目录
      LogUtil.debug('🔗 检测到 URI，复制到临时目录...');
      const tempFilePath = await LubanUtils.copyToTemp(filePath);
      LogUtil.debug(`✅ 已复制到临时目录: ${tempFilePath}`);
      return {
        path: tempFilePath,
        shouldClean: true
      };
    } catch (error) {
      LogUtil.error('❌ 预处理图片文件失败:', error);
      throw new Error(`预处理图片文件失败: ${error}`);
    }
  }

  /**
   * 清理临时缓存文件（同时清理临时目录和缓存目录）
   * @param tempDir 临时目录名（默认为 luban）
   * @param cacheDir 缓存目录名（默认为 luban_temp，兼容旧版本）
   * @returns 清理的文件数量
   */
  static cleanTempCache(tempDir: string = "luban", cacheDir: string = "luban_temp"): number {
    try {
      let totalCleanedCount = 0;

      // 清理临时目录（新版本使用的目录）
      const tempDirPath = LubanUtils.getTempDirPath(tempDir);
      LogUtil.debug(`🧹 清理临时目录: ${tempDirPath}`);

      if (fileIo.accessSync(tempDirPath)) {
        const tempFiles = fileIo.listFileSync(tempDirPath);
        for (const fileName of tempFiles) {
          try {
            const filePath = tempDirPath + LubanUtils.separator + fileName;
            if (!LubanUtils.activeTempCopies.has(fileName) && fileIo.statSync(filePath).isFile()) {
              fileIo.unlinkSync(filePath);
              totalCleanedCount++;
              LogUtil.debug(`🗑️ 删除临时文件: ${fileName}`);
            }
          } catch (error) {
            LogUtil.warn(`⚠️ 清理临时文件失败: ${fileName}`, error);
          }
        }
      } else {
        LogUtil.debug('📁 临时目录不存在，无需清理');
      }

      // 清理缓存目录（兼容旧版本）
      const cacheDirPath = LubanUtils.getCacheDirPath(cacheDir);
      LogUtil.debug(`🧹 清理缓存目录: ${cacheDirPath}`);

      if (fileIo.accessSync(cacheDirPath)) {
        const cacheFiles = fileIo.listFileSync(cacheDirPath);
        for (const fileName of cacheFiles) {
          try {
            const filePath = cacheDirPath + LubanUtils.separator + fileName;
            if (!LubanUtils.activeTempCopies.has(fileName) && fileIo.statSync(filePath).isFile()) {
              fileIo.unlinkSync(filePath);
              totalCleanedCount++;
              LogUtil.debug(`🗑️ 删除缓存文件: ${fileName}`);
            }
          } catch (error) {
            LogUtil.warn(`⚠️ 清理缓存文件失败: ${fileName}`, error);
          }
        }
      } else {
        LogUtil.debug('📁 缓存目录不存在，无需清理');
      }

      LogUtil.debug(`🧹 清理完成，总共删除了 ${totalCleanedCount} 个文件`);
      return totalCleanedCount;
    } catch (error) {
      LogUtil.error('❌ 清理临时缓存失败:', error);
      return 0;
    }
  }

  /**
   * 测试 URI 处理功能
   * @param uriOrPath 要测试的 URI 或路径
   * @returns 测试结果信息
   */
  static testUriHandling(uriOrPath: string): string {
    try {
      LogUtil.debug(`🧪 测试URI处理: ${uriOrPath}`);

      const isUri = LubanUtils.isUri(uriOrPath);
      LogUtil.debug(`📋 是否为URI: ${isUri}`);

      if (isUri) {
        LogUtil.debug(`🔗 检测到 URI，需要使用 preprocessImageFile 进行预处理`);
        
        const isImage = LubanUtils.isImage(uriOrPath);
        LogUtil.debug(`🖼️ 是否为图片: ${isImage}`);
        
        return `URI测试完成 - 原始: ${uriOrPath}, 类型: URI, 是否为图片: ${isImage}`;
      } else {
        // 普通路径的处理
        const exists = LubanUtils.fileExists(uriOrPath);
        LogUtil.debug(`📂 文件是否存在: ${exists}`);

        if (exists) {
          const sizeKB = LubanUtils.getFileSizeInKBSync(uriOrPath);
          LogUtil.debug(`📏 文件大小: ${sizeKB} KB`);

          const isImage = LubanUtils.isImage(uriOrPath);
          LogUtil.debug(`🖼️ 是否为图片: ${isImage}`);
        }

        return `路径测试完成 - 原始: ${uriOrPath}, 类型: 普通路径, 存在: ${exists}`;
      }
    } catch (error) {
      const errorMsg = `URI处理测试失败: ${error}`;
      LogUtil.error(errorMsg);
      return errorMsg;
    }
  }
}
