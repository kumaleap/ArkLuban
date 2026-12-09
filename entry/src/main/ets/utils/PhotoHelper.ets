import { common } from '@kit.AbilityKit';
import { camera, cameraPicker } from '@kit.CameraKit';
import { fileIo, fileUri } from '@kit.CoreFileKit';
import { photoAccessHelper } from '@kit.MediaLibraryKit';
import { BusinessError } from '@kit.BasicServicesKit';

/**
 * 照片选择工具类
 * 使用 photoAccessHelper API 提供更专业的照片选择功能
 */
export class PhotoHelper {
  // 默认最大选择数量
  private static readonly PHOTO_DEFAULT_SELECT_NUMBER = 9;
  private static readonly captures: Map<string, string> = new Map<string, string>();

  /**
   * 通过选择模式拉起photoPicker界面，用户可以选择一个或多个图片/视频。
   * @param options
   * @returns
   */
  static async select(options?: photoAccessHelper.PhotoSelectOptions): Promise<Array<string>> {
    const pickerOptions = options ?? new photoAccessHelper.PhotoSelectOptions();
    pickerOptions.MIMEType = pickerOptions.MIMEType || photoAccessHelper.PhotoViewMIMETypes.IMAGE_TYPE;
    pickerOptions.maxSelectNumber = pickerOptions.maxSelectNumber || PhotoHelper.PHOTO_DEFAULT_SELECT_NUMBER;
    pickerOptions.isPhotoTakingSupported = pickerOptions.isPhotoTakingSupported ?? true;
    pickerOptions.isEditSupported = pickerOptions.isEditSupported ?? true;
    const result = await new photoAccessHelper.PhotoViewPicker().select(pickerOptions);
    return result?.photoUris ?? [];
  }

  /**
   * 选择单张照片
   * @param supportTaking 是否支持拍照，默认 true
   * @param supportEdit 是否支持编辑，默认 true
   * @returns 返回单个图片 URI，如果没有选择则返回 null
   */
  static async selectSingle(supportTaking: boolean = true, supportEdit: boolean = true): Promise<string | null> {
    const uris = await PhotoHelper.selectMultiple(1, supportTaking, supportEdit);
    return uris.length > 0 ? uris[0] : null;
  }

  /**
   * 选择多张照片
   * @param maxCount 最大选择数量，默认 9
   * @param supportTaking 是否支持拍照，默认 true
   * @param supportEdit 是否支持编辑，默认 true
   * @returns 返回图片 URI 数组
   */
  static async selectMultiple(
    maxCount: number = PhotoHelper.PHOTO_DEFAULT_SELECT_NUMBER,
    supportTaking: boolean = true,
    supportEdit: boolean = true
  ): Promise<Array<string>> {
    const options = new photoAccessHelper.PhotoSelectOptions();
    options.MIMEType = photoAccessHelper.PhotoViewMIMETypes.IMAGE_TYPE;
    options.maxSelectNumber = maxCount;
    options.isPhotoTakingSupported = supportTaking;
    options.isEditSupported = supportEdit;
    options.isOriginalSupported = true;

    return await PhotoHelper.select(options);
  }

  /**
   * 使用系统相机拍照，返回应用缓存中的源图路径。
   */
  static async takePhoto(context: common.UIAbilityContext): Promise<string | null> {
    const directory = await fileIo.mkdtemp(`${context.cacheDir}/luban-capture-XXXXXX`);
    const path = `${directory}/capture.jpg`;
    try {
      const target = await fileIo.open(path, fileIo.OpenMode.CREATE | fileIo.OpenMode.READ_WRITE);
      await fileIo.close(target);
      const profile: cameraPicker.PickerProfile = {
        cameraPosition: camera.CameraPosition.CAMERA_POSITION_BACK,
        saveUri: fileUri.getUriFromPath(path)
      };
      const result = await cameraPicker.pick(context, [cameraPicker.PickerMediaType.PHOTO], profile);
      // 关闭相机可能返回 0，但没有照片 URI。
      if (!result.resultUri && (result.resultCode === 0 || result.resultCode === -1)) {
        return null;
      }
      if (result.resultCode !== 0 || result.mediaType !== cameraPicker.PickerMediaType.PHOTO ||
        !result.resultUri || (await fileIo.stat(path)).size === 0) {
        throw new Error('相机没有返回可读取的照片');
      }
      PhotoHelper.captures.set(path, directory);
      return path;
    } finally {
      if (!PhotoHelper.captures.has(path)) {
        await PhotoHelper.removeCaptureDirectory(directory);
      }
    }
  }

  static async releaseCapture(path: string): Promise<void> {
    const directory = PhotoHelper.captures.get(path);
    if (directory !== undefined) {
      PhotoHelper.captures.delete(path);
      await PhotoHelper.removeCaptureDirectory(directory);
    }
  }

  private static async removeCaptureDirectory(directory: string): Promise<void> {
    try {
      await fileIo.rmdir(directory);
    } catch (error) {
      if ((error as BusinessError).code !== 13900002) {
        console.warn('清理拍照测试文件失败', error);
      }
    }
  }

  /**
   * 选择图片和视频
   * @param maxCount 最大选择数量，默认 9
   * @param supportTaking 是否支持拍照，默认 true
   * @param supportEdit 是否支持编辑，默认 true
   * @returns 返回媒体文件 URI 数组
   */
  static async selectMedia(
    maxCount: number = PhotoHelper.PHOTO_DEFAULT_SELECT_NUMBER,
    supportTaking: boolean = true,
    supportEdit: boolean = true
  ): Promise<Array<string>> {
    const options = new photoAccessHelper.PhotoSelectOptions();
    options.MIMEType = photoAccessHelper.PhotoViewMIMETypes.IMAGE_VIDEO_TYPE;
    options.maxSelectNumber = maxCount;
    options.isPhotoTakingSupported = supportTaking;
    options.isEditSupported = supportEdit;

    return await PhotoHelper.select(options);
  }
}
