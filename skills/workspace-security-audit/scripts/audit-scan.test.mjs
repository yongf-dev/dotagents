import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { execFileSync } from 'node:child_process';
import {
  extractNpmPackagesFromLockfile,
  resolveAuthorizedRepoPath,
  resolveAuthorizedRoot,
  resolveDefaultWorkspace,
  discoverDefaultRepos,
  scanFileContent,
  queryOsvBatch,
  evaluateExitCode,
  formatMarkdownReport,
  parseArgs,
} from './audit-scan.mjs';

test('extractNpmPackagesFromLockfile allows npmmirror/npmjs and skips private registries & local links', () => {
  const lockV3 = {
    lockfileVersion: 3,
    packages: {
      '': { name: 'my-app', version: '1.0.0' },
      'node_modules/jsonwebtoken': {
        version: '8.5.1',
        resolved: 'https://registry.npmmirror.com/jsonwebtoken/-/jsonwebtoken-8.5.1.tgz',
      },
      'node_modules/@scope/public-pkg': {
        version: '2.3.4',
        resolved: 'https://registry.npmjs.org/@scope/public-pkg/-/public-pkg-2.3.4.tgz',
      },
      'node_modules/@corp/private-lib': {
        version: '1.2.3',
        resolved: 'https://npm.internal.corp/@corp/private-lib/-/private-lib-1.2.3.tgz',
      },
      'node_modules/unknown-origin-pkg': {
        version: '0.5.0',
      },
      'node_modules/@internal/secret': {
        version: '0.1.0',
        resolved: 'https://registry.npmmirror.com/@internal/secret/-/secret-0.1.0.tgz',
      },
      'node_modules/local-link': { version: '1.0.0', link: true },
      'node_modules/file-dep': { version: '1.0.0', resolved: 'file:../shared' },
      'node_modules/git-dep': { version: '1.0.0', resolved: 'git+https://github.com/org/repo.git' },
      'packages/subapp': { name: 'subapp', version: '1.0.0' },
    },
  };

  const { packages, skippedPrivate } = extractNpmPackagesFromLockfile(lockV3, {
    excludeScopes: ['@internal'],
  });
  assert.deepEqual(packages, [
    { name: '@scope/public-pkg', version: '2.3.4' },
    { name: 'jsonwebtoken', version: '8.5.1' },
  ]);
  assert.equal(skippedPrivate, 3); // @corp/private-lib + unknown-origin-pkg + @internal/secret
  assert.throws(() => extractNpmPackagesFromLockfile({}), /Malformed package-lock\.json/);
  assert.throws(() => extractNpmPackagesFromLockfile({ packages: {} }), /"packages" object is empty/);
  assert.throws(
    () => extractNpmPackagesFromLockfile({ packages: [], dependencies: { koa: { version: '2.15.0' } } }),
    /"packages" must be an object/
  );
  assert.throws(
    () => extractNpmPackagesFromLockfile({ lockfileVersion: 3, packages: { '': {}, 'node_modules/koa': '2.15.0' } }),
    /must be an object/
  );
  assert.throws(
    () => extractNpmPackagesFromLockfile({ lockfileVersion: 1, dependencies: { koa: '2.15.0' } }),
    /must be an object/
  );
  assert.throws(
    () => extractNpmPackagesFromLockfile({ lockfileVersion: 3, packages: { 'node_modules/koa': { version: '2.15.0' } } }),
    /missing root "" entry/
  );
  // Valid zero-dependency npm v3 lockfile still has root "" entry and succeeds cleanly
  assert.deepEqual(extractNpmPackagesFromLockfile({ lockfileVersion: 3, packages: { '': { name: 'empty-app' } } }), {
    packages: [],
    skippedPrivate: 0,
  });
});

