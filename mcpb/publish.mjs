#!/usr/bin/env node
// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: FSL-1.1-MIT

// Deterministic MCP bundle packager and Official MCP Registry publisher for Vapor Browser.
//
//   node mcpb/publish.mjs package     build dist/vapor-browser-<version>.mcpb and print SHA-256
//   node mcpb/publish.mjs preflight   verify GitHub Actions OIDC namespace (io.github.vaportown/*)
//   node mcpb/publish.mjs publish     publish io.github.vaportown/vapor-browser to the MCP Registry

import { execFileSync } from 'node:child_process';
import { createHash } from 'node:crypto';
import { mkdirSync, readFileSync, writeFileSync } from 'node:fs';
import { join, resolve } from 'node:path';
import { pathToFileURL } from 'node:url';
import { isDeepStrictEqual } from 'node:util';

const REPOSITORY = 'vaportown/vapor-browser';
const REPOSITORY_ID = '1483869131';
const OWNER_ID = '307125679';
const WORKFLOW = `${REPOSITORY}/.github/workflows/mcp-registry.yml@refs/heads/main`;
const REGISTRY = 'https://registry.modelcontextprotocol.io';
const NAMESPACE = 'io.github.vaportown/*';
const SERVER_NAME = 'io.github.vaportown/vapor-browser';
const SCHEMA = 'https://static.modelcontextprotocol.io/schemas/2025-12-11/server.schema.json';

const need = (value, message) => {
  if (!value) throw new Error(message);
};

