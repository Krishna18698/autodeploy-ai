import { describe, expect, it } from 'vitest';
import { copyrightYear } from '../../apps/web/lib/legal';

// 2027-01-01 00:40 in India: the footers still said 2026, because the pages
// were built on a UTC clock (19:10 on 31 December). The year is India's.
describe('footer © year', () => {
  it('turns over at midnight in India, not at midnight UTC', () => {
    expect(copyrightYear(new Date('2026-12-31T18:29:59Z'))).toBe('2026'); // 23:59:59 in India
    expect(copyrightYear(new Date('2026-12-31T18:30:00Z'))).toBe('2027'); // 00:00 in India
    expect(copyrightYear(new Date('2026-12-31T19:10:00Z'))).toBe('2027'); // when it was reported
  });
});
