/**
 * Masking of values that may be secrets before they appear in a result or
 * an error: environment values, and command line arguments that look like
 * credentials (--password=x, --token x, KEY=x).
 */

export const MASK = "***";

const SECRET_NAME = /(pass(word|phrase|wd)?|secret|token|api[_-]?key|private[_-]?key|encryption[_-]?key|credential|auth)$/i;

function looksSecret(name: string): boolean {
  return SECRET_NAME.test(name.replace(/^-+/, ""));
}

/** argv with credential-looking values replaced by ***. */
export function maskArgs(argv: readonly string[]): string[] {
  const out: string[] = [];
  let maskNext = false;
  for (const arg of argv) {
    if (maskNext) {
      out.push(MASK);
      maskNext = false;
      continue;
    }
    const eq = arg.indexOf("=");
    if (eq > 0 && looksSecret(arg.slice(0, eq))) {
      out.push(`${arg.slice(0, eq)}=${MASK}`);
      continue;
    }
    if (/^-{1,2}[\w.-]+$/.test(arg) && looksSecret(arg)) maskNext = true;
    out.push(arg);
  }
  return out;
}

/** The keys of env with every value masked. */
export function maskEnv(env: Record<string, string> | undefined): Record<string, string> {
  const out: Record<string, string> = {};
  for (const key of Object.keys(env ?? {})) out[key] = MASK;
  return out;
}

/** Replaces every given secret value inside text. */
export function maskText(text: string, secrets: readonly string[]): string {
  let out = text;
  for (const secret of secrets) {
    if (secret.length >= 3) out = out.split(secret).join(MASK);
  }
  return out;
}

/** Whether an export option name is a credential (its value is never returned). */
export function isSecretOption(name: string): boolean {
  const last = name.split("/").pop() ?? name;
  return looksSecret(last) || /keystore\/(debug|release)(_user|_password)?$/.test(name);
}