export function packageBundle(root = process.cwd()) {
  const bundleDir = join(root, 'mcpb/bundle');
  const manifest = JSON.parse(readFileSync(join(bundleDir, 'manifest.json'), 'utf8'));
  const version = manifest.version;
  need(/^(0|[1-9]\d*)\.(0|[1-9]\d*)\.(0|[1-9]\d*)$/.test(version), 'Invalid manifest semver');

  const outDir = join(root, 'dist');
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
members = ["manifest.json", "README.md", "LICENSE", "server/index.mjs"]
with zipfile.ZipFile(out, "w", compression=zipfile.ZIP_DEFLATED, compresslevel=9) as zf:
    for rel in members:
        data = (bundle / rel).read_bytes()
        info = zipfile.ZipInfo(rel, date_time=(1980, 1, 1, 0, 0, 0))
        info.compress_type = zipfile.ZIP_DEFLATED
        info.external_attr = 0o644 << 16
        zf.writestr(info, data)
`,
      bundleDir,
      outPath,
    ],
    { stdio: 'inherit' },
  );

  const bytes = readFileSync(outPath);
  const sha256 = createHash('sha256').update(bytes).digest('hex');
  writeFileSync(join(outDir, `${fileName}.sha256`), `${sha256}  ${fileName}\n`);
  return { version, fileName, outPath, sha256, description: manifest.description };
}

async function requestJson(url, { token, body, allowMissing = false } = {}) {
  const response = await fetch(url, {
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

async function authenticateOidc(env) {
  need(
    env.GITHUB_ACTIONS === 'true' &&
      env.GITHUB_REPOSITORY === REPOSITORY &&
      env.GITHUB_REPOSITORY_ID === REPOSITORY_ID &&
      env.GITHUB_REPOSITORY_OWNER_ID === OWNER_ID &&
      env.GITHUB_REF === 'refs/heads/main' &&
      env.GITHUB_WORKFLOW_REF === WORKFLOW,
    'Registry work must run from the canonical workflow on main',
  );
  need(
    env.ACTIONS_ID_TOKEN_REQUEST_URL && env.ACTIONS_ID_TOKEN_REQUEST_TOKEN,
    'GitHub Actions OIDC is required',
  );
  const oidcUrl = new URL(env.ACTIONS_ID_TOKEN_REQUEST_URL);
  oidcUrl.searchParams.set('audience', REGISTRY);
  const oidcResp = await requestJson(oidcUrl.href, { token: env.ACTIONS_ID_TOKEN_REQUEST_TOKEN });
  const ghClaims = decodeClaims(oidcResp?.value);
  need(
    ghClaims.iss === 'https://token.actions.githubusercontent.com' &&
      ghClaims.aud === REGISTRY &&
      ghClaims.repository === REPOSITORY &&
      String(ghClaims.repository_id) === REPOSITORY_ID &&
      String(ghClaims.repository_owner_id) === OWNER_ID,
    'Unexpected GitHub OIDC claims',
  );
  const exchange = await requestJson(`${REGISTRY}/v0.1/auth/github-oidc`, {
    body: { oidc_token: oidcResp.value },
  });
  const regClaims = decodeClaims(exchange?.registry_token);
  need(
    regClaims.iss === 'mcp-registry' &&
      isDeepStrictEqual(regClaims.permissions, [{ action: 'publish', resource: NAMESPACE }]),
    'Registry did not grant io.github.vaportown/* namespace',
  );
  return { token: exchange.registry_token, sha: env.GITHUB_SHA };
}

export async function run(mode, root = process.cwd(), env = process.env) {
  if (mode === 'package') {
    const pkg = packageBundle(root);
    console.log(JSON.stringify(pkg, null, 2));
    return;
  }
  need(['preflight', 'publish'].includes(mode), 'Mode must be package, preflight, or publish');
  const auth = await authenticateOidc(env);
  const receipt = {
    schemaVersion: 1,
    repository: REPOSITORY,
    sourceCommit: auth.sha,
    namespace: NAMESPACE,
    server: SERVER_NAME,
  };
  if (mode === 'preflight') {
    console.log(JSON.stringify({ ...receipt, status: 'qualified' }, null, 2));
    return;
  }

  const pkg = packageBundle(root);
  const tag = `mcpb-v${pkg.version}`;
  const identifier = `https://github.com/${REPOSITORY}/releases/download/${tag}/${pkg.fileName}`;
  const release = await requestJson(
    `https://api.github.com/repos/${REPOSITORY}/releases/tags/${tag}`,
    { token: env.GH_TOKEN },
  );
  const asset = (release.assets ?? []).find((a) => a.name === pkg.fileName);
  need(
    asset && asset.browser_download_url === identifier,
    `Release ${tag} does not yet contain ${pkg.fileName}`,
  );
  if (asset.digest) {
    need(asset.digest === `sha256:${pkg.sha256}`, `Release asset digest mismatch for ${pkg.fileName}`);
  }

  const descriptor = {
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
        identifier,
        fileSha256: pkg.sha256,
        transport: { type: 'stdio' },
      },
    ],
  };

  const versionUrl = `${REGISTRY}/v0.1/servers/${encodeURIComponent(SERVER_NAME)}/versions/${pkg.version}?include_deleted=true`;
  const existing = await requestJson(versionUrl, { allowMissing: true });
  if (existing) {
    console.log(
      JSON.stringify(
        {
          ...receipt,
          status: 'already-published',
          version: pkg.version,
          url: `${REGISTRY}/v0.1/servers/${encodeURIComponent(SERVER_NAME)}/versions/${pkg.version}`,
        },
        null,
        2,
      ),
    );
    return;
  }

  await requestJson(`${REGISTRY}/v0.1/publish`, { token: auth.token, body: descriptor });
  const verified = await requestJson(versionUrl, { allowMissing: false });
  const official = verified?._meta?.['io.modelcontextprotocol.registry/official'];
  need(official?.status === 'active', 'Published record is not active on readback');
  console.log(
    JSON.stringify(
      {
        ...receipt,
        status: 'published',
        version: pkg.version,
        publishedAt: official.publishedAt,
        url: `${REGISTRY}/v0.1/servers/${encodeURIComponent(SERVER_NAME)}/versions/${pkg.version}`,
      },
      null,
      2,
    ),
  );
}

if (process.argv[1] && import.meta.url === pathToFileURL(resolve(process.argv[1])).href) {
  run(process.argv[2]).catch((err) => {
    console.error(err.message);
    process.exitCode = 1;
  });
}
