#!/usr/bin/env node
// Claude Code Stop hook: before Claude ends a turn with uncommitted changes, run the
// checks those changes need. If one fails, exit 2 so Claude Code sends Claude back to
// fix it, with the failing output on stderr as the reason.
//
//   lint + server and PGlite tests   when any code or migration changed
//   next build                       when app code or config changed (not for SQL or docs only)
//   SQL tests (npm run test:sql)     when supabase/ changed and a local PostgreSQL answers pg_isready
//
// A passing result is remembered in .claude/.stop-checks-ok for the exact same set of
// changes, so finishing again without new edits costs nothing.
import { execSync, spawnSync } from 'node:child_process';
import { createHash } from 'node:crypto';
import { existsSync, readFileSync, writeFileSync, statSync } from 'node:fs';
import { join } from 'node:path';

const root = execSync('git rev-parse --show-toplevel', { encoding: 'utf8' }).trim();
process.chdir(root);

const ignored = (p) => p.startsWith('.claude/settings.local.json') || p === 'CLAUDE.local.md' || p.startsWith('.claude/.stop-checks');
const changed = execSync('git status --porcelain --untracked-files=all', { encoding: 'utf8' })
  .split('\n').filter(Boolean)
  .map((line) => line.slice(3).replace(/^.* -> /, '').replace(/^"|"$/g, ''))
  .filter((p) => !ignored(p));
if (changed.length === 0) process.exit(0);

const isDoc = (p) => /\.(md|txt)$/i.test(p) || p.startsWith('docs/');
const code = changed.filter((p) => !isDoc(p));
if (code.length === 0) process.exit(0);

const fingerprint = createHash('sha256');
fingerprint.update(execSync('git diff HEAD', { encoding: 'utf8', maxBuffer: 64 * 1024 * 1024 }));
for (const p of changed) {
  if (existsSync(p) && statSync(p).isFile()) fingerprint.update(p).update(readFileSync(p));
}
const key = fingerprint.digest('hex');
const okFile = join('.claude', '.stop-checks-ok');
if (existsSync(okFile) && readFileSync(okFile, 'utf8').trim() === key) process.exit(0);

const npm = process.platform === 'win32' ? 'npm.cmd' : 'npm';
const touchesSupabase = code.some((p) => p.startsWith('supabase/'));
const touchesApp = code.some((p) => !p.startsWith('supabase/') && !p.startsWith('.github/') && !p.startsWith('.claude/'));

const steps = [['lint', [npm, 'run', 'lint']], ['tests', [npm, 'test']]];
if (touchesApp) steps.push(['build', [npm, 'run', 'build']]);
if (touchesSupabase && process.platform !== 'win32') {
  const pg = spawnSync('pg_isready', ['-q'], { stdio: 'ignore' });
  if (pg.status === 0) steps.push(['SQL tests', [npm, 'run', 'test:sql']]);
}

for (const [name, [cmd, ...args]] of steps) {
  const run = spawnSync(cmd, args, {
    encoding: 'utf8', maxBuffer: 64 * 1024 * 1024,
    env: { ...process.env, NEXT_TELEMETRY_DISABLED: '1',
      NEXT_PUBLIC_SUPABASE_URL: process.env.NEXT_PUBLIC_SUPABASE_URL || 'https://placeholder.supabase.co',
      NEXT_PUBLIC_SUPABASE_ANON_KEY: process.env.NEXT_PUBLIC_SUPABASE_ANON_KEY || 'placeholder' },
  });
  if (run.status !== 0) {
    const output = `${run.stdout || ''}\n${run.stderr || ''}`.trim().split('\n').slice(-60).join('\n');
    process.stderr.write(`The ${name} check failed (${[cmd, ...args].join(' ')}). Fix it before finishing.\n\n${output}\n`);
    process.exit(2);
  }
}
writeFileSync(okFile, key + '\n');
process.exit(0);
