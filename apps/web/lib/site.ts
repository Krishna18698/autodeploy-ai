// What search engines may see of the dashboard's host (app/sitemap.ts,
// app/robots.ts). Everything else needs a sign-in, or is one step of one.

/** The public address; same default as next.config.ts. */
export const SITE_URL = (process.env.APP_PUBLIC_URL || 'https://app.autodeploy.fyi').replace(
  /\/$/,
  '',
);

/** Pages worth finding in a search: the landing page and the policies. */
export const PUBLIC_PAGES = ['/', '/terms', '/privacy', '/security', '/acceptable-use'];

/** Behind a sign-in, single-use links, or the API's own paths. */
export const PRIVATE_PATHS = [
  '/overview',
  '/projects',
  '/deployments',
  '/recovery',
  '/analytics',
  '/settings',
  '/admin',
  '/login/2fa',
  '/confirm-email',
  '/verify-email',
  '/reset-password',
  '/forgot-password',
  '/api/',
  '/auth/',
];
