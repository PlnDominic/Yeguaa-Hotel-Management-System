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
