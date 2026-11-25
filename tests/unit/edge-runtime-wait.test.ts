import { afterEach, describe, expect, it, vi } from 'vitest';
import { type Env, proxyRuntime, RUNTIME_RETRY_PAUSES_MS } from '../../apps/edge/src/index';

// 2026-11-14: a platform deploy replaced the gateway, and for the seconds no
// gateway was listening the tunnel answered 502, which visitors of every
// server-rendered site saw. A page load now waits for the next gateway.

const env = { RUNTIME_URL: 'https://run.example', INTERNAL_TOKEN: 't' } as unknown as Env;
const target = { deploymentId: 'd1', number: 11, artifactSha: 'abc', projectSlug: 'shop' };
const url = new URL('https://shop.sites.example/about');

const tunnel502 = () => new Response('Bad Gateway', { status: 502 });
const fromGateway = (status: number, mark = '1', body = 'hello') =>
  new Response(body, { status, headers: { 'x-autodeploy-gateway': mark } });

function answers(...seq: Array<Response | Error>) {
  const f = vi.fn(async () => {
    const next = seq.shift();
    if (!next) throw new Error('asked too many times');
    if (next instanceof Error) throw next;
    return next;
  });
  vi.stubGlobal('fetch', f);
  return f;
}
const visit = (method = 'GET') => {
  const waited: number[] = [];
  const res = proxyRuntime(
    new Request(url, { method, body: method === 'POST' ? 'a=1' : null }),
    env,
    'shop.sites.example',
    target,
    url,
    undefined,
    async (ms) => void waited.push(ms),
  );
  return { res, waited };
};
afterEach(() => vi.unstubAllGlobals());

describe('a server-rendered page while the gateway restarts', () => {
  it("waits through the tunnel's 502s and the old gateway's 'restarting', then serves the page", async () => {
    const f = answers(
      tunnel502(),
      new Error('network'),
      fromGateway(503, 'restarting'),
      fromGateway(200),
    );
    const { res, waited } = visit();
    const r = await res;
    expect(r.status).toBe(200);
    expect(await r.text()).toBe('hello');
    expect(r.headers.get('x-autodeploy-deployment')).toBe('shop#11');
    expect(r.headers.has('x-autodeploy-gateway')).toBe(false);
    expect(f).toHaveBeenCalledTimes(4);
    expect(waited).toEqual(RUNTIME_RETRY_PAUSES_MS.slice(0, 3));
  });

  it("passes the gateway's own errors and the app's straight through", async () => {
    for (const status of [502, 503, 504]) {
      const f = answers(fromGateway(status, '1', 'This site failed to start.'));
      const r = await visit().res;
      expect(r.status).toBe(status);
      expect(await r.text()).toBe('This site failed to start.');
      expect(f).toHaveBeenCalledTimes(1);
    }
  });

  it('never sends a form twice', async () => {
    const f = answers(tunnel502());
    const { res, waited } = visit('POST');
    const r = await res;
    expect(r.status).toBe(503);
    expect(f).toHaveBeenCalledTimes(1);
    expect(waited).toEqual([]);
  });

  it('gives up after about 20 seconds with its own page, not the tunnel’s', async () => {
    const f = answers(...Array.from({ length: RUNTIME_RETRY_PAUSES_MS.length + 1 }, tunnel502));
    const { res, waited } = visit();
    const r = await res;
    expect(r.status).toBe(503);
    expect(await r.text()).toContain('restarting');
    expect(f).toHaveBeenCalledTimes(RUNTIME_RETRY_PAUSES_MS.length + 1);
    const total = waited.reduce((a, b) => a + b, 0);
    expect(total).toBeGreaterThanOrEqual(15_000);
    expect(total).toBeLessThanOrEqual(20_000);
  });
});
