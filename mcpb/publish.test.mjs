// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: FSL-1.1-MIT

// Run with `node --test mcpb/publish.test.mjs`. scripts/verify-repo.sh runs it before every push and in CI.

import assert from 'node:assert/strict';
import { execFileSync } from 'node:child_process';
import { createHash } from 'node:crypto';
import { mkdtempSync, readdirSync, readFileSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { dirname, join } from 'node:path';
import { test } from 'node:test';
import { fileURLToPath } from 'node:url';

import { appVersion, packageBundle, run, serverJson, stampedManifest } from './publish.mjs';

const root = join(dirname(fileURLToPath(import.meta.url)), '..');

function withBundle(check) {
  const out = mkdtempSync(join(tmpdir(), 'vapor-browser-mcpb-'));
  try {
    check(packageBundle(root, out));
  } finally {
    rmSync(out, { recursive: true, force: true });
  }
}

test('the bundle and server.json carry VaporBrowserVersion.current', () => {
  const swift = readFileSync(join(root, 'Sources/VaporBrowserCore/Lifecycle.swift'), 'utf8');
  const current = /public static let current = "([^"]+)"/.exec(swift)[1];
  assert.equal(appVersion(root), current);

  withBundle((pkg) => {
    assert.equal(pkg.version, current);
    assert.equal(pkg.fileName, `vapor-browser-${current}.mcpb`);
    const bytes = readFileSync(pkg.outPath);
    assert.equal(pkg.sha256, createHash('sha256').update(bytes).digest('hex'));

    const packaged = JSON.parse(
      execFileSync('unzip', ['-p', pkg.outPath, 'manifest.json'], { encoding: 'utf8' }),
    );
    assert.equal(packaged.version, current);

    const server = serverJson(pkg);
    assert.equal(server.name, 'io.github.vaportown/vapor-browser');
    assert.equal(server.version, current);
    assert.deepEqual(server.packages, [
      {
        registryType: 'mcpb',
        identifier: `https://github.com/vaportown/vapor-browser/releases/download/mcpb-v${current}/vapor-browser-${current}.mcpb`,
        fileSha256: pkg.sha256,
        transport: { type: 'stdio' },
      },
    ]);
  });
});

test('packaging the same source twice gives the same bytes', () => {
  withBundle((first) => withBundle((second) => assert.equal(first.sha256, second.sha256)));
});

test('the checked-in manifest leaves the version to packaging', () => {
  const manifest = JSON.parse(readFileSync(join(root, 'mcpb/bundle/manifest.json'), 'utf8'));
  assert.equal('version' in manifest, false);
  assert.throws(() => stampedManifest({ ...manifest, version: '0.7.1' }, '0.13.31'), /must not set version/);
  assert.deepEqual(Object.keys(stampedManifest(manifest, '1.2.3')).slice(0, 4), [
    'manifest_version',
    'name',
    'display_name',
    'version',
  ]);
});

test('every workflow release this repository creates leaves Latest on the app release', () => {
  // Sparkle reads releases/latest/download/appcast.xml and scripts/install.sh resolves
  // releases/latest to a v* tag. The shared release workflow creates the app releases.
  const dir = join(root, '.github/workflows');
  let creates = 0;
  for (const file of readdirSync(dir).filter((name) => /\.ya?ml$/.test(name))) {
    const text = readFileSync(join(dir, file), 'utf8').replace(/\\\n\s*/g, ' ');
    for (const line of text.split('\n').filter((l) => /gh release create/.test(l))) {
      creates += 1;
      assert.match(line, /--latest=false/, `${file}: ${line.trim()}`);
    }
  }
  assert.ok(creates >= 1);
});

// run() against a mocked GitHub and registry.

const jwt = (claims) =>
  ['e30', Buffer.from(JSON.stringify(claims)).toString('base64url'), 'sig'].join('.');
