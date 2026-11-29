// The test picture is made by our own code. This checks that what it makes is a JPEG of the stated size.

import assert from 'node:assert/strict';
import { describe, it } from 'node:test';
import { LIMITS } from '../src/protocol.ts';
import { encodeBlockJpeg, panelPicture } from './support/jpeg.ts';

function frameSize(jpeg: Buffer): { width: number; height: number; components: number } {
  const at = jpeg.indexOf(Buffer.from([0xff, 0xc0]));
  return { height: jpeg.readUInt16BE(at + 5), width: jpeg.readUInt16BE(at + 7), components: jpeg[at + 9] };
}

describe('the generated test picture', () => {
  it('is a baseline JPEG of 720 by 1,280 pixels, small enough to send', () => {
    const picture = panelPicture();
    assert.deepEqual([picture[0], picture[1], picture[2]], [0xff, 0xd8, 0xff], 'starts like a JPEG');
    assert.deepEqual([picture[picture.length - 2], picture[picture.length - 1]], [0xff, 0xd9], 'ends like a JPEG');
    assert.deepEqual(frameSize(picture), { width: 720, height: 1280, components: 3 });
    assert.ok(picture.length < LIMITS.imageBytes);
  });

  it('is the same every time, and differs with the number shown', () => {
    assert.ok(panelPicture('42').equals(panelPicture('42')));
    assert.ok(!panelPicture('42').equals(panelPicture('17')));
  });

  it('never leaves a bare FF byte in the picture data', () => {
    const picture = encodeBlockJpeg(4, 4, (x, y) => [x * 80, y * 80, 255 - x * 60]);
    const scan = picture.indexOf(Buffer.from([0xff, 0xda]));
    for (let i = scan + 14; i < picture.length - 2; i += 1) {
      if (picture[i] === 0xff) assert.equal(picture[i + 1], 0x00, `byte ${i}`);
    }
  });
});
