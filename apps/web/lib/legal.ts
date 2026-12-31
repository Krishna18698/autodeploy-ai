// Who runs the service and how to reach them, shared by the legal pages,
// the footer and /.well-known/security.txt.

export const LEGAL = {
  operator: 'Krishna Shravan',
  place: 'Karnataka, India',
  courts: 'Bengaluru, Karnataka',
  /** Public contact and grievance address (Cloudflare Email Routing forwards it). */
  email: 'hello@autodeploy.fyi',
  effective: '22 October 2026',
  appUrl: 'https://app.autodeploy.fyi',
  /** Where users' sites live: apart from the dashboard (see the edge's SITES_DOMAIN). */
  siteDomain: 'autodeploy.dpdns.org',
} as const;

/**
 * The footers' © year, as it is in India, where the operator is. Pages are
 * built on Vercel's UTC clock, which turns over 5½ hours later: a build just
 * after midnight in India (2027-01-01) still printed 2026.
 */
export function copyrightYear(now = new Date()): string {
  return new Intl.DateTimeFormat('en', { year: 'numeric', timeZone: 'Asia/Kolkata' }).format(now);
}

export const LEGAL_PAGES = [
  ['Terms of Service', '/terms'],
  ['Privacy Policy', '/privacy'],
  ['Acceptable Use', '/acceptable-use'],
  ['Security', '/security'],
] as const;
