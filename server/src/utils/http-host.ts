import { isIP } from "node:net";

export const DEFAULT_HTTP_HOST = "127.0.0.1";

/** The address after --http-host, or 127.0.0.1. Throws when it is missing. */
export function httpHostFrom(argv: string[]): string {
  const at = argv.findIndex((a) => a === "--http-host" || a.startsWith("--http-host="));
  if (at < 0) return DEFAULT_HTTP_HOST;
  const given = argv[at].includes("=") ? argv[at].slice(argv[at].indexOf("=") + 1) : argv[at + 1];
  const value = given?.trim().replace(/^\[(.*)\]$/, "$1").trim();
  // Node would take an empty host as "every interface".
  if (!value || value.startsWith("--")) {
    throw new Error("--http-host needs an address, for example --http-host 192.168.1.20 (0.0.0.0 is every network)");
  }
  return value;
}

/** Whether only programs on this computer reach this address. */
export function isLoopback(address: string): boolean {
  return /^(::ffff:)?127\./i.test(address) ? isIP(address) !== 0 : address === "::1";
}

/** An address the way it is written in a URL. */
export function inUrl(address: string): string {
  return isIP(address) === 6 ? `[${address}]` : address;
}

/** Does this URL name the computer itself? */
export function isLocalUrl(url: string): boolean {
  let host: string;
  try {
    host = new URL(url).hostname.replace(/^\[|\]$/g, "");
  } catch {
    return false;
  }
  // ::ffff:127.0.0.1 comes out as ::ffff:7f00:1.
  return host === "localhost" || isLoopback(host) || /^::ffff:7f[0-9a-f]{2}:[0-9a-f]+$/.test(host);
}
