import { fileIo } from '@kit.CoreFileKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { LogUtil } from './LogUtil';
import { copyContents, writeAll } from './LubanFileIO';

export interface OutputSource {
  fd: number;
  size: number;
  inode: bigint;
  isUri: boolean;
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
    batchPaths?: Set<string>
  ): Promise<number> {
    const lastSlash = targetPath.lastIndexOf('/');
    const prefix = lastSlash < 0 ? './' : targetPath.substring(0, lastSlash + 1);
    // Resolve directory aliases through the filesystem before reserving the output name.
    const directory = await fileIo.stat(prefix);
    const pathKey = `${directory.ino}/${targetPath.substring(lastSlash + 1)}`;
    if (LubanOutput.activePaths.has(pathKey) || batchPaths?.has(pathKey)) {
      throw new Error(`压缩目标路径重复: ${targetPath}`);
    }

    LubanOutput.activePaths.add(pathKey);
    batchPaths?.add(pathKey);
    let stagingDir: string | undefined;
    let saved = false;
    try {
      await LubanOutput.checkTarget(targetPath, source.inode);
      stagingDir = await fileIo.mkdtemp(`${prefix}.luban-XXXXXX`);
      const stagedPath = `${stagingDir}/output`;

      if (data === undefined) {
        fileIo.lseek(source.fd, 0, fileIo.WhenceType.SEEK_SET);
        if (source.isUri) {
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

      await LubanOutput.checkTarget(targetPath, source.inode);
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

  private static async checkTarget(targetPath: string, sourceInode: bigint): Promise<void> {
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
    if (targetStat.ino === sourceInode) {
      throw new Error(`压缩目标与原图是同一个文件: ${targetPath}`);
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
