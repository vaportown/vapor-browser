#!/usr/bin/env node
// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: FSL-1.1-MIT

// Deterministic MCP bundle packager and Official MCP Registry publisher for Vapor Browser.
//
//   node mcpb/publish.mjs package      build dist/vapor-browser-<version>.mcpb and print SHA-256
//   node mcpb/publish.mjs server-json  build the bundle and print the server.json it would publish
//   node mcpb/publish.mjs prepare      check the app release and say whether mcpb-vX.Y.Z needs creating
//   node mcpb/publish.mjs preflight    verify GitHub Actions OIDC namespace (io.github.vaportown/*)
//   node mcpb/publish.mjs publish      publish io.github.vaportown/vapor-browser to the MCP Registry
//
// The bundle and registry version is VaporBrowserVersion.current from
// Sources/VaporBrowserCore/Lifecycle.swift. The checked-in manifest.json has no version; packaging
// stamps it, so a version bump needs no edit here. The MCP Registry workflow creates the
// mcpb-vX.Y.Z release from `prepare` output, then runs `publish`, which reads the uploaded
// asset's digest instead of rebuilding. MCPB_VERSION names the app release to publish; it
// defaults to the checkout's version.

import { execFileSync } from 'node:child_process';
import { createHash } from 'node:crypto';
import { mkdirSync, readFileSync, writeFileSync } from 'node:fs';
import { join, resolve } from 'node:path';
import { pathToFileURL } from 'node:url';
import { isDeepStrictEqual } from 'node:util';

const REPOSITORY = 'vaportown/vapor-browser';
const REPOSITORY_ID = '1483869131';
const OWNER_ID = '307125679';
// release.yml calls mcp-registry.yml after each app release, and GITHUB_WORKFLOW_REF names the
// caller; a manual run names mcp-registry.yml itself.
const WORKFLOWS = ['release.yml', 'mcp-registry.yml'].map(
  (file) => `${REPOSITORY}/.github/workflows/${file}@refs/heads/main`,
);
const REGISTRY = 'https://registry.modelcontextprotocol.io';
const NAMESPACE = 'io.github.vaportown/*';
const SERVER_NAME = 'io.github.vaportown/vapor-browser';
const SCHEMA = 'https://static.modelcontextprotocol.io/schemas/2025-12-11/server.schema.json';

const need = (value, message) => {
  if (!value) throw new Error(message);
};

export function appVersion(root = process.cwd()) {
  const source = readFileSync(join(root, 'Sources/VaporBrowserCore/Lifecycle.swift'), 'utf8');
  const matches = [...source.matchAll(/^\s*public\s+static\s+let\s+current\s*=\s*"([^"]+)"/gm)];
  need(matches.length === 1, 'Expected one VaporBrowserVersion.current in Lifecycle.swift');
  const version = matches[0][1];
  need(/^(0|[1-9]\d*)\.(0|[1-9]\d*)\.(0|[1-9]\d*)$/.test(version), 'Invalid app semver');
  return version;
}

// Insert the app version after display_name so the packaged manifest keeps the MCPB field order.
export function stampedManifest(manifest, version) {
  need(!('version' in manifest), 'mcpb/bundle/manifest.json must not set version');
  const stamped = {};
  for (const [key, value] of Object.entries(manifest)) {
    stamped[key] = value;
    if (key === 'display_name') stamped.version = version;
  }
  need(stamped.version === version, 'manifest.json needs display_name');
  return stamped;
}

export function packageBundle(root = process.cwd(), outDir = join(root, 'dist')) {
  const bundleDir = join(root, 'mcpb/bundle');
  const version = appVersion(root);
  const manifest = stampedManifest(
    JSON.parse(readFileSync(join(bundleDir, 'manifest.json'), 'utf8')),
    version,
  );

  mkdirSync(outDir, { recursive: true });
  const fileName = `vapor-browser-${version}.mcpb`;
  const outPath = join(outDir, fileName);

  // Build deterministic uncompressed ZIP archive using Python's zipfile module with fixed 1980-01-01 timestamps.
  execFileSync(
    'python3',
    [
      '-c',
      `
import pathlib, sys, zipfile
bundle = pathlib.Path(sys.argv[1])
out = pathlib.Path(sys.argv[2])
manifest = sys.argv[3].encode("utf-8")
members = ["manifest.json", "README.md", "LICENSE", "server/index.mjs"]
with zipfile.ZipFile(out, "w", compression=zipfile.ZIP_DEFLATED, compresslevel=9) as zf:
    for rel in members:
        data = manifest if rel == "manifest.json" else (bundle / rel).read_bytes()
        info = zipfile.ZipInfo(rel, date_time=(1980, 1, 1, 0, 0, 0))
        info.compress_type = zipfile.ZIP_DEFLATED
        info.external_attr = 0o644 << 16
        zf.writestr(info, data)
`,
      bundleDir,
      outPath,
      `${JSON.stringify(manifest, null, 2)}\n`,
    ],
    { stdio: 'inherit' },
  );

  const bytes = readFileSync(outPath);
  const sha256 = createHash('sha256').update(bytes).digest('hex');
  writeFileSync(join(outDir, `${fileName}.sha256`), `${sha256}  ${fileName}\n`);
  return { version, fileName, outPath, sha256, description: manifest.description };
}