test('extractNpmPackagesFromLockfile supports lockfile v1 nested dependencies and skips npm aliases', () => {
  const lockV1 = {
    lockfileVersion: 1,
    dependencies: {
      koa: {
        version: '2.15.0',
        resolved: 'https://registry.npmmirror.com/koa/-/koa-2.15.0.tgz',
        dependencies: {
          cookies: {
            version: '0.8.0',
            resolved: 'https://registry.npmjs.org/cookies/-/cookies-0.8.0.tgz',
          },
          aliased: { version: 'npm:other@1.0.0' },
        },
      },
    },
  };

  const { packages } = extractNpmPackagesFromLockfile(lockV1);
  assert.deepEqual(packages, [
    { name: 'cookies', version: '0.8.0' },
    { name: 'koa', version: '2.15.0' },
  ]);
});

test('resolveAuthorizedRepoPath blocks unauthorized --workspace, ../ traversal, outside paths, and symlink escapes', () => {
  const tmpBase = fs.mkdtempSync(path.join(os.tmpdir(), 'audit-scan-test-'));
  const ws = path.join(tmpBase, 'ws');
  const outside = path.join(tmpBase, 'outside');
  fs.mkdirSync(path.join(ws, 'repo-a'), { recursive: true });
  fs.mkdirSync(outside, { recursive: true });
  fs.symlinkSync(outside, path.join(ws, 'escape-link'));

  try {
    const ok = resolveAuthorizedRepoPath(ws, 'repo-a', ws);
    assert.equal(ok, fs.realpathSync(path.join(ws, 'repo-a')));

    assert.throws(() => resolveAuthorizedRepoPath(outside, 'repo-a', ws), /Unauthorized --workspace/);
    assert.throws(() => resolveAuthorizedRepoPath(ws, '../outside', ws), /Unauthorized repo path/);
    assert.throws(() => resolveAuthorizedRepoPath(ws, outside, ws), /Unauthorized repo path/);
    assert.throws(() => resolveAuthorizedRepoPath(ws, 'escape-link', ws), /Symlink target escapes/);
  } finally {
    fs.rmSync(tmpBase, { recursive: true, force: true });
  }
});

test('scanFileContent flags docker compose hazards and accepts explicit bind vars', () => {
  const compose = `
services:
  bad:
    network_mode: host
    privileged: true
    ports:
      - "6673:6673"
      - "\${PRIMARY_BIND_HOST:-0.0.0.0}:6674:6674"
  good:
    ports:
      - "127.0.0.1:8080:8080"
      - "\${PRIMARY_BIND_HOST:?required}:6673:6673"
`;
  const findings = scanFileContent('demo', 'deploy/docker-compose.yml', compose);
  const rules = findings.map((f) => f.ruleId);
  assert.ok(rules.includes('DOCKER-HOST-NET'));
  assert.ok(rules.includes('DOCKER-PRIVILEGED'));
  assert.ok(rules.includes('DOCKER-PORT-WILDCARD'));
  assert.ok(rules.includes('DOCKER-DEFAULT-0000'));
  assert.equal(findings.filter((f) => f.ruleId === 'DOCKER-PORT-WILDCARD').length, 1);
});

test('scanFileContent flags unquoted nginx regex quantifier and accepts quoted regex', () => {
  const badNginx = `
server {
  listen 80;
  if ($host !~* ^192\\.168\\.[0-9]{1,3}\\.[0-9]{1,3}$) {
    return 444;
  }
}
`;
  const badFindings = scanFileContent('demo', 'deploy/nginx/default.conf', badNginx);
  assert.ok(badFindings.some((f) => f.ruleId === 'NGINX-UNQUOTED-QUANTIFIER'));
  assert.ok(badFindings.some((f) => f.ruleId === 'NGINX-SERVER-TOKENS'));

  const goodNginx = `
server {
  listen 80;
  server_tokens off;
  if ($host !~* "^192\\.168\\.[0-9]{1,3}\\.[0-9]{1,3}$") {
    return 444;
  }
}
`;
  const goodFindings = scanFileContent('demo', 'deploy/nginx/default.conf', goodNginx);
  assert.equal(goodFindings.length, 0);
});

