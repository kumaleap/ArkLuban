import { fileIo } from '@kit.CoreFileKit';
import { Luban, LubanUtils } from '@ark/luban';
import { PhotoHelper } from '../utils/PhotoHelper';

interface CompressInfo {
  originalPath: string;
  compressedPath: string;
  originalSize: number;
  compressedSize: number;
  compressionRatio: number;
}

@Entry
@Component
struct Index {
  @State message: string = 'Luban 图片压缩演示'
  @State isCompressing: boolean = false
  @State cardList: CompressInfo[] = []

  build() {
    Scroll() {
      Column() {
        // 标题
        Text(this.message)
          .fontSize(24)
          .fontWeight(FontWeight.Bold)
          .margin({ top: 20, bottom: 20 })
          .fontColor('#2c3e50')

        // 操作按钮组
        Row({ space: 12 }) {
          Button('📷 单图选择')
            .width('30%')
            .height(50)
            .enabled(!this.isCompressing)
            .backgroundColor('#3498db')
            .onClick(() => {
              this.selectImagesAndCompress(1);
            })

          Button('🖼️ 多图选择')
            .width('30%')
            .height(50)
            .enabled(!this.isCompressing)
            .backgroundColor('#27ae60')
            .onClick(() => {
              this.selectImagesAndCompress(5);
            })
        }
        .width('100%')
        .justifyContent(FlexAlign.SpaceEvenly)
        .margin({ bottom: 20 })

        // 加载状态
        if (this.isCompressing) {
          Row() {
            LoadingProgress()
              .width(30)
              .height(30)
              .margin({ right: 10 })
            Text('压缩处理中...')
              .fontSize(16)
              .fontColor('#3498db')
          }
          .margin({ bottom: 20 })
        }

        // 图片预览和压缩结果
        if (this.cardList.length > 0) {
          ForEach(this.cardList, (item: CompressInfo, index) => {
            this.buildCompressResultCard(item)
          })
        }

        // 操作按钮组
        if (this.cardList.length > 0 && !this.isCompressing) {
          Column({ space: 10 }) {
            Row({ space: 12 }) {
              Button('清除结果')
                .width('48%')
                .height(45)
                .type(ButtonType.Normal)
                .backgroundColor('#e74c3c')
                .onClick(() => {
                  this.clearResult()
                })
            }
            .width('100%')
            .justifyContent(FlexAlign.SpaceEvenly)

            // 缓存管理按钮
            Button('🧹 清理临时缓存')
              .width('100%')
              .height(40)
              .type(ButtonType.Normal)
              .backgroundColor('#95a5a6')
              .onClick(() => {
                this.cleanTempCache()
              })
          }
          .width('100%')
          .margin({ top: 20 })
        }
      }
      .width('100%')
      .padding({ left: 16, right: 16, bottom: 20 })
    }
    .height('100%')
    .width('100%')
  }

  // 构建压缩结果卡片
  @Builder
  buildCompressResultCard(item: CompressInfo) {
    Column() {
      Text('📊 压缩结果')
        .fontSize(18)
        .fontWeight(FontWeight.Bold)
        .margin({ bottom: 15 })
        .fontColor('#2c3e50')

      // 图片预览
      Image(item!.originalPath)
        .width('100%')
        .height(200)
        .objectFit(ImageFit.Contain)
        .borderRadius(8)
        .margin({ bottom: 15 })
        .backgroundColor('#f8f9fa')

      // 压缩详情
      Column({ space: 10 }) {
        // 原始大小
        Row() {
          Text('📁 原始大小:')
            .fontSize(14)
            .fontColor('#7f8c8d')
            .width('30%')
          Text(LubanUtils.formatFileSize(item!.originalSize))
            .fontSize(14)
            .fontWeight(FontWeight.Medium)
            .fontColor('#e74c3c')
        }
        .width('100%')
        .alignItems(VerticalAlign.Center)

        // 压缩后大小
        Row() {
          Text('📦 压缩后:')
            .fontSize(14)
            .fontColor('#7f8c8d')
            .width('30%')
          Text(LubanUtils.formatFileSize(item!.compressedSize))
            .fontSize(14)
            .fontWeight(FontWeight.Medium)
            .fontColor('#27ae60')
        }
        .width('100%')
        .alignItems(VerticalAlign.Center)

        // 压缩比
        Row() {
          Text('📊 压缩比:')
            .fontSize(14)
            .fontColor('#7f8c8d')
            .width('30%')
          Text(`${item!.compressionRatio}%`)
            .fontSize(16)
            .fontWeight(FontWeight.Bold)
            .fontColor('#f39c12')
        }
        .width('100%')
        .alignItems(VerticalAlign.Center)

        // 节省空间
        Row() {
          Text('💾 节省空间:')
            .fontSize(14)
            .fontColor('#7f8c8d')
            .width('30%')
          Text(LubanUtils.formatFileSize(item!.originalSize - item!.compressedSize))
            .fontSize(14)
            .fontWeight(FontWeight.Medium)
            .fontColor('#9b59b6')
        }
        .width('100%')
        .alignItems(VerticalAlign.Center)

        // 文件路径
        Divider().margin({ top: 10, bottom: 10 })

        Column({ space: 5 }) {
          Text('📍 压缩后路径:')
            .fontSize(12)
            .fontColor('#7f8c8d')
            .alignSelf(ItemAlign.Start)
          Text(item!.compressedPath)
            .fontSize(11)
            .fontColor('#34495e')
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .maxLines(2)
        }
        .width('100%')
        .alignItems(HorizontalAlign.Start)
      }
      .width('100%')
      .padding(15)
    }
    .width('100%')
    .backgroundColor('#ffffff')
    .borderRadius(12)
    .shadow({
      radius: 8,
      color: '#e0e0e0',
      offsetX: 0,
      offsetY: 2
    })
    .margin({ bottom: 20 })
    .padding(16)
  }

