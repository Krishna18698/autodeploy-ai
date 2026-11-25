import { describe, expect, it } from 'vitest';
import { OUTAGE_GRACE_MS, reportFailure } from '../../apps/worker/src/cron';
import { githubOk, UpstreamDown } from '../../apps/worker/src/github-catchup';

// 2026-11-25: GitHub answered 500 during its own incident, and the webhook
// catch-up's first failed run went to Sentry and the owner's inbox, though the
// next run, five minutes later, asks again and nothing is lost.

const answer = (status: number) =>
  Object.defineProperty(new Response(null, { status }), 'url', {
    value: 'https://api.github.com/app/hook/deliveries?per_page=100',
  });

describe("GitHub's answers to the webhook catch-up", () => {
  it('passes a good answer on', () => {
    const r = answer(200);
    expect(githubOk(r)).toBe(r);
  });

  it("calls a 5xx or 429 GitHub's outage, and anything else a fault of ours", () => {
    for (const status of [500, 502, 503, 504, 429])
      expect(() => githubOk(answer(status))).toThrow(UpstreamDown);
    for (const status of [401, 403, 404, 422]) {
      let thrown: unknown;
      try {
        githubOk(answer(status));
      } catch (err) {
        thrown = err;
      }
      expect(thrown).toBeInstanceOf(Error);
      expect(thrown).not.toBeInstanceOf(UpstreamDown);
      expect((thrown as Error).message).toBe(
        `GitHub ${status} https://api.github.com/app/hook/deliveries?per_page=100`,
      );
    }
  });
});

describe('which failed maintenance runs are reported', () => {
  const every = 5 * 60_000; // the catch-up's interval
  const reportedRuns = (err: unknown, runs: number) =>
    Array.from({ length: runs }, (_, i) => i + 1).filter((n) => reportFailure(err, n, every));

  it('a fault of ours, every time', () => {
    expect(reportedRuns(new Error('GitHub 401'), 3)).toEqual([1, 2, 3]);
  });

  it('an outage, once, when it has lasted half an hour', () => {
    const runs = reportedRuns(new UpstreamDown('GitHub 500'), 40);
    expect(runs).toHaveLength(1);
    const [n = 0] = runs;
    // The first failure is at 0 min; run n is (n - 1) intervals later.
    expect((n - 1) * every).toBeGreaterThanOrEqual(OUTAGE_GRACE_MS);
    expect((n - 2) * every).toBeLessThan(OUTAGE_GRACE_MS);
  });
});
