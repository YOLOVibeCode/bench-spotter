// Makes test pictures with code, so no picture from a real session or from anyone else is ever needed.
//
// The encoder writes a real baseline JPEG, but only of pictures built from flat 8 x 8 squares: every square
// has one colour, so only the first (DC) value of each block is stored and no cosine transform is needed.
// That is enough for a picture a model can read: coloured lamps and block digits.

export type Rgb = readonly [number, number, number];

// The standard Huffman tables of the JPEG specification (Annex K): luminance DC, luminance AC.
const DC_BITS = [0, 1, 5, 1, 1, 1, 1, 1, 1, 0, 0, 0, 0, 0, 0, 0];
const DC_VALUES = [0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11];
const AC_BITS = [0, 2, 1, 3, 3, 2, 4, 3, 5, 5, 4, 4, 0, 0, 1, 0x7d];
const AC_VALUES = [
  0x01, 0x02, 0x03, 0x00, 0x04, 0x11, 0x05, 0x12, 0x21, 0x31, 0x41, 0x06, 0x13, 0x51, 0x61, 0x07,
  0x22, 0x71, 0x14, 0x32, 0x81, 0x91, 0xa1, 0x08, 0x23, 0x42, 0xb1, 0xc1, 0x15, 0x52, 0xd1, 0xf0,
  0x24, 0x33, 0x62, 0x72, 0x82, 0x09, 0x0a, 0x16, 0x17, 0x18, 0x19, 0x1a, 0x25, 0x26, 0x27, 0x28,
  0x29, 0x2a, 0x34, 0x35, 0x36, 0x37, 0x38, 0x39, 0x3a, 0x43, 0x44, 0x45, 0x46, 0x47, 0x48, 0x49,
  0x4a, 0x53, 0x54, 0x55, 0x56, 0x57, 0x58, 0x59, 0x5a, 0x63, 0x64, 0x65, 0x66, 0x67, 0x68, 0x69,
  0x6a, 0x73, 0x74, 0x75, 0x76, 0x77, 0x78, 0x79, 0x7a, 0x83, 0x84, 0x85, 0x86, 0x87, 0x88, 0x89,
  0x8a, 0x92, 0x93, 0x94, 0x95, 0x96, 0x97, 0x98, 0x99, 0x9a, 0xa2, 0xa3, 0xa4, 0xa5, 0xa6, 0xa7,
  0xa8, 0xa9, 0xaa, 0xb2, 0xb3, 0xb4, 0xb5, 0xb6, 0xb7, 0xb8, 0xb9, 0xba, 0xc2, 0xc3, 0xc4, 0xc5,
  0xc6, 0xc7, 0xc8, 0xc9, 0xca, 0xd2, 0xd3, 0xd4, 0xd5, 0xd6, 0xd7, 0xd8, 0xd9, 0xda, 0xe1, 0xe2,
  0xe3, 0xe4, 0xe5, 0xe6, 0xe7, 0xe8, 0xe9, 0xea, 0xf1, 0xf2, 0xf3, 0xf4, 0xf5, 0xf6, 0xf7, 0xf8,
  0xf9, 0xfa,
];

/** The code and its length for every symbol of a Huffman table, built the standard way. */
function codes(bits: number[], values: number[]): Map<number, { code: number; length: number }> {
  const table = new Map<number, { code: number; length: number }>();
  let code = 0;
  let next = 0;
  for (let length = 1; length <= 16; length += 1) {
    for (let i = 0; i < bits[length - 1]; i += 1) {
      table.set(values[next], { code, length });
      next += 1;
      code += 1;
    }
    code <<= 1;
  }
  return table;
}

class BitWriter {
  bytes: number[] = [];
  private acc = 0;
  private count = 0;

  write(value: number, length: number): void {
    for (let i = length - 1; i >= 0; i -= 1) {
      this.acc = (this.acc << 1) | ((value >> i) & 1);
      this.count += 1;
      if (this.count === 8) this.flushByte();
    }
  }

  finish(): void {
    while (this.count !== 0) this.write(1, 1); // pad the last byte with ones
  }

  private flushByte(): void {
    this.bytes.push(this.acc);
    if (this.acc === 0xff) this.bytes.push(0x00); // a data byte FF is followed by 00
    this.acc = 0;
    this.count = 0;
  }
}

function segment(marker: number, body: number[]): number[] {
  const length = body.length + 2;
  return [0xff, marker, length >> 8, length & 0xff, ...body];
}

function clamp(value: number): number {
  return Math.max(0, Math.min(255, Math.round(value)));
}

/**
 * Encodes a picture of `columns` x `rows` flat squares, each 8 x 8 pixels.
 * `colourAt` gives the colour of one square.
 */