const REGISTRY = 'https://registry.modelcontextprotocol.io';
const ciEnv = (overrides = {}) => ({
  GITHUB_ACTIONS: 'true',
  GITHUB_REPOSITORY: 'vaportown/vapor-browser',
  GITHUB_REPOSITORY_ID: '1483869131',
  GITHUB_REPOSITORY_OWNER_ID: '307125679',
  GITHUB_REF: 'refs/heads/main',
  GITHUB_WORKFLOW_REF: 'vaportown/vapor-browser/.github/workflows/release.yml@refs/heads/main',
  GITHUB_SHA: 'abc123',
  ACTIONS_ID_TOKEN_REQUEST_URL: 'https://token.example/oidc?x=1',
  ACTIONS_ID_TOKEN_REQUEST_TOKEN: 'request-token',
  GH_TOKEN: 'gh-token',
  MCPB_VERSION: '9.8.7',
  ...overrides,
});
const DIGEST = 'a'.repeat(64);
const asset = (version) => ({
  name: `vapor-browser-${version}.mcpb`,
  browser_download_url: `https://github.com/vaportown/vapor-browser/releases/download/mcpb-v${version}/vapor-browser-${version}.mcpb`,
  digest: `sha256:${DIGEST}`,
});

// Routes map a URL prefix to a JSON body or a function returning one; no body answers 404.
function mockFetch(routes) {
  const calls = [];
  const fetch = async (url, init) => {
    calls.push({ url, method: init.method, body: init.body && JSON.parse(init.body) });
    const key = Object.keys(routes)
      .filter((prefix) => url.startsWith(prefix))
      .sort((a, b) => b.length - a.length)[0];
    const value = typeof routes[key] === 'function' ? routes[key](init) : routes[key];
    const status = value === undefined ? 404 : 200;
    return { status, ok: status === 200, text: async () => JSON.stringify(value ?? {}) };
  };
  return { fetch, calls };
}

const gh = 'https://api.github.com/repos/vaportown/vapor-browser/releases';
const grant = { action: 'publish', resource: 'io.github.vaportown/*', github_owner_id: 307125679 };
const oidcRoutes = {
  'https://token.example/oidc': {
    value: jwt({
      iss: 'https://token.actions.githubusercontent.com',
      aud: REGISTRY,
      repository: 'vaportown/vapor-browser',
      repository_id: '1483869131',
      repository_owner_id: '307125679',
    }),
  },
  [`${REGISTRY}/v0.1/auth/github-oidc`]: {
    registry_token: jwt({
      iss: 'mcp-registry',
      permissions: [grant],
    }),
  },
};
const versionUrl = `${REGISTRY}/v0.1/servers/${encodeURIComponent('io.github.vaportown/vapor-browser')}/versions/9.8.7`;

async function runQuiet(mode, env, routes) {
  const mock = mockFetch(routes);
  const out = [];
  await run(mode, { root, env, fetch: mock.fetch, log: (text) => out.push(JSON.parse(text)) });
  return { out: out.at(-1), calls: mock.calls };
}

test('registry work runs only from release.yml or mcp-registry.yml on main', async () => {
  for (const file of ['release.yml', 'mcp-registry.yml']) {
    const env = ciEnv({
      GITHUB_WORKFLOW_REF: `vaportown/vapor-browser/.github/workflows/${file}@refs/heads/main`,
    });
    const { out } = await runQuiet('preflight', env, oidcRoutes);
    assert.equal(out.status, 'qualified');
  }
  for (const ref of [
    'vaportown/vapor-browser/.github/workflows/ci.yml@refs/heads/main',
    'vaportown/vapor-browser/.github/workflows/release.yml@refs/heads/feature',
  ]) {
    await assert.rejects(
      runQuiet('publish', ciEnv({ GITHUB_WORKFLOW_REF: ref }), oidcRoutes),
      /canonical workflow on main/,
    );
  }
});

