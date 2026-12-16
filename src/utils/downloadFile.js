// Reliable file downloads for the Reports page.
// Reports are kept in Report History as data: URIs. These helpers turn the stored data into a Blob and save that, instead of
// pointing a link at a very long data: URL (some browsers and mobile browsers refuse or truncate those, and a link that is not
// attached to the page is ignored by some). They also name the file and give it the right type when the stored copy has neither.
import { saveAs } from 'file-saver';

const MIME_BY_EXTENSION = {
  pdf: 'application/pdf',
  csv: 'text/csv;charset=utf-8',
  xlsx: 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet',
};

// "data:<mime>[;base64],<payload>" -> Blob. Returns null when the value is not a data URI.
export const dataUriToBlob = (uri) => {
  const match = /^data:([^,]*?),(.*)$/s.exec(String(uri || ''));
  if (!match) return null;
  const meta = match[1].split(';');
  const isBase64 = meta[meta.length - 1] === 'base64';
  const mime = (isBase64 ? meta.slice(0, -1) : meta).filter(Boolean).join(';') || 'application/octet-stream';
  const payload = match[2];
  if (!isBase64) return new Blob([decodeURIComponent(payload)], { type: mime });
  const binary = atob(payload);
  const bytes = new Uint8Array(binary.length);
  for (let i = 0; i < binary.length; i += 1) bytes[i] = binary.charCodeAt(i);
  return new Blob([bytes], { type: mime });
};

// Blob -> data URI, so a report can be stored in Report History and downloaded again later.
export const blobToDataUri = (blob) => new Promise((resolve, reject) => {
  const reader = new FileReader();
  reader.onload = () => resolve(reader.result);
  reader.onerror = () => reject(reader.error || new Error('Could not read the file'));
  reader.readAsDataURL(blob);
});

const ensureExtension = (filename, fallback) => {
  const name = String(filename || '').trim() || fallback;
  return /\.[a-z0-9]{2,5}$/i.test(name) ? name : `${name}.${fallback.split('.').pop()}`;
};

// Saves a stored report (a data: URI, or an http(s)/blob URL) to the user's computer. Returns true when a download started.
export const downloadStoredFile = async (content, filename, fallbackName = 'report.pdf') => {
  const name = ensureExtension(filename, fallbackName);
  let blob = null;
  if (typeof content === 'string' && content.startsWith('data:')) blob = dataUriToBlob(content);
  else if (content instanceof Blob) blob = content;
  else if (typeof content === 'string' && /^(https?:|blob:)/.test(content)) blob = await (await fetch(content)).blob();
  if (!blob) return false;
  const ext = name.split('.').pop().toLowerCase();
  if (MIME_BY_EXTENSION[ext] && (!blob.type || blob.type === 'application/octet-stream')) {
    blob = new Blob([blob], { type: MIME_BY_EXTENSION[ext] });
  }
  saveAs(blob, name);
  return true;
};
