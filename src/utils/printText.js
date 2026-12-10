const entities = {
  '&': '&amp;',
  '<': '&lt;',
  '>': '&gt;',
  '"': '&quot;',
  "'": '&#39;',
};

export function escapePrintText(value) {
  return String(value ?? '').replace(/[&<>"']/g, character => entities[character]);
}
