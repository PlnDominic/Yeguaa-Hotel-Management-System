import { MIN_LENGTH, passwordProblems } from '../server/passwordRules';

// One password policy for every screen that sets a password; the rules live in server/passwordRules.js.
export { MIN_LENGTH };

/** Returns a list of problems (empty = acceptable). `context` may carry email/name to forbid. */
export const validatePassword = (password, context = {}) => passwordProblems(password, context.email);

/** Cryptographically random temporary password that always satisfies the policy. */
export const generateTempPassword = (length = 14) => {
  const upper = 'ABCDEFGHJKLMNPQRSTUVWXYZ';
  const lower = 'abcdefghijkmnopqrstuvwxyz';
  const digits = '23456789';
  const all = upper + lower + digits;
  const rand = (max) => {
    // rejection sampling avoids modulo bias
    const limit = 256 - (256 % max);
    const buf = new Uint8Array(1);
    do { window.crypto.getRandomValues(buf); } while (buf[0] >= limit);
    return buf[0] % max;
  };
  const pick = (set) => set[rand(set.length)];
  const chars = [pick(upper), pick(lower), pick(digits)];
  while (chars.length < length) chars.push(pick(all));
  for (let i = chars.length - 1; i > 0; i -= 1) {
    const j = rand(i + 1);
    [chars[i], chars[j]] = [chars[j], chars[i]];
  }
  return chars.join('');
};