test('scanFileContent flags shell curl secret argv but accepts curl -K - stdin', () => {
  const sh = `
#!/usr/bin/env bash
curl -fsS -X POST "$ALERT_WEBHOOK_URL" -d '{}'
printf 'url = "%s"\\n' "$ALERT_WEBHOOK_URL" | curl -fsS -K - -d '{}'
`;
  const findings = scanFileContent('demo', 'deploy/backup.sh', sh);
  assert.equal(findings.length, 1);
  assert.equal(findings[0].ruleId, 'SHELL-CURL-SECRET-ARG');
  assert.equal(findings[0].line, 3);
});

test('scanFileContent flags unpinned jwt.verify, unpinned AES-GCM decipher, wildcard CORS origins, and skips test files', () => {
  const badJs = `
const payload = jwt.verify(token, secret);
const ok = jwt.verify(token, secret, {
  algorithms: ['HS256'],
});
const badGcm = crypto.createDecipheriv('aes-256-gcm', key, iv);
const okGcm = crypto.createDecipheriv('aes-256-gcm', key, iv, {
  authTagLength: 16,
});
app.use(cors({ origin: '*' }));
app.use(cors({ origin: "*" }));
app.use(cors({ origin: true }));
app.use(cors({ origin: false }));
app.use(cors({ origin: 'https://example.com' }));
`;
  const findings = scanFileContent('demo', 'src/auth.js', badJs);
  assert.equal(findings.filter((f) => f.ruleId === 'JWT-UNPINNED-VERIFY').length, 1);
  assert.equal(findings.filter((f) => f.ruleId === 'GCM-UNPINNED-TAG').length, 1);
  assert.equal(findings.filter((f) => f.ruleId === 'CORS-WILDCARD-ORIGIN').length, 3);

  const testFindings = scanFileContent('demo', 'tests/auth.test.js', badJs);
  assert.equal(testFindings.length, 0);
});

test('queryOsvBatch handles offline, malformed length, pagination, partial batch failure without crash', async () => {
  const pkgs = [
    { name: 'koa', version: '2.15.0' },
    { name: 'lodash', version: '4.17.15' },
  ];

  const offlineRes = await queryOsvBatch(pkgs, { offline: true });
  assert.equal(offlineRes.status, 'offline');
  assert.equal(offlineRes.queried, 2);

  // Length mismatch -> error
  const badLen = await queryOsvBatch(pkgs, {
    fetchImpl: async () => ({ ok: true, json: async () => ({ results: [{}] }) }),
  });
  assert.equal(badLen.status, 'error');
  assert.match(badLen.error, /malformed batch response/i);

  // Pagination next_page_token -> fail-closed error
  const paged = await queryOsvBatch([{ name: 'koa', version: '2.15.0' }], {
    fetchImpl: async () => ({
      ok: true,
      json: async () => ({ results: [{ vulns: [{ id: 'GHSA-1' }], next_page_token: 'tok' }] }),
    }),
  });
  assert.equal(paged.status, 'error');
  assert.match(paged.error, /next_page_token/i);

  // Null result entry / non-array vulns / missing id -> fail-closed error
  const nullEntry = await queryOsvBatch([{ name: 'koa', version: '2.15.0' }], {
    fetchImpl: async () => ({ ok: true, json: async () => ({ results: [null] }) }),
  });
  assert.equal(nullEntry.status, 'error');
  const badVulnsType = await queryOsvBatch([{ name: 'koa', version: '2.15.0' }], {
    fetchImpl: async () => ({ ok: true, json: async () => ({ results: [{ vulns: 'bad' }] }) }),
  });
  assert.equal(badVulnsType.status, 'error');
  const missingId = await queryOsvBatch([{ name: 'koa', version: '2.15.0' }], {
    fetchImpl: async () => ({ ok: true, json: async () => ({ results: [{ vulns: [{}] }] }) }),
  });
  assert.equal(missingId.status, 'error');

  // Response body read timeout protection
  const bodyTimeout = await queryOsvBatch([{ name: 'koa', version: '2.15.0' }], {
    timeoutMs: 25,
    fetchImpl: async (_url, init) => ({
      ok: true,
      json: () =>
        new Promise((_resolve, reject) => {
          init.signal.addEventListener('abort', () => reject(new Error('aborted body')));
        }),
    }),
  });
  assert.equal(bodyTimeout.status, 'error');
  assert.match(bodyTimeout.error, /aborted body/);

  // Batch 1 succeeds with a hit, Batch 2 fails -> report must NOT crash on missing aliases/severity
  let call = 0;
  const partialFail = await queryOsvBatch(pkgs, {
    batchSize: 1,
    fetchImpl: async () => {
      call++;
      if (call === 1) {
        return { ok: true, json: async () => ({ results: [{ vulns: [{ id: 'GHSA-part-1' }] }] }) };
      }
      return { ok: false, status: 503 };
    },
  });
  assert.equal(partialFail.status, 'error');
  assert.equal(partialFail.vulns.length, 1);
  assert.deepEqual(partialFail.vulns[0].aliases, []);
  const md = formatMarkdownReport([
    {
      repo: 'demo',
      path: '/tmp/demo',
      exists: true,
      scannedFiles: 1,
      staticFindings: [],
      lockfiles: [{ file: 'package-lock.json', packages: 2 }],
      readErrors: [],
      skippedPrivatePackages: 0,
      osv: partialFail,
    },
  ]);
  assert.match(md, /GHSA-part-1/);
  assert.match(md, /ERROR: OSV HTTP 503/);
});

