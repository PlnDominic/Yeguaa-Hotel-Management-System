// The one password policy. Used by the server routes and re-exported to the screens by utils/passwordPolicy.js.
const MIN_LENGTH = 10;
const COMMON = ['password', 'password1', 'qwerty', 'letmein', 'welcome', 'admin', 'yeguaa', 'hotel', '12345678', '123456789', '1234567890', 'abc123'];

/** Returns a list of problems (empty = acceptable). */
const passwordProblems = (password, email) => {
  const value = String(password || '');
  const problems = [];
  if (value.length < MIN_LENGTH) problems.push(`Use at least ${MIN_LENGTH} characters.`);
  if (!/[a-z]/.test(value) || !/[A-Z]/.test(value)) problems.push('Mix upper and lower case letters.');
  if (!/\d/.test(value)) problems.push('Include at least one number.');
  const lower = value.toLowerCase();
  if (COMMON.some((c) => lower.includes(c))) problems.push('Avoid common words like "password" or the hotel name.');
  const local = String(email || '').split('@')[0].toLowerCase();
  if (local.length >= 3 && lower.includes(local)) problems.push('Do not include your email name.');
  return problems;
};

module.exports = { MIN_LENGTH, passwordProblems };
