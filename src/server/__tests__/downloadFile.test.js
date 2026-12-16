const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');

// src/utils/downloadFile.js is an ES module for the browser; load its pure functions the same way the other tests do.
const source = fs.readFileSync(path.join(__dirname, '../../utils/downloadFile.js'), 'utf8')
  .replace(/^import .*$/m, 'const saveAs = (blob, name) => saved.push({ blob, name });')
  .replace(/export const /g, 'const ');
const saved = [];
const api = vm.runInNewContext(`${source}\n({ dataUriToBlob, blobToDataUri, downloadStoredFile });`,
  { Blob, FileReader: undefined, atob, decodeURIComponent, Uint8Array, saved, String, fetch: undefined, Promise, Error, console });

test('a base64 PDF data URI becomes a PDF blob with the same bytes', async () => {
  const bytes = Buffer.from('%PDF-1.4 test report');
  const blob = api.dataUriToBlob(`data:application/pdf;base64,${bytes.toString('base64')}`);
  assert.equal(blob.type, 'application/pdf');
  assert.deepEqual(Buffer.from(await blob.arrayBuffer()), bytes);
});

test('jsPDF style data URIs with extra parameters keep working', async () => {
  const blob = api.dataUriToBlob(`data:application/pdf;filename=generated.pdf;base64,${Buffer.from('abc').toString('base64')}`);
  assert.equal(blob.type, 'application/pdf;filename=generated.pdf');
  assert.equal(await blob.text(), 'abc');
});

test('a plain-text CSV data URI is decoded', async () => {
  const blob = api.dataUriToBlob('data:text/csv;charset=utf-8,Revenue%20Source%2CAmount%0ARooms%2C10');
  assert.equal(await blob.text(), 'Revenue Source,Amount\nRooms,10');
});

test('something that is not a data URI is not turned into a file', async () => {
  assert.equal(api.dataUriToBlob(null), null);
  assert.equal(api.dataUriToBlob('not a data uri'), null);
  assert.equal(await api.downloadStoredFile(null, 'x.pdf'), false);
});

test('a large report downloads as a file and gets the right name and type', async () => {
  saved.length = 0;
  const big = Buffer.alloc(5 * 1024 * 1024, 7); // 5 MB
  const ok = await api.downloadStoredFile(`data:application/octet-stream;base64,${big.toString('base64')}`, 'Board_Report', 'report.pdf');
  assert.equal(ok, true);
  assert.equal(saved.length, 1);
  assert.equal(saved[0].name, 'Board_Report.pdf');
  assert.equal(saved[0].blob.type, 'application/pdf');
  assert.equal(saved[0].blob.size, big.length);
});
