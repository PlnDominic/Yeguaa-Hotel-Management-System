export const HOTEL_WORDMARK = '/hotel-wordmark.png';
export const HOTEL_LOGO = '/logo.jpg';
export const HOTEL_NAME = 'Yeguaa International Hotel';

export function addReportLogo(doc, image, x, y, width, height) {
  const { width: imageWidth, height: imageHeight, fileType } = doc.getImageProperties(image);
  const scale = Math.min(width / imageWidth, height / imageHeight);
  const fittedWidth = imageWidth * scale;
  const fittedHeight = imageHeight * scale;
  doc.addImage(image, fileType, x + (width - fittedWidth) / 2, y + (height - fittedHeight) / 2,
    fittedWidth, fittedHeight);
}

// Printed on payslips next to "Location:".
export const HOTEL_LOCATION = 'Asante Bekwai';

// Printed on bar and restaurant receipts.
export const HOTEL_BAR_RESTAURANT_PHONE = '0555174715';

/** The hotel wordmark as a data URL (for PDFs and print pages), or null when it cannot be loaded. Cached after the first load. */
let logoPromise = null;
export const loadBrandLogo = () => {
  if (typeof window === 'undefined') return Promise.resolve(null);
  if (!logoPromise) {
    logoPromise = fetch(HOTEL_WORDMARK)
      .then((res) => (res.ok ? res.blob() : Promise.reject(new Error('logo not found'))))
      .then((blob) => new Promise((resolve, reject) => { const r = new FileReader(); r.onload = () => resolve(r.result); r.onerror = reject; r.readAsDataURL(blob); }))
      .catch(() => { logoPromise = null; return null; });
  }
  return logoPromise;
};