test('evaluateExitCode enforces Fail-Closed exit codes 3 (incomplete) and 2 (--fail-on incl. unknown)', () => {
  const cleanRepo = {
    repo: 'ok',
    exists: true,
    staticFindings: [],
    lockfiles: [{ file: 'package-lock.json', packages: 1 }],
    readErrors: [],
    osv: { status: 'ok', queried: 1, vulns: [], detailErrors: 0 },
  };
  assert.equal(evaluateExitCode([cleanRepo], { failOn: 'high' }), 0);

  // Missing repo -> 3
  assert.equal(evaluateExitCode([{ ...cleanRepo, exists: false }], {}), 3);
  // Broken lockfile -> 3
  assert.equal(
    evaluateExitCode([{ ...cleanRepo, lockfiles: [{ file: 'package-lock.json', packages: 0, error: 'bad json' }] }], {}),
    3
  );
  // OSV error -> 3
  assert.equal(
    evaluateExitCode([{ ...cleanRepo, osv: { status: 'error', queried: 1, vulns: [], error: '503' } }], {}),
    3
  );
  // Unknown severity on OSV hit + --fail-on high -> Fail-Closed exit 2
  assert.equal(
    evaluateExitCode(
      [{ ...cleanRepo, osv: { status: 'ok', queried: 1, vulns: [{ id: 'GHSA-x', severity: 'unknown' }], detailErrors: 1 } }],
      { failOn: 'high' }
    ),
    2
  );
});

test('parseArgs rejects unknown flags, empty --repos/--allow-registries, and invalid --fail-on levels', () => {
  assert.throws(() => parseArgs(['--bogus']), /Unknown or incomplete argument/);
  assert.throws(() => parseArgs(['--workspace', '--offline']), /Missing or invalid value/);
  assert.throws(() => parseArgs(['--repos', ',']), /at least one repository/);
  assert.throws(() => parseArgs(['--allow-registries', ',']), /at least one hostname/);
  assert.throws(() => parseArgs(['--fail-on', 'severe']), /Invalid --fail-on level/);
  assert.equal(evaluateExitCode([], {}), 3);
});

test('resolveDefaultWorkspace honors valid non-root absolute path and rejects root/relative values', () => {
  assert.equal(resolveDefaultWorkspace('/tmp/ci-audit-workspace', '/tmp/fallback'), '/tmp/ci-audit-workspace');
  assert.equal(resolveDefaultWorkspace('/', '/tmp/fallback'), '/tmp/fallback');
  assert.equal(resolveDefaultWorkspace('relative/path', '/tmp/fallback'), '/tmp/fallback');
  assert.equal(resolveDefaultWorkspace('', '/tmp/fallback'), '/tmp/fallback');
  assert.throws(() => resolveDefaultWorkspace('', '/'), /Refusing to use filesystem root/);
});