export const bundleTag = (version) => `mcpb-v${version}`;
export const bundleUrl = (pkg) =>
  `https://github.com/${REPOSITORY}/releases/download/${bundleTag(pkg.version)}/${pkg.fileName}`;

// The server.json sent to the registry. Its version and package follow the packaged bundle.
export function serverJson(pkg) {
  return {
    $schema: SCHEMA,
    name: SERVER_NAME,
    title: 'Vapor Browser',
    description: pkg.description,
    version: pkg.version,
    websiteUrl: 'https://vapor.town/browser',
    repository: {
      url: `https://github.com/${REPOSITORY}`,
      source: 'github',
    },
    packages: [
      {
        registryType: 'mcpb',
        identifier: bundleUrl(pkg),
        fileSha256: pkg.sha256,
        transport: { type: 'stdio' },
      },
    ],
  };
}

async function requestJson(fetchImpl, url, { token, body, allowMissing = false } = {}) {
  const response = await fetchImpl(url, {
    method: body === undefined ? 'GET' : 'POST',
    redirect: 'error',
    signal: AbortSignal.timeout(15000),
    headers: {
      Accept: 'application/json',
      ...(token ? { Authorization: `Bearer ${token}` } : {}),
      ...(body === undefined ? {} : { 'Content-Type': 'application/json' }),
    },
    ...(body === undefined ? {} : { body: JSON.stringify(body) }),
  });
  if (response.status === 404 && allowMissing) return null;
  const text = await response.text();
  if (!response.ok) {
    throw new Error(`HTTP ${response.status} from ${new URL(url).pathname}`);
  }
  return text ? JSON.parse(text) : {};
}

function decodeClaims(jwt) {
  need(typeof jwt === 'string' && jwt.split('.').length === 3, 'Invalid JWT');
  return JSON.parse(Buffer.from(jwt.split('.')[1], 'base64url').toString('utf8'));
}

async function authenticateOidc(env, fetchImpl) {
  need(
    env.GITHUB_ACTIONS === 'true' &&
      env.GITHUB_REPOSITORY === REPOSITORY &&
      env.GITHUB_REPOSITORY_ID === REPOSITORY_ID &&
      env.GITHUB_REPOSITORY_OWNER_ID === OWNER_ID &&
      env.GITHUB_REF === 'refs/heads/main' &&
      WORKFLOWS.includes(env.GITHUB_WORKFLOW_REF),
    'Registry work must run from the canonical workflow on main',
  );
  need(
    env.ACTIONS_ID_TOKEN_REQUEST_URL && env.ACTIONS_ID_TOKEN_REQUEST_TOKEN,
    'GitHub Actions OIDC is required',
  );
  const oidcUrl = new URL(env.ACTIONS_ID_TOKEN_REQUEST_URL);
  oidcUrl.searchParams.set('audience', REGISTRY);
  const oidcResp = await requestJson(fetchImpl, oidcUrl.href, {
    token: env.ACTIONS_ID_TOKEN_REQUEST_TOKEN,
  });
  const ghClaims = decodeClaims(oidcResp?.value);
  need(
    ghClaims.iss === 'https://token.actions.githubusercontent.com' &&
      ghClaims.aud === REGISTRY &&
      ghClaims.repository === REPOSITORY &&
      String(ghClaims.repository_id) === REPOSITORY_ID &&
      String(ghClaims.repository_owner_id) === OWNER_ID,
    'Unexpected GitHub OIDC claims',
  );
  const exchange = await requestJson(fetchImpl, `${REGISTRY}/v0.1/auth/github-oidc`, {
    body: { oidc_token: oidcResp.value },
  });
  const regClaims = decodeClaims(exchange?.registry_token);
  need(
    regClaims.iss === 'mcp-registry' &&
      isDeepStrictEqual(regClaims.permissions, [
        { action: 'publish', resource: NAMESPACE, github_owner_id: Number(OWNER_ID) },
      ]),
    'Registry did not grant io.github.vaportown/* namespace',
  );
  return { token: exchange.registry_token, sha: env.GITHUB_SHA };
}

const SEMVER = /^(0|[1-9]\d*)\.(0|[1-9]\d*)\.(0|[1-9]\d*)$/;

function requestedVersion(root, env) {
  const version = env.MCPB_VERSION || appVersion(root);
  need(SEMVER.test(version), `Invalid MCPB_VERSION ${version}`);
  return version;
}

