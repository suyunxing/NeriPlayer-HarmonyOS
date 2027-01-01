// SPDX-License-Identifier: GPL-3.0

// Entries are deliberately back-to-front. Index zero remains the foreground sleeve.
export class SleeveSlot {
  index: number;
  x: number;
  y: number;
  size: number;
  turn: number;

  constructor(index: number, x: number, y: number, size: number, turn: number) {
    this.index = index;
    this.x = x;
    this.y = y;
    this.size = size;
    this.turn = turn;
  }
}

export function arrangeAlbums(kind: string, count: number): SleeveSlot[] {
  if (kind === 'keyword') {
    return [new SleeveSlot(4, -31, 26, 14, 12), new SleeveSlot(3, 35, -20, 14, 16),
      new SleeveSlot(2, -31, -21, 18, -14), new SleeveSlot(1, 29, 24, 21, -9),
      new SleeveSlot(0, 0, 0, 34, -7)];
  }
  if (kind === 'cover' && count >= 4) {
    return [new SleeveSlot(6, 43, 24, 22, -10), new SleeveSlot(5, -43, -23, 22, 10),
      new SleeveSlot(4, -37, 25, 24, 9), new SleeveSlot(3, 36, -24, 24, -9),
      new SleeveSlot(2, 26, 7, 33, 13), new SleeveSlot(1, -26, -6, 33, -12),
      new SleeveSlot(0, 0, 1, 43, -4)];
  }
  if (kind === 'months') {
    return [new SleeveSlot(0, 0, 0, 34, -4)];
  }
  if (kind === 'peak') {
    return [new SleeveSlot(0, -16, 0, 46, -8)];
  }
  const offset: number = count === 2 ? 15 : 24;
  return [new SleeveSlot(2, offset, 2, 34, 11), new SleeveSlot(1, -offset, 2, 34, -11),
    new SleeveSlot(0, count === 2 ? 13 : 0, 0, count === 1 ? 46 : 42, count === 2 ? 8 : -3)];
}

@Component
export struct AlbumPrint {
  @Prop url: string = '';
  @Prop hero: boolean = false;
  @State private decoded: boolean = false;

  build() {
    Stack() {
      Image(this.url).objectFit(ImageFit.Cover).width('100%').height('100%')
        .sourceSize({ width: this.hero ? 640 : 384, height: this.hero ? 640 : 384 })
        .onComplete((e) => { this.decoded = (e?.width ?? 0) > 0 && (e?.height ?? 0) > 0; })
        .onError(() => { this.decoded = false; })
    }.padding(this.hero ? 4 : 2).width('100%').aspectRatio(1).backgroundColor('#FFF6E6')
      .shadow({ color: '#600D1426', radius: this.hero ? 14 : 6, offsetY: 4 })
      .opacity(this.decoded ? 1 : 0)
  }
}
