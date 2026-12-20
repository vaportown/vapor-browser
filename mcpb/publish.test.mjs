// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: FSL-1.1-MIT

// Run with `node --test mcpb/publish.test.mjs`. scripts/verify-repo.sh runs it before every push and in CI.

import assert from 'node:assert/strict';
import { execFileSync } from 'node:child_process';
import { createHash } from 'node:crypto';
import { mkdtempSync, readFileSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { dirname, join } from 'node:path';
import { test } from 'node:test';
import { fileURLToPath } from 'node:url';

import { appVersion, packageBundle, serverJson, stampedManifest } from './publish.mjs';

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
