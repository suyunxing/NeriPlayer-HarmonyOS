// SPDX-License-Identifier: GPL-3.0

import { BiliPartRow, decodeBiliPartRows } from '../../network/BiliPartSupport';
import { Theme } from '../Theme';

/**
 * B 站分 P 选择面板（宿主用原生 bindSheet 承载，同播放列表/评论面板规格）：
 * 单击某一分 P 即把该视频的全部分 P 作为队列、从所选分 P 起播。
 */
@Component
export struct BiliPartsSheetContent {
  @Prop title: string = '';
  @Prop pagesJson: string = '';
  onPick: (index: number) => void = (_index: number): void => {};
  private scroller: Scroller = new Scroller();

  private rows(): BiliPartRow[] {
    return decodeBiliPartRows(this.pagesJson);
  }

  private durationText(ms: number): string {
    if (ms <= 0) {
      return '';
    }
    const totalSeconds = Math.round(ms / 1000);
    const minutes = Math.floor(totalSeconds / 60);
    const seconds = totalSeconds % 60;
    return `${minutes}:${seconds < 10 ? '0' : ''}${seconds}`;
  }

  build() {
    Column() {
      Text(this.title.length > 0 ? this.title : '选择分 P')
        .fontSize(17)
        .fontWeight(FontWeight.Bold)
        .fontColor(Theme.textPrimary(Theme.isDark()))
        .maxLines(2)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .width('100%')
      Text(`共 ${this.rows().length} 个分 P`)
        .fontSize(12)
        .fontColor(Theme.textSecondary(Theme.isDark()))
        .width('100%')
        .padding({ top: 2, bottom: 10 })

      List({ scroller: this.scroller, space: 4 }) {
        ForEach(this.rows(), (row: BiliPartRow, index: number) => {
          ListItem() {
            Row({ space: 10 }) {
              Text(`P${row.page}`)
                .fontSize(13)
                .fontWeight(FontWeight.Medium)
                .fontColor(Theme.primary(Theme.isDark()))
                .width(40)
              Text(row.title.length > 0 ? row.title : `第 ${row.page} P`)
                .fontSize(14)
                .fontColor(Theme.textPrimary(Theme.isDark()))
                .maxLines(1)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
                .layoutWeight(1)
              if (row.durationMs > 0) {
                Text(this.durationText(row.durationMs))
                  .fontSize(12)
                  .fontColor(Theme.textSecondary(Theme.isDark()))
              }
            }
            .width('100%')
            .height(48)
            .padding({ left: 4, right: 4 })
            .clickEffect({ level: ClickEffectLevel.LIGHT })
            .onClick(() => {
              this.onPick(index);
            })
          }
        }, (row: BiliPartRow, index: number) => `${index}_${row.cid}`)
      }
      .layoutWeight(1)
      .width('100%')
      .scrollBar(BarState.Off)
      .nestedScroll({
        scrollForward: NestedScrollMode.PARENT_FIRST,
        scrollBackward: NestedScrollMode.SELF_FIRST
      })
    }
    .width('100%')
    .height('100%')
    .padding({ left: 16, right: 16, top: 8, bottom: 16 })
  }
}
