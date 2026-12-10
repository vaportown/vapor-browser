// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: FSL-1.1-MIT

import { spawn, spawnSync } from 'node:child_process';
import { accessSync, constants, lstatSync, readFileSync } from 'node:fs';
import { homedir } from 'node:os';
import { join, resolve } from 'node:path';
import { pathToFileURL } from 'node:url';

export const VAPOR_BROWSER_APP = Object.freeze({
  bundleIdentifier: 'town.vapor.browser',
  team: '8AAP53VTW3',
  executable: 'Contents/MacOS/vapor-browser',
  plist: 'Contents/Info.plist',
  minimumVersion: '0.7.1',
});

const SETUP = 'Install or update Vapor Browser from https://vapor.town/browser, then launch it once.';

export class LaunchError extends Error {}

const requireValue = (value, message) => {
  if (!value) throw new LaunchError(message);
};

function parseVersion(value) {
  const match =
    typeof value === 'string' &&
    /^(0|[1-9]\d{0,8})\.(0|[1-9]\d{0,8})(?:\.(0|[1-9]\d{0,8}))?$/.exec(value);
  requireValue(match, SETUP);
  return [Number(match[1]), Number(match[2]), Number(match[3] ?? 0)];
}

function atLeast(value, minimum) {
  const current = parseVersion(value);
  const required = parseVersion(minimum);
  for (let i = 0; i < 3; i++) {
    if (current[i] !== required[i]) return current[i] > required[i];
  }
  return true;
}

function plistString(xml, key) {
  const matches = [
    ...xml.matchAll(new RegExp(`<key>${key}</key>\\s*<string>([^<]{1,200})</string>`, 'g')),
  ];
  requireValue(matches.length === 1, SETUP);
  return matches[0][1];
}

export const appCandidates = (home = homedir()) => [
  '/Applications/VaporBrowser.app',
  join(home, 'Applications/VaporBrowser.app'),
];

function verifySignature(run, path, identifier) {
  const requirement = `anchor apple generic and identifier "${identifier}" and certificate leaf[subject.OU] = "${VAPOR_BROWSER_APP.team}"`;
  const result = run(
    '/usr/bin/codesign',
    ['--verify', '--strict', `-R=${requirement}`, path],
    { encoding: 'utf8', input: '', timeout: 30000, maxBuffer: 64 * 1024 },
  );
  return !result.error && result.status === 0;
}

export function verifiedVaporBrowserBinary({
  candidates = appCandidates(),
  run = spawnSync,
  platform = process.platform,
} = {}) {
  requireValue(platform === 'darwin', 'Vapor Browser runs on macOS 14 or newer.');
  let app;
  for (const candidate of candidates) {
    try {
      const info = lstatSync(candidate);
      requireValue(info.isDirectory() && !info.isSymbolicLink(), SETUP);
      app = candidate;
      break;
    } catch (error) {
      if (error instanceof LaunchError) throw error;
    }
  }
  requireValue(app, SETUP);
  const binary = join(app, VAPOR_BROWSER_APP.executable);
  const plist = join(app, VAPOR_BROWSER_APP.plist);
  let xml;
  try {
    const binInfo = lstatSync(binary);
    requireValue(binInfo.isFile() && !binInfo.isSymbolicLink(), SETUP);
    accessSync(binary, constants.X_OK);
    const plistInfo = lstatSync(plist);
    requireValue(plistInfo.isFile() && !plistInfo.isSymbolicLink() && plistInfo.size <= 256 * 1024, SETUP);
    xml = readFileSync(plist, 'utf8');
  } catch (error) {
    if (error instanceof LaunchError) throw error;
    throw new LaunchError(SETUP);
  }
  requireValue(xml.startsWith('<?xml') && !/<!ENTITY/i.test(xml), SETUP);
  requireValue(
    plistString(xml, 'CFBundleIdentifier') === VAPOR_BROWSER_APP.bundleIdentifier,
    'This is not the signed Vapor Browser application from https://vapor.town/browser.',
  );
  const version = plistString(xml, 'CFBundleShortVersionString');
  requireValue(
    atLeast(version, VAPOR_BROWSER_APP.minimumVersion),
    `Update Vapor Browser to ${VAPOR_BROWSER_APP.minimumVersion} or newer from https://vapor.town/browser.`,
  );
  requireValue(
    verifySignature(run, app, VAPOR_BROWSER_APP.bundleIdentifier),
    'Vapor Browser is damaged or not signed by its developer. Reinstall it from https://vapor.town/browser.',
  );
  return { app, binary, version };
}

export function startVaporBrowserMcp({
  env = process.env,
  run = spawnSync,
  launch = spawn,
  candidates,
  platform,
} = {}) {
  const { binary } = verifiedVaporBrowserBinary({ candidates, run, platform });
  return launch(binary, ['mcp'], { env, stdio: 'inherit' });
}

if (process.argv[1] && import.meta.url === pathToFileURL(resolve(process.argv[1])).href) {
  try {
    requireValue(process.argv.length === 2, 'Start this server through its MCP bundle.');
    const child = startVaporBrowserMcp();
    const interrupt = () => child.kill('SIGINT');
    const terminate = () => child.kill('SIGTERM');
    process.on('SIGINT', interrupt);
    process.on('SIGTERM', terminate);
    child.once('error', () => {
      process.stderr.write(`Vapor Browser MCP did not start. ${SETUP}\n`);
      process.exitCode = 1;
    });
    child.once('close', (code, signal) => {
      process.off('SIGINT', interrupt);
      process.off('SIGTERM', terminate);
      process.exitCode = Number.isInteger(code) && code >= 0 ? code : signal === 'SIGINT' ? 130 : 1;
    });
  } catch (error) {
    process.stderr.write(
      (error instanceof LaunchError ? error.message : `Vapor Browser MCP did not start. ${SETUP}`) +
        '\n',
    );
    process.exitCode = 1;
  }
}