export function encodeBlockJpeg(columns: number, rows: number, colourAt: (column: number, row: number) => Rgb): Buffer {
  const width = columns * 8;
  const height = rows * 8;
  const dc = codes(DC_BITS, DC_VALUES);
  const endOfBlock = codes(AC_BITS, AC_VALUES).get(0x00) as { code: number; length: number };

  // One quantisation table for all three components: 8 for the DC value, so it is the pixel value minus 128.
  const quant = [8, ...new Array<number>(63).fill(1)];

  const head = [
    0xff, 0xd8,
    ...segment(0xe0, [0x4a, 0x46, 0x49, 0x46, 0x00, 0x01, 0x01, 0x00, 0x00, 0x01, 0x00, 0x01, 0x00, 0x00]),
    ...segment(0xdb, [0x00, ...quant]),
    ...segment(0xc0, [8, height >> 8, height & 0xff, width >> 8, width & 0xff, 3, 1, 0x11, 0, 2, 0x11, 0, 3, 0x11, 0]),
    ...segment(0xc4, [0x00, ...DC_BITS, ...DC_VALUES]),
    ...segment(0xc4, [0x10, ...AC_BITS, ...AC_VALUES]),
    ...segment(0xda, [3, 1, 0x00, 2, 0x00, 3, 0x00, 0, 63, 0]),
  ];

  const bits = new BitWriter();
  const previous = [0, 0, 0];
  for (let row = 0; row < rows; row += 1) {
    for (let column = 0; column < columns; column += 1) {
      const [r, g, b] = colourAt(column, row);
      const ycc = [
        clamp(0.299 * r + 0.587 * g + 0.114 * b),
        clamp(-0.168736 * r - 0.331264 * g + 0.5 * b + 128),
        clamp(0.5 * r - 0.418688 * g - 0.081312 * b + 128),
      ];
      for (let component = 0; component < 3; component += 1) {
        const value = ycc[component] - 128;
        const diff = value - previous[component];
        previous[component] = value;
        const size = diff === 0 ? 0 : 32 - Math.clz32(Math.abs(diff));
        const symbol = dc.get(size) as { code: number; length: number };
        bits.write(symbol.code, symbol.length);
        if (size > 0) bits.write(diff >= 0 ? diff : diff + (1 << size) - 1, size);
        bits.write(endOfBlock.code, endOfBlock.length); // no other values in this block
      }
    }
  }
  bits.finish();
  return Buffer.from([...head, ...bits.bytes, 0xff, 0xd9]);
}

const DIGITS: Record<string, string[]> = {
  '0': ['01110', '10001', '10011', '10101', '11001', '10001', '01110'],
  '1': ['00100', '01100', '00100', '00100', '00100', '00100', '01110'],
  '2': ['01110', '10001', '00001', '00010', '00100', '01000', '11111'],
  '3': ['11110', '00001', '00001', '01110', '00001', '00001', '11110'],
  '4': ['00010', '00110', '01010', '10010', '11111', '00010', '00010'],
  '5': ['11111', '10000', '11110', '00001', '00001', '10001', '01110'],
  '6': ['00110', '01000', '10000', '11110', '10001', '10001', '01110'],
  '7': ['11111', '00001', '00010', '00100', '01000', '01000', '01000'],
  '8': ['01110', '10001', '10001', '01110', '10001', '10001', '01110'],
  '9': ['01110', '10001', '10001', '01111', '00001', '00010', '01100'],
};

/**
 * The front of the made-up buzzer box from test/kb: a two-digit display, a lit green lamp on the left and a dark
 * red lamp on the right. 720 x 1,280 pixels, the size of the largest frame the glasses stream.
 */
export function panelPicture(number = '42'): Buffer {
  const columns = 90;
  const rows = 160;
  const panel: Rgb = [58, 62, 70];
  const display: Rgb = [8, 8, 10];
  const lit: Rgb = [245, 245, 235];
  const green: Rgb = [40, 220, 70];
  const darkRed: Rgb = [70, 18, 18];
  const cell = 5; // one dot of a digit is 5 x 5 squares
  const digitsWide = number.length * 5 * cell + (number.length - 1) * cell;
  const left = Math.floor((columns - digitsWide) / 2);
  const top = 30;

  return encodeBlockJpeg(columns, rows, (x, y) => {
    // the display, with a border of two squares
    if (y >= top - 4 && y < top + 7 * cell + 4 && x >= left - 4 && x < left + digitsWide + 4) {
      if (y >= top && y < top + 7 * cell && x >= left && x < left + digitsWide) {
        const within = x - left;
        const index = Math.floor(within / (6 * cell));
        const dotX = Math.floor((within - index * 6 * cell) / cell);
        const dotY = Math.floor((y - top) / cell);
        const glyph = DIGITS[number[index]];
        if (glyph && dotX < 5 && glyph[dotY][dotX] === '1') return lit;
      }
      return display;
    }
    // the lamps: 18 x 18 squares each
    if (y >= 100 && y < 118) {
      if (x >= 12 && x < 30) return green;
      if (x >= 60 && x < 78) return darkRed;
    }
    return panel;
  });
}
