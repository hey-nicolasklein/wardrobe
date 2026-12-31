import sharp from 'sharp';

/** Keeps the approved board compact without cropping or enlarging it. */
export function prepareIdentityReference(reference: Uint8Array) {
  return sharp(reference, { failOn: 'error', limitInputPixels: 40_000_000 })
    .rotate()
    .resize(432, 768, { fit: 'inside', withoutEnlargement: true })
    .png()
    .toBuffer();
}
