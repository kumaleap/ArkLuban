import { fileIo } from '@kit.CoreFileKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { LogUtil } from './LogUtil';
import { copyContents, writeAll } from './LubanFileIO';
import { LubanUtils } from './LubanUtils';
import { JpegCopyValidator } from './JpegCopyValidator';

export interface OutputSource {
  fd: number;
  size: number;
  inode: bigint;
  isUri: boolean;
  isJpeg: boolean;
}

export class LubanBatchOutputs {
  readonly paths: Set<string> = new Set<string>();
  private readonly sources: string[];
  private readonly maxConcurrency: number;
  private sourceInodes?: Promise<Set<bigint>>;

  constructor(sources: string[], maxConcurrency: number) {
    this.sources = sources;
    this.maxConcurrency = maxConcurrency;
  }

  async protects(inode: bigint): Promise<boolean> {
    // Only inspect the other inputs when there is an existing destination to protect.
    if (this.sourceInodes === undefined) {
      this.sourceInodes = this.collectSourceInodes();
    }
    return (await this.sourceInodes).has(inode);
  }

  private async collectSourceInodes(): Promise<Set<bigint>> {
    const inodes = new Set<bigint>();
    let nextIndex = 0;
    const worker = async (): Promise<void> => {
      while (nextIndex < this.sources.length) {
        const sourcePath = this.sources[nextIndex++];
        try {
          const stat = await this.statSource(sourcePath);
          if (stat.isFile()) {
            inodes.add(stat.ino);
          }
        } catch (error) {
          // Each source is still opened and reported independently by its compression worker.
        }
      }
    };

    const workers: Promise<void>[] = [];
    const count = Math.min(this.maxConcurrency, this.sources.length);
    for (let index = 0; index < count; index++) {
      workers.push(worker());
    }
    await Promise.all(workers);
    return inodes;
  }

  private async statSource(sourcePath: string): Promise<fileIo.Stat> {
    if (!LubanUtils.isUri(sourcePath)) {
      return await fileIo.stat(sourcePath);
    }

    const file = await fileIo.open(sourcePath, fileIo.OpenMode.READ_ONLY);
    try {
      return await fileIo.stat(file.fd);
    } finally {
      try {
        await fileIo.close(file);
      } catch (error) {
        LogUtil.warn('关闭批次源图片文件失败', error);
      }
    }
  }
}

export class LubanOutput {
  private static readonly activePaths: Set<string> = new Set<string>();

  static async ensureDirectory(directory: string): Promise<void> {
    try {
      await fileIo.mkdir(directory, true);
    } catch (error) {
      if ((error as BusinessError).code === 13900015 && (await fileIo.stat(directory)).isDirectory()) {
        return;
      }
      throw error as Error;
    }
  }

  static async save(
    targetPath: string,
    source: OutputSource,
    data?: ArrayBuffer,
    batch?: Set<string> | LubanBatchOutputs
  ): Promise<number> {
    const lastSlash = targetPath.lastIndexOf('/');
    const prefix = lastSlash < 0 ? './' : targetPath.substring(0, lastSlash + 1);
    // Resolve directory aliases through the filesystem before reserving the output name.
    const directory = await fileIo.stat(prefix);
    const pathKey = `${directory.ino}/${targetPath.substring(lastSlash + 1)}`;
    const batchOutputs = batch instanceof LubanBatchOutputs ? batch : undefined;
    const batchPaths = batch instanceof LubanBatchOutputs ? batch.paths : batch;
    if (LubanOutput.activePaths.has(pathKey) || batchPaths?.has(pathKey)) {
      throw new Error(`压缩目标路径重复: ${targetPath}`);
    }

    LubanOutput.activePaths.add(pathKey);
    batchPaths?.add(pathKey);
    let stagingDir: string | undefined;
    let saved = false;
    try {
      await LubanOutput.checkTarget(targetPath, source.inode, batchOutputs);
      stagingDir = await fileIo.mkdtemp(`${prefix}.luban-XXXXXX`);
      const stagedPath = `${stagingDir}/output`;

      if (data === undefined) {
        fileIo.lseek(source.fd, 0, fileIo.WhenceType.SEEK_SET);
        if (source.isJpeg) {
          const validator = new JpegCopyValidator();
          await LubanOutput.writeFile(stagedPath, (fd: number): Promise<void> => {
            return copyContents(source.fd, fd, (bytes: Uint8Array): void => validator.consume(bytes), source.size);
          });
          validator.finish();
        } else if (source.isUri) {
          await LubanOutput.writeFile(stagedPath, (fd: number): Promise<void> => copyContents(source.fd, fd));
        } else {
          await fileIo.copyFile(source.fd, stagedPath);
        }
      } else {
        await LubanOutput.writeFile(stagedPath, (fd: number): Promise<void> => writeAll(fd, data));
      }

      const size = (await fileIo.stat(stagedPath)).size;
      if (size !== (data?.byteLength ?? source.size)) {
        throw new Error(`压缩输出写入不完整: ${targetPath}`);
      }

      await LubanOutput.checkTarget(targetPath, source.inode, batchOutputs);
      await fileIo.rename(stagedPath, targetPath);
      saved = true;
      return size;
    } finally {
      try {
        if (stagingDir !== undefined) {
          if (!saved) {
            try {
              await fileIo.unlink(`${stagingDir}/output`);
            } catch (error) {
              if ((error as BusinessError).code !== 13900002) {
                LogUtil.warn('清理未完成的压缩文件失败', error);
              }
            }
          }
          await fileIo.rmdir(stagingDir);
        }
      } catch (error) {
        LogUtil.warn('清理压缩临时目录失败', error);
      } finally {
        LubanOutput.activePaths.delete(pathKey);
        if (!saved) {
          batchPaths?.delete(pathKey);
        }
      }
    }
  }

  static async statTargetFile(targetPath: string): Promise<fileIo.Stat | undefined> {
    let targetStat: fileIo.Stat;
    try {
      targetStat = await fileIo.stat(targetPath);
    } catch (error) {
      if ((error as BusinessError).code === 13900002) {
        return;
      }
      throw error as Error;
    }
    if (!targetStat.isFile()) {
      throw new Error(`压缩目标不是普通文件: ${targetPath}`);
    }
    return targetStat;
  }

  private static async checkTarget(targetPath: string, sourceInode: bigint, batch?: LubanBatchOutputs): Promise<void> {
    const targetStat = await LubanOutput.statTargetFile(targetPath);
    if (targetStat === undefined) {
      return;
    }
    if (targetStat.ino === sourceInode) {
      throw new Error(`压缩目标与原图是同一个文件: ${targetPath}`);
    }
    if (batch !== undefined && await batch.protects(targetStat.ino)) {
      throw new Error(`压缩目标与本批次的源图冲突: ${targetPath}`);
    }
  }

  private static async writeFile(path: string, write: (fd: number) => Promise<void>): Promise<void> {
    const file = await fileIo.open(path, fileIo.OpenMode.WRITE_ONLY | fileIo.OpenMode.CREATE);
    let completed = false;
    try {
      await write(file.fd);
      completed = true;
    } finally {
      try {
        await fileIo.close(file);
      } catch (error) {
        if (completed) {
          throw error as Error;
        }
        LogUtil.warn('关闭未完成的压缩文件失败', error);
      }
    }
  }
}
