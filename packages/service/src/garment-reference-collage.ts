import sharp from 'sharp';

// Compact references cut look generation cost by roughly 70% without a visible
// quality loss in our comparison runs.
export const garmentReferenceCollageWidth = 512;
export const garmentReferenceCollageHeight = 256;
const garmentReferenceBoardEdge = 512;

const gutterWidth = 4;
// The original photo carries everything the shelf view shows and more: fit,
// length, and volume on a body. It gets two thirds of the width.
const shelfTileWidth = Math.round((garmentReferenceCollageWidth - gutterWidth) / 3);
const originalTileWidth = garmentReferenceCollageWidth - gutterWidth - shelfTileWidth;
const background = '#f3f3f1';
const gutter = '#d1d1cc';

async function tile(reference: Uint8Array, width: number, height: number) {
  return sharp(reference, { failOn: 'error', limitInputPixels: 40_000_000 })
    .rotate()
    .resize(width, height, {
      fit: 'contain',
      background,
    })
    .flatten({ background })
    .png()
    .toBuffer();
}

// One generated shelf view and its cropped source photo travel as one provider
// reference. This gives the model both a clean silhouette and the original
// garment details. Dropping the shelf view noticeably hurt garment fidelity.
export async function createGarmentReferenceCollage(
  shelfImage: Uint8Array,
  originalImage: Uint8Array,
) {
  const [shelfTile, originalTile] = await Promise.all([
    tile(shelfImage, shelfTileWidth, garmentReferenceCollageHeight),
    tile(originalImage, originalTileWidth, garmentReferenceCollageHeight),
  ]);
  return sharp({
    create: {
      width: garmentReferenceCollageWidth,
      height: garmentReferenceCollageHeight,
      channels: 3,
      background: gutter,
    },
  })
    .composite([
      { input: shelfTile, left: 0, top: 0 },
      { input: originalTile, left: shelfTileWidth + gutterWidth, top: 0 },
    ])
    .png()
    .toBuffer();
}

// Bundles several garment collages into one row-major, two-column board so a
// look sends a single garment reference regardless of how many pieces it has.
export async function createGarmentReferenceBoard(references: Uint8Array[]) {
  if (!references.length) throw new Error('A garment reference board needs one garment.');
  if (references.length === 1) return Buffer.from(references[0]!);
  const metadata = await sharp(references[0]!).metadata();
  const aspectRatio = metadata.width! / metadata.height!;
  const columns = 2;
  const rows = Math.ceil(references.length / columns);
  const width = garmentReferenceBoardEdge;
  const height = Math.min(garmentReferenceBoardEdge, Math.ceil((width / columns / aspectRatio) * rows));
  const renderedCellHeight = Math.max(1, Math.floor(height / rows));
  const renderedCellWidth = Math.floor(width / columns);
  const tiles = await Promise.all(references.map((reference) => tile(reference, renderedCellWidth, renderedCellHeight)));
  return sharp({
    create: {
      width,
      height,
      channels: 3,
      background,
    },
  })
    .composite(tiles.map((input, index) => ({
      input,
      left: (index % columns) * renderedCellWidth,
      top: Math.floor(index / columns) * renderedCellHeight,
    })))
    .png()
    .toBuffer();
}
