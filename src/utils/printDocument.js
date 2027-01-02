// Print an HTML document through a hidden frame (no pop-up window, so pop-up blockers cannot stop it).
export const esc = (v) => String(v ?? '').replace(/[&<>"']/g, (c) => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[c]));
export const money = (n) => `GH₵${(Number(n) || 0).toLocaleString(undefined, { minimumFractionDigits: 2, maximumFractionDigits: 2 })}`;

export const printHtml = (html) => {
  if (typeof document === 'undefined') return false;
  const frame = document.createElement('iframe');
  frame.setAttribute('aria-hidden', 'true');
  frame.style.cssText = 'position:fixed;right:0;bottom:0;width:0;height:0;border:0;visibility:hidden';
  document.body.appendChild(frame);
  const doc = frame.contentWindow.document;
  doc.open(); doc.write(html); doc.close();
  const run = () => {
    try { frame.contentWindow.focus(); frame.contentWindow.print(); } finally { setTimeout(() => frame.remove(), 60000); }
  };
  setTimeout(run, 250);
  return true;
};

// Print a PDF file itself, so the paper is exactly the file that was saved. Returns false where the browser cannot print a
// PDF from inside a page (phones and tablets, or a browser set to download PDFs); the caller then hands over the file.
let pdfFrame = null;
export const printPdf = (blob, onFail) => {
  if (typeof document === 'undefined') return false;
  if (navigator.pdfViewerEnabled === false || /Android|iPhone|iPad|iPod/i.test(navigator.userAgent)) return false;
  // The last frame is only removed now: taking it away on a timer can close a print dialog that is still open.
  if (pdfFrame) { URL.revokeObjectURL(pdfFrame.src); pdfFrame.remove(); }
  const frame = document.createElement('iframe');
  frame.setAttribute('aria-hidden', 'true');
  frame.style.cssText = 'position:fixed;right:0;bottom:0;width:0;height:0;border:0;visibility:hidden';
  frame.onload = () => setTimeout(() => {
    try { frame.contentWindow.focus(); frame.contentWindow.print(); } catch (e) { onFail?.(); }
  }, 250);
  frame.src = URL.createObjectURL(blob);
  document.body.appendChild(frame);
  pdfFrame = frame;
  return true;
};

export const PRINT_CSS = `@page{size:A4 portrait;margin:14mm 12mm}*{box-sizing:border-box}
body{font:13px Arial,sans-serif;color:#111;margin:0}h1{margin:0;font-size:22px}h2{margin:2px 0 0;font-size:16px;font-weight:600}h3{margin:18px 0 4px;font-size:14px}
.sub{color:#444;margin:2px 0 10px}table{width:100%;border-collapse:collapse}th,td{border:1px solid #999;padding:5px 8px;text-align:left;vertical-align:top}
th{background:#eee}.r{text-align:right}tfoot td,tfoot th,.tot td{font-weight:bold;background:#f3f3f3}
.kpis{display:flex;flex-wrap:wrap;gap:8px;margin:10px 0}.kpi{border:1px solid #999;padding:6px 10px;min-width:120px}.kpi b{display:block;font-size:16px}
.sig{display:flex;gap:24px;margin-top:48px}.sig div{flex:1;border-top:1px solid #111;padding-top:4px;font-size:12px}.note{margin-top:8px;font-size:12px;text-align:justify}p{text-align:justify}`;
