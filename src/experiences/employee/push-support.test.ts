import { describe, expect, it, vi } from 'vitest';
import {
  failureMessage,
  isAppleMobile,
  pushSupport,
  StepTimeout,
  withTimeout,
} from './push-support';

const full = {
  userAgent: 'Mozilla/5.0 (Linux; Android 15) Chrome/140',
  platform: 'Linux armv8l',
  maxTouchPoints: 5,
  standalone: false,
  hasServiceWorker: true,
  hasPushManager: true,
  hasNotification: true,
};
const iphone = 'Mozilla/5.0 (iPhone; CPU iPhone OS 18_2 like Mac OS X) AppleWebKit/605.1.15';

describe('pushSupport', () => {
  it('is ok on Android Chrome in a tab', () => {
    expect(pushSupport(full)).toBe('ok');
  });
  it('asks for the Home Screen on an iPhone Safari tab, even when the APIs exist', () => {
    expect(pushSupport({ ...full, userAgent: iphone, platform: 'iPhone' })).toBe('ios-home-screen');
  });
  it('asks for the Home Screen on an iPad that reports itself as a Mac', () => {
    expect(pushSupport({ ...full, userAgent: 'Macintosh', platform: 'MacIntel' })).toBe(
      'ios-home-screen',
    );
  });
  it('is ok on an iPhone opened from the Home Screen', () => {
    expect(pushSupport({ ...full, userAgent: iphone, platform: 'iPhone', standalone: true })).toBe(
      'ok',
    );
  });
  it('is unsupported without the push APIs', () => {
    expect(pushSupport({ ...full, hasPushManager: false })).toBe('unsupported');
    expect(pushSupport({ ...full, hasNotification: false })).toBe('unsupported');
  });
  it('treats a desktop Mac as not Apple mobile', () => {
    expect(isAppleMobile({ userAgent: 'Macintosh', platform: 'MacIntel', maxTouchPoints: 0 })).toBe(
      false,
    );
  });
});

describe('withTimeout', () => {
  it('passes a value through', async () => {
    await expect(withTimeout(Promise.resolve(3), 50, 'x')).resolves.toBe(3);
  });
  it('rejects with StepTimeout when nothing answers', async () => {
    vi.useFakeTimers();
    const pending = withTimeout(new Promise(() => undefined), 1000, 'ready');
    const check = expect(pending).rejects.toBeInstanceOf(StepTimeout);
    vi.advanceTimersByTime(1000);
    await check;
    vi.useRealTimers();
  });
});

describe('failureMessage', () => {
  it('names the step and the error, never more', () => {
    const e = new Error('secret detail');
    e.name = 'NotAllowedError';
    const text = failureMessage('subscribe', e);
    expect(text).toContain('subscribe: NotAllowedError');
    expect(text).not.toContain('secret detail');
  });
  it('says the phone did not answer on a timeout', () => {
    expect(failureMessage('ready', new StepTimeout('ready'))).toContain('no answer from the phone');
  });
});