  private async selectImagesAndCompress(maxCount: number): Promise<void> {
    if (this.isCompressing) {
      return;
    }
    this.isCompressing = true;
    try {
      const imageUris = await PhotoHelper.selectMultiple(maxCount, true, true);
      if (imageUris.length === 0) {
        return;
      }

      const results = await Luban.with(imageUris)
        .ignoreBy(50)
        .setFocusAlpha(false)
        .setTargetDir(LubanUtils.getCacheDirPath('luban_demo'))
        .filter((uri: string): boolean => LubanUtils.getFileExtension(uri) !== 'gif')
        .getResults();
      if (results.length === 0) {
        throw new Error('没有需要压缩的文件');
      }

      const cards: CompressInfo[] = [];
      for (const result of results) {
        const originalPath = result.sourcePath;
        const compressedPath = result.filePath;
        const originalSize = result.originalSize;
        const compressedSize = result.compressedSize;
        if (!result.success || !originalPath || !compressedPath ||
          originalSize === undefined || compressedSize === undefined) {
          console.error('压缩失败:', result.error ?? new Error('压缩结果缺少文件信息'));
          continue;
        }

        cards.push({
          originalPath: originalPath,
          compressedPath: compressedPath,
          originalSize: originalSize,
          compressedSize: compressedSize,
          compressionRatio: LubanUtils.calculateCompressionRatio(originalSize, compressedSize)
        });
      }
      if (cards.length > 0) {
        const previousCards = this.cardList;
        this.cardList = cards;
        await this.deleteOutputFiles(previousCards);
      }
    } catch (error) {
      console.error('压缩失败:', error);
    } finally {
      this.isCompressing = false;
    }
  }

  private async clearResult(): Promise<void> {
    const previousCards = this.cardList;
    this.cardList = [];
    await this.deleteOutputFiles(previousCards);
  }

  private async deleteOutputFiles(cards: CompressInfo[]): Promise<void> {
    for (const card of cards) {
      if (this.cardList.some((current: CompressInfo) => current.compressedPath === card.compressedPath)) {
        continue;
      }
      try {
        await fileIo.unlink(card.compressedPath);
      } catch (error) {
        console.warn('删除演示输出失败:', error);
      }
    }
  }

  /**
   * 清理临时缓存文件
   */
  private cleanTempCache() {
    try {
      console.log('🧹 开始清理临时缓存...');
      const cleanedCount = LubanUtils.cleanTempCache();
      console.log(`✅ 清理完成，删除了 ${cleanedCount} 个临时文件`);

      // 可以在这里显示一个简单的提示（如果需要的话）
      if (cleanedCount > 0) {
        console.log(`🎉 成功清理 ${cleanedCount} 个临时文件`);
      } else {
        console.log('📁 临时缓存目录为空，无需清理');
      }
    } catch (error) {
      console.error('❌ 清理临时缓存失败:', error);
    }
  }
}