test('publish requires the registry issuer and one exact grant for the repository owner', async () => {
  const claims = { iss: 'mcp-registry', permissions: [grant] };
  for (const invalid of [
    { iss: 'another-issuer' },
    { permissions: [] },
    { permissions: [grant, grant] },
    { permissions: [{ action: grant.action, resource: grant.resource }] },
    { permissions: [{ ...grant, github_owner_id: grant.github_owner_id + 1 }] },
    { permissions: [{ ...grant, github_owner_id: String(grant.github_owner_id) }] },
    { permissions: [{ ...grant, action: 'edit' }] },
    { permissions: [{ ...grant, resource: 'io.github.example/*' }] },
    { permissions: [{ ...grant, extra: true }] },
  ]) {
    const mock = mockFetch({
      ...oidcRoutes,
      [`${REGISTRY}/v0.1/auth/github-oidc`]: { registry_token: jwt({ ...claims, ...invalid }) },
    });
    await assert.rejects(
      run('publish', { root, env: ciEnv(), fetch: mock.fetch }),
      /Registry did not grant/,
    );
    assert.equal(mock.calls.length, 2);
  }
});

test('prepare and publish wait for a published app release', async () => {
  for (const appRelease of [undefined, { draft: true }]) {
    const routes = { ...oidcRoutes, [`${gh}/tags/v9.8.7`]: appRelease };
    await assert.rejects(runQuiet('prepare', ciEnv(), routes), /v9\.8\.7 app release is published/);
    await assert.rejects(runQuiet('publish', ciEnv(), routes), /v9\.8\.7 app release is published/);
  }
});

test('prepare names a draft bundle release and builds only the checkout version', async () => {
  const app = { [`${gh}/tags/v9.8.7`]: { draft: false } };
  await assert.rejects(
    runQuiet('prepare', ciEnv(), {
      ...app,
      [`${gh}?`]: [{ id: 42, tag_name: 'mcpb-v9.8.7', draft: true }],
    }),
    /Delete the draft mcpb-v9\.8\.7 release \(id 42\)/,
  );
  await assert.rejects(
    runQuiet('prepare', ciEnv(), { ...app, [`${gh}?`]: [] }),
    /This checkout builds .*mcpb-v9\.8\.7/,
  );
  const { out } = await runQuiet('prepare', ciEnv(), {
    ...app,
    [`${gh}/tags/mcpb-v9.8.7`]: { draft: false, assets: [asset('9.8.7')] },
  });
  assert.deepEqual(out, { version: '9.8.7', tag: 'mcpb-v9.8.7', create: false });
});

test('publish describes the uploaded asset and skips a listed version', async () => {
  const released = {
    ...oidcRoutes,
    [`${gh}/tags/v9.8.7`]: { draft: false },
    [`${gh}/tags/mcpb-v9.8.7`]: { draft: false, assets: [asset('9.8.7')] },
  };
  const skipped = await runQuiet('publish', ciEnv(), { ...released, [versionUrl]: { server: {} } });
  assert.equal(skipped.out.status, 'already-published');
  assert.equal(
    skipped.calls.some((c) => c.method === 'POST' && c.url.endsWith('/v0.1/publish')),
    false,
  );

  let listed = false;
  const published = await runQuiet('publish', ciEnv(), {
    ...released,
    [versionUrl]: () =>
      listed
        ? { _meta: { 'io.modelcontextprotocol.registry/official': { status: 'active', publishedAt: 't' } } }
        : undefined,
    [`${REGISTRY}/v0.1/publish`]: () => {
      listed = true;
      return {};
    },
  });
  assert.equal(published.out.status, 'published');
  const body = published.calls.find((c) => c.url.endsWith('/v0.1/publish')).body;
  assert.equal(body.version, '9.8.7');
  assert.deepEqual(body.packages[0], {
    registryType: 'mcpb',
    identifier: asset('9.8.7').browser_download_url,
    fileSha256: DIGEST,
    transport: { type: 'stdio' },
  });
});
