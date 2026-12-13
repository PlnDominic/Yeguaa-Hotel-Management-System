const test = require('node:test');
const assert = require('node:assert');
const { reportRecipientsFromEnv } = require('../emailService');

test('report recipients come from REPORT_RECIPIENTS, valid and trimmed only', () => {
  process.env.REPORT_RECIPIENTS = 'owner@example.com, bad, director@example.com;  x@y';
  assert.deepStrictEqual(reportRecipientsFromEnv(), ['owner@example.com', 'director@example.com']);
  delete process.env.REPORT_RECIPIENTS;
  assert.deepStrictEqual(reportRecipientsFromEnv(), []);
});