// The app release vX.Y.Z must be published before its bundle or registry entry exists.
async function requireAppRelease(version, env, fetchImpl) {
  const release = await requestJson(
    fetchImpl,
    `https://api.github.com/repos/${REPOSITORY}/releases/tags/v${version}`,
    { token: env.GH_TOKEN, allowMissing: true },
  );
  need(release && !release.draft, `Publish after the v${version} app release is published`);
}

// The published mcpb-vX.Y.Z release, or null. The tag lookup skips drafts, so list the newest
// releases to name a draft left by a failed upload.
async function bundleRelease(version, env, fetchImpl) {
  const tag = bundleTag(version);
  const published = await requestJson(
    fetchImpl,
    `https://api.github.com/repos/${REPOSITORY}/releases/tags/${tag}`,
    { token: env.GH_TOKEN, allowMissing: true },
  );
  if (published) return published;
  const releases = await requestJson(
    fetchImpl,
    `https://api.github.com/repos/${REPOSITORY}/releases?per_page=100`,
    { token: env.GH_TOKEN },
  );
  const drafts = releases.filter((r) => r.tag_name === tag && r.draft);
  need(
    drafts.length === 0,
    `Delete the draft ${tag} release (id ${drafts.map((r) => r.id).join(', ')}) left by a failed upload, then run again`,
  );
  return null;
}

export async function run(
  mode,
  { root = process.cwd(), env = process.env, fetch: fetchImpl = fetch, log = console.log } = {},
) {
  const print = (value) => log(JSON.stringify(value, null, 2));
  if (mode === 'package') {
    print(packageBundle(root));
    return;
  }
  if (mode === 'server-json') {
    print(serverJson(packageBundle(root)));
    return;
  }
  if (mode === 'prepare') {
    const version = requestedVersion(root, env);
    await requireAppRelease(version, env, fetchImpl);
    if (await bundleRelease(version, env, fetchImpl)) {
      print({ version, tag: bundleTag(version), create: false });
      return;
    }
    need(
      version === appVersion(root),
      `This checkout builds ${appVersion(root)}; check out the commit that carries ${version} to create ${bundleTag(version)}`,
    );
    const pkg = packageBundle(root);
    print({ version, tag: bundleTag(version), create: true, fileName: pkg.fileName, sha256: pkg.sha256 });
    return;
  }
  need(
    ['preflight', 'publish'].includes(mode),
    'Mode must be package, server-json, prepare, preflight, or publish',
  );
  const auth = await authenticateOidc(env, fetchImpl);
  const receipt = {
    schemaVersion: 1,
    repository: REPOSITORY,
    sourceCommit: auth.sha,
    namespace: NAMESPACE,
    server: SERVER_NAME,
  };
  if (mode === 'preflight') {
    print({ ...receipt, status: 'qualified' });
    return;
  }

  const version = requestedVersion(root, env);
  await requireAppRelease(version, env, fetchImpl);
  const pkg = {
    version,
    fileName: `vapor-browser-${version}.mcpb`,
    description: JSON.parse(readFileSync(join(root, 'mcpb/bundle/manifest.json'), 'utf8'))
      .description,
  };
  const release = await bundleRelease(version, env, fetchImpl);
  need(release, `Create the ${bundleTag(version)} release before publishing`);
  const asset = (release.assets ?? []).find((a) => a.name === pkg.fileName);
  need(
    asset && asset.browser_download_url === bundleUrl(pkg),
    `Release ${bundleTag(version)} does not contain ${pkg.fileName}`,
  );
  const digest = /^sha256:([0-9a-f]{64})$/.exec(asset.digest ?? '');
  need(digest, `Release asset ${pkg.fileName} has no SHA-256 digest`);
  // The registry entry describes the uploaded bytes, so a later change to mcpb/bundle on main
  // cannot break a rerun.
  const descriptor = serverJson({ ...pkg, sha256: digest[1] });

  const versionPath = `${REGISTRY}/v0.1/servers/${encodeURIComponent(SERVER_NAME)}/versions/${version}`;
  const versionUrl = `${versionPath}?include_deleted=true`;
  const existing = await requestJson(fetchImpl, versionUrl, { allowMissing: true });
  if (existing) {
    print({ ...receipt, status: 'already-published', version, url: versionPath });
    return;
  }

  await requestJson(fetchImpl, `${REGISTRY}/v0.1/publish`, { token: auth.token, body: descriptor });
  const verified = await requestJson(fetchImpl, versionUrl, { allowMissing: false });
  const official = verified?._meta?.['io.modelcontextprotocol.registry/official'];
  need(official?.status === 'active', 'Published record is not active on readback');
  print({
    ...receipt,
    status: 'published',
    version,
    publishedAt: official.publishedAt,
    url: versionPath,
  });
}

if (process.argv[1] && import.meta.url === pathToFileURL(resolve(process.argv[1])).href) {
  run(process.argv[2]).catch((err) => {
    console.error(err.message);
    process.exitCode = 1;
  });
}
