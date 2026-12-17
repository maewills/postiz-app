// Tests patch 0002 against the pinned Postiz source with Meta's answers
// faked: no network, no Meta app. Run by selfhost/patches/tests/run.sh.
import 'reflect-metadata';
import assert from 'node:assert/strict';
import { InstagramProvider } from '@gitroom/nestjs-libraries/integrations/social/instagram.provider';

type Route = (url: URL) => any;
let routes: Record<string, Route> = {};
let calls: URL[] = [];
(globalThis as any).fetch = async (input: any) => {
  const url = new URL(String(input));
  calls.push(url);
  const key = Object.keys(routes).find(
    (k) => url.host + url.pathname === k || url.pathname.endsWith('/' + k)
  );
  const body = key ? routes[key](url) : { error: { message: `no route ${url.pathname}` } };
  return { json: async () => body, status: body?.error ? 400 : 200 } as any;
};
const reset = (r: Record<string, Route>) => {
  routes = r;
  calls = [];
};
const called = (suffix: string) => calls.filter((c) => c.pathname.endsWith('/' + suffix));

process.env.FACEBOOK_APP_ID = '111';
process.env.FACEBOOK_APP_SECRET = 'app-secret-value';
process.env.FRONTEND_URL = 'https://postiz.example.com';
const REDIRECT = 'https://postiz.example.com/integrations/social/instagram';

let passed = 0;
const failures: string[] = [];
const t = async (name: string, fn: () => Promise<void> | void) => {
  try {
    await fn();
    passed++;
    console.log(`  \u2714 ${name}`);
  } catch (err: any) {
    failures.push(name);
    console.log(`  \u2718 ${name}\n      ${err?.message}`);
  }
};
const systemToken = (scopes: string[], extra: any = {}) => ({
  'oauth/access_token': () => ({ access_token: 'SUAT' }),
  debug_token: () => ({
    data: { is_valid: true, app_id: '111', type: 'SYSTEM_USER', expires_at: 0, scopes, ...extra },
  }),
  me: () => ({ id: '900', name: 'Postiz system user' }),
});