test('discoverDefaultRepos supports env override, single-repo root, and multi-repo child discovery', () => {
  assert.deepEqual(discoverDefaultRepos('/nonexistent', 'app-a, app-b'), ['app-a', 'app-b']);

  const singleRoot = fs.mkdtempSync(path.join(os.tmpdir(), 'audit-single-'));
  const multiRoot = fs.mkdtempSync(path.join(os.tmpdir(), 'audit-multi-'));
  try {
    fs.writeFileSync(path.join(singleRoot, 'package.json'), '{"name":"solo"}');
    assert.deepEqual(discoverDefaultRepos(singleRoot, ''), ['.']);

    fs.mkdirSync(path.join(multiRoot, 'svc-b'));
    fs.writeFileSync(path.join(multiRoot, 'svc-b', 'Dockerfile'), 'FROM node:22-alpine\n');
    fs.mkdirSync(path.join(multiRoot, 'svc-a'));
    fs.writeFileSync(path.join(multiRoot, 'svc-a', 'package.json'), '{"name":"a"}');
    fs.mkdirSync(path.join(multiRoot, 'notes-only'));
    fs.mkdirSync(path.join(multiRoot, '.hidden-repo'));
    fs.writeFileSync(path.join(multiRoot, '.hidden-repo', 'package.json'), '{}');
    assert.deepEqual(discoverDefaultRepos(multiRoot, ''), ['svc-a', 'svc-b']);
  } finally {
    fs.rmSync(singleRoot, { recursive: true, force: true });
    fs.rmSync(multiRoot, { recursive: true, force: true });
  }
});

test('resolveAuthorizedRoot pins env when set, allows explicit --workspace otherwise, and rejects root/relative env', () => {
  assert.equal(resolveAuthorizedRoot('/tmp/other-ws', ''), '/tmp/other-ws');
  assert.equal(resolveAuthorizedRoot('/tmp/other-ws', '/tmp/locked-root'), '/tmp/locked-root');
  assert.throws(() => resolveAuthorizedRoot('/tmp/other-ws', 'relative/root'), /Invalid AUDIT_AUTHORIZED_WORKSPACE/);
  assert.throws(() => resolveAuthorizedRoot('/tmp/other-ws', '/'), /refusing filesystem root/);
  assert.throws(() => resolveAuthorizedRoot('/', ''), /Refusing to use filesystem root/);
});

test('CLI exits 3 on empty workspace auto-discovery and supports explicit --workspace outside cwd when env unset', () => {
  const emptyWs = fs.mkdtempSync(path.join(os.tmpdir(), 'audit-empty-ws-'));
  const validWs = fs.mkdtempSync(path.join(os.tmpdir(), 'audit-valid-ws-'));
  const scriptPath = path.join(path.dirname(new URL(import.meta.url).pathname), 'audit-scan.mjs');
  const cleanEnv = { ...process.env };
  delete cleanEnv.AUDIT_AUTHORIZED_WORKSPACE;
  delete cleanEnv.AUDIT_DEFAULT_REPOS;
  try {
    let exitCode = 0;
    try {
      execFileSync(process.execPath, [scriptPath, '--workspace', emptyWs, '--offline'], {
        env: cleanEnv,
        stdio: 'pipe',
      });
    } catch (err) {
      exitCode = err.status;
    }
    assert.equal(exitCode, 3);

    fs.writeFileSync(path.join(validWs, 'package.json'), '{"name":"clean-app"}');
    const out = execFileSync(process.execPath, [scriptPath, '--workspace', validWs, '--offline', '--json'], {
      env: cleanEnv,
      encoding: 'utf8',
    });
    const parsed = JSON.parse(out);
    assert.equal(parsed.results.length, 1);
    assert.equal(parsed.results[0].exists, true);
  } finally {
    fs.rmSync(emptyWs, { recursive: true, force: true });
    fs.rmSync(validWs, { recursive: true, force: true });
  }
});
