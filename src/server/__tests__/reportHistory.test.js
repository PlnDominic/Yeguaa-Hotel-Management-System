const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');

// src/utils/reportHistory.js is an ES module for the browser; load it the same way the other tests do.
const source = fs.readFileSync(path.join(__dirname, '../../utils/reportHistory.js'), 'utf8').replace(/export const /g, 'const ');
const api = vm.runInNewContext(`${source}\n({ REPORT_LIST_COLUMNS, fetchReportList, fetchReportFile });`, {});

test('the history list never asks for the stored files', async () => {
  let asked;
  const client = { from: () => ({ select: (cols) => { asked = cols; return { order: async () => ({ data: [{ id: 'a' }], error: null }) }; } }) };
  assert.equal((await api.fetchReportList(client)).length, 1);
  assert.doesNotMatch(asked, /\*|file_content|preview_data/);
});

test('a failed list load is reported, not shown as an empty history', async () => {
  const client = { from: () => ({ select: () => ({ order: async () => ({ data: null, error: new Error('statement timeout') }) }) }) };
  await assert.rejects(api.fetchReportList(client), /statement timeout/);
});

test('one report file is fetched by id', async () => {
  let id;
  const client = { from: () => ({ select: () => ({ eq: (_c, v) => { id = v; return { single: async () => ({ data: { file_content: 'data:x', preview_data: null }, error: null }) }; } }) }) };
  const file = await api.fetchReportFile(client, 'abc');
  assert.equal(id, 'abc');
  assert.equal(file.fileContent, 'data:x');
});