(async () => {
  console.log('patch 0002: Instagram Unified login');
  const provider = new InstagramProvider();

  delete process.env.INSTAGRAM_CONFIG_ID;
  await t('without INSTAGRAM_CONFIG_ID the sign-in link is the old one', async () => {
    const { url } = await provider.generateAuthUrl();
    const u = new URL(url);
    assert.ok(u.searchParams.get('scope')?.includes('instagram_basic'));
    assert.equal(u.searchParams.get('config_id'), null);
  });
  await t('without INSTAGRAM_CONFIG_ID accounts still come from Facebook pages', async () => {
    reset({
      'me/accounts': () => ({ data: [] }),
      'me/businesses': () => ({ data: [] }),
    });
    assert.deepEqual(await provider.pages('TOKEN'), []);
    assert.equal(called('me/accounts').length, 1);
    assert.equal(called('me/assigned_instagram_accounts').length, 0);
  });

  process.env.INSTAGRAM_CONFIG_ID = ' 555666 ';
  await t('sign-in link carries the configuration and no scope list', async () => {
    const { url, state } = await provider.generateAuthUrl();
    const u = new URL(url);
    assert.equal(u.host, 'www.facebook.com');
    assert.ok(u.pathname.endsWith('/dialog/oauth'));
    assert.equal(u.searchParams.get('config_id'), '555666');
    assert.equal(u.searchParams.get('client_id'), '111');
    assert.equal(u.searchParams.get('redirect_uri'), REDIRECT);
    assert.equal(u.searchParams.get('response_type'), 'code');
    assert.equal(u.searchParams.get('override_default_response_type'), 'true');
    assert.equal(u.searchParams.get('state'), state);
    assert.equal(u.searchParams.get('scope'), null);
    assert.equal(u.searchParams.get('auth_type'), null);
  });

  await t('system-user token: kept as is, never expires, same redirect address', async () => {
    reset(systemToken(['instagram_basic', 'instagram_content_publish', 'instagram_manage_insights']));
    const res: any = await provider.authenticate({ code: 'CODE', codeVerifier: '', refresh: 'chan-1' });
    assert.equal(res.accessToken, 'SUAT');
    assert.equal(res.id, '900');
    assert.ok(res.expiresIn > 9 * 365 * 86400);
    assert.deepEqual(res.scopes, ['instagram_basic', 'instagram_content_publish', 'instagram_manage_insights']);
    const exchanges = called('oauth/access_token');
    assert.equal(exchanges.length, 1);
    assert.equal(exchanges[0].searchParams.get('redirect_uri'), REDIRECT);
    assert.equal(exchanges[0].searchParams.get('code'), 'CODE');
    assert.equal(exchanges[0].searchParams.get('grant_type'), null);
    assert.equal(called('debug_token')[0].searchParams.get('access_token'), '111|app-secret-value');
  });

  await t('user token: traded for the long-lived one', async () => {
    const soon = Math.floor(Date.now() / 1000) + 3600;
    const later = Math.floor(Date.now() / 1000) + 60 * 86400;
    reset({
      'oauth/access_token': (u) =>
        u.searchParams.get('grant_type') === 'fb_exchange_token'
          ? { access_token: 'LONG' }
          : { access_token: 'SHORT' },
      debug_token: (u) => ({
        data: {
          type: 'USER',
          expires_at: u.searchParams.get('input_token') === 'LONG' ? later : soon,
          scopes: ['instagram_basic', 'instagram_content_publish'],
        },
      }),
      me: () => ({ id: '42', name: 'Person' }),
    });
    const res: any = await provider.authenticate({ code: 'C', codeVerifier: '', refresh: '' });
    assert.equal(res.accessToken, 'LONG');
    assert.ok(res.expiresIn > 59 * 86400 && res.expiresIn <= 60 * 86400);
  });

  await t('a login without the publish permission is refused', async () => {
    reset(systemToken(['instagram_basic']));
    await assert.rejects(provider.authenticate({ code: 'C', codeVerifier: '', refresh: '' }));
  });

  await t('comments and insights are optional', async () => {
    reset(systemToken(['instagram_basic', 'instagram_content_publish']));
    const res: any = await provider.authenticate({ code: 'C', codeVerifier: '', refresh: '' });
    assert.equal(res.accessToken, 'SUAT');
  });

  await t("Meta's refusal is shown, the app secret is not", async () => {
    reset({ 'oauth/access_token': () => ({ error: { message: 'redirect_uri is not whitelisted' } }) });
    await assert.rejects(
      provider.authenticate({ code: 'C', codeVerifier: '', refresh: '' }),
      (err: any) => {
        assert.match(err.message, /redirect_uri is not whitelisted/);
        assert.ok(!err.message.includes('app-secret-value'));
        return true;
      }
    );
  });

  await t('a system user without a name still signs in', async () => {
    reset({ ...systemToken(['instagram_basic', 'instagram_content_publish'], { user_id: '901' }), me: () => ({ error: { message: 'nope' } }) });
    const res: any = await provider.authenticate({ code: 'C', codeVerifier: '', refresh: '' });
    assert.equal(res.id, '901');
    assert.equal(res.name, 'Instagram');
  });

  await t('accounts come from the portfolio, every page of them, no Facebook page needed', async () => {
    reset({
      'me/assigned_instagram_accounts': (u) =>
        u.searchParams.get('after')
          ? { data: [{ id: '2', username: 'two' }] }
          : {
              data: [{ id: '1', username: 'one', name: 'One', profile_picture_url: 'https://pic/1' }],
              paging: { next: 'https://graph.facebook.com/v25.0/me/assigned_instagram_accounts?after=x' },
            },
    });
    const pages = await provider.pages('SUAT___SUAT');
    assert.deepEqual(pages, [
      { pageId: '1', id: '1', name: 'One', picture: { data: { url: 'https://pic/1' } } },
      { pageId: '2', id: '2', name: 'two', picture: { data: { url: '' } } },
    ]);
    assert.equal(called('me/accounts').length, 0);
    assert.equal(calls[0].searchParams.get('access_token'), 'SUAT');
  });

  await t('a paging link to another site is not followed', async () => {
    reset({
      'me/assigned_instagram_accounts': () => ({
        data: [{ id: '1', username: 'one' }],
        paging: { next: 'https://evil.example.com/steal' },
      }),
    });
    await provider.pages('SUAT');
    assert.ok(calls.every((c) => c.host === 'graph.facebook.com'));
  });

  await t('empty list: falls back to the portfolio, the picked accounts and page links', async () => {
    reset({
      'me/assigned_instagram_accounts': () => ({ data: [] }),
      'me/businesses': () => ({ data: [{ id: 'biz1' }] }),
      'biz1/owned_instagram_accounts': () => ({ data: [{ id: '10', username: 'owned' }] }),
      'biz1/instagram_business_accounts': () => ({ error: { message: 'unsupported' } }),
      debug_token: () => ({
        data: { granular_scopes: [{ scope: 'instagram_basic', target_ids: ['20', '777', '10'] }] },
      }),
      '20': () => ({ id: '20', username: 'picked' }),
      '777': () => ({ id: '777', name: 'A Facebook page' }),
      '10': () => ({ id: '10', username: 'owned' }),
      'me/accounts': () => ({
        data: [{ id: 'p1', instagram_business_account: { id: '30', username: 'linked' } }, { id: 'p2' }],
      }),
    });
    const pages = await provider.pages('SUAT');
    assert.deepEqual(pages.map((p: any) => p.id).sort(), ['10', '20', '30']);
    assert.ok(pages.every((p: any) => p.pageId === p.id));
  });

  await t('nothing found anywhere: an empty list, not a crash', async () => {
    reset({});
    assert.deepEqual(await provider.pages('SUAT'), []);
  });

  await t("choosing an account stores the login's token for publishing", async () => {
    reset({ '10': () => ({ id: '10', username: 'owned', name: 'Owned', profile_picture_url: 'https://pic/10' }) });
    const info = await provider.fetchPageInformation('SUAT___SUAT', { id: '10', pageId: '10' });
    assert.deepEqual(info, {
      id: '10',
      name: 'Owned',
      picture: 'https://pic/10',
      access_token: 'SUAT___SUAT',
      username: 'owned',
    });
    assert.equal(calls.length, 1);
  });

  await t('an account the login cannot read is reported', async () => {
    reset({ '10': () => ({ error: { message: 'Unsupported get request' } }) });
    await assert.rejects(provider.fetchPageInformation('SUAT', { id: '10', pageId: '10' }), /Unsupported get request/);
  });

  await t('reconnect finds the same account again', async () => {
    reset({
      'me/assigned_instagram_accounts': () => ({ data: [{ id: '10', username: 'owned' }] }),
      '10': () => ({ id: '10', username: 'owned', name: 'Owned' }),
    });
    const res = await provider.reConnect('900', '10', 'SUAT');
    assert.equal(res.id, '10');
    assert.equal(res.accessToken, 'SUAT___SUAT');
  });

  delete process.env.INSTAGRAM_CONFIG_ID;
  await t('without INSTAGRAM_CONFIG_ID choosing an account still uses the page token', async () => {
    reset({
      p1: () => ({ access_token: 'PAGE', name: 'Page' }),
      '10': () => ({ id: '10', username: 'owned', name: 'Owned' }),
    });
    const info = await provider.fetchPageInformation('USER', { id: '10', pageId: 'p1' });
    assert.equal(info.access_token, 'PAGE___USER');
  });

  console.log(`\n${passed} passed, ${failures.length} failed`);
  process.exit(failures.length ? 1 : 0);
})();
