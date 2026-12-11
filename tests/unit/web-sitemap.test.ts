import { readdirSync, readFileSync } from 'node:fs';
import { join, relative, sep } from 'node:path';
import { describe, expect, it } from 'vitest';
import robots from '../../apps/web/app/robots';
import sitemap from '../../apps/web/app/sitemap';
import { PRIVATE_PATHS, PUBLIC_PAGES, SITE_URL } from '../../apps/web/lib/site';

// 2026-11-30: the dashboard's host had no sitemap or robots.txt when it was
// added to Google Search Console. Every page must be listed, kept out, or
// (only the sign-in page) left to be found through links.
// 2026-12-11: Search Console reported a "duplicate without user-selected
// canonical", so each listed page names its own address.

const APP = join(__dirname, '../../apps/web/app');
const LEFT_TO_LINKS = ['/login'];

function pages(dir: string): { route: string; file: string }[] {
  return readdirSync(dir, { withFileTypes: true }).flatMap((e) => {
    const path = join(dir, e.name);
    if (e.isDirectory()) return pages(path);
    if (e.name !== 'page.tsx') return [];
    const segments = relative(APP, dir)
      .split(sep)
      .filter((s) => s && !s.startsWith('(')); // route groups add no segment
    return [{ route: `/${segments.join('/')}`, file: path }];
  });
}

const kept = (route: string) =>
  PRIVATE_PATHS.some(
    (p) => route === p.replace(/\/$/, '') || route.startsWith(p.endsWith('/') ? p : `${p}/`),
  );

describe('what search engines are told about app.<domain>', () => {
  const found = pages(APP);
  const routes = found.map((p) => p.route);

  it('finds the pages (sanity)', () => {
    expect(routes).toContain('/');
    expect(routes).toContain('/overview');
  });

  it('accounts for every page: listed, kept out, or the sign-in page', () => {
    const unaccounted = routes.filter(
      (r) => !PUBLIC_PAGES.includes(r) && !kept(r) && !LEFT_TO_LINKS.includes(r),
    );
    expect(unaccounted).toEqual([]);
  });

  it('lists only pages that exist and are not kept out', () => {
    for (const p of PUBLIC_PAGES) {
      expect(routes).toContain(p);
      expect(kept(p)).toBe(false);
    }
  });

  it('gives absolute URLs and points robots.txt at the sitemap', () => {
    const urls = sitemap().map((e) => e.url);
    expect(urls[0]).toBe(`${SITE_URL}/`);
    for (const u of urls) expect(u.startsWith(`${SITE_URL}/`)).toBe(true);
    const r = robots();
    expect(r.sitemap).toBe(`${SITE_URL}/sitemap.xml`);
    expect(Array.isArray(r.rules) ? r.rules[0]?.disallow : r.rules.disallow).toEqual(PRIVATE_PATHS);
  });

  it('gives each listed page its own address as canonical', () => {
    for (const p of PUBLIC_PAGES) {
      const page = found.find((f) => f.route === p);
      expect(page && readFileSync(page.file, 'utf8')).toContain(`canonical: '${p}'`);
    }
  });
});
