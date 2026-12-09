import { BusinessError } from '@kit.BasicServicesKit';
import { fileIo } from '@kit.CoreFileKit';

export class DemoCache {
  private static readonly activeSessions: Set<string> = new Set<string>();
  readonly directory: string;

  constructor(cacheDir: string) {
    this.directory = fileIo.mkdtempSync(`${cacheDir}/luban-demo-XXXXXX`);
    DemoCache.activeSessions.add(this.directory);
  }

  createCaptureDirectory(): Promise<string> {
    return fileIo.mkdtemp(`${this.directory}/capture-XXXXXX`);
  }

  async removeCapture(directory: string): Promise<void> {
    const prefix = `${this.directory}/`;
    if (directory.startsWith(prefix) && /^capture-[a-zA-Z0-9]{6}$/.test(directory.substring(prefix.length))) {
      await DemoCache.removeDirectory(directory);
    }
  }

  async clear(): Promise<boolean> {
    try {
      return await DemoCache.removeDirectory(this.directory);
    } finally {
      DemoCache.activeSessions.delete(this.directory);
    }
  }

  static async clearInactive(cacheDir: string): Promise<number> {
    let removed = 0;
    for (const name of await fileIo.listFile(cacheDir)) {
      // Include the output and camera directories used by previous Demo versions.
      if (name !== 'luban_demo' && !/^luban-(demo|capture)-[a-zA-Z0-9]{6}$/.test(name)) {
        continue;
      }
      const path = `${cacheDir}/${name}`;
      if (!DemoCache.activeSessions.has(path) && await DemoCache.removeDirectory(path)) {
        removed++;
      }
    }
    return removed;
  }

  private static async removeDirectory(path: string): Promise<boolean> {
    try {
      if (!(await fileIo.lstat(path)).isDirectory()) {
        return false;
      }
      await fileIo.rmdir(path);
      return true;
    } catch (error) {
      if ((error as BusinessError).code === 13900002) {
        return false;
      }
      throw error as Error;
    }
  }
}
