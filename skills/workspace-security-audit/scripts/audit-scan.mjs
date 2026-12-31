#!/usr/bin/env node
/**
 * workspace-security-audit deterministic read-only scanner.
 * Zero external dependencies (Node 18+ built-ins only).
 *
 * Exit codes:
 *   0 - Scan completed cleanly (no --fail-on threshold breached)
 *   1 - Invalid CLI arguments or unauthorized path outside workspace
 *   2 - --fail-on severity threshold breached (or unknown OSV severity on hit)
 *   3 - Incomplete scan / Fail-Closed (missing repo, read error, bad lockfile, or OSV API error)
 */

import fs from 'node:fs';
import path from 'node:path';
import { pathToFileURL } from 'node:url';

export function resolveDefaultWorkspace(
  envValue = process.env.AUDIT_AUTHORIZED_WORKSPACE,
  fallbackDir = process.cwd()
) {
  if (typeof envValue === 'string' && envValue.trim() && path.isAbsolute(envValue.trim())) {
    const resolved = path.resolve(envValue.trim());
    if (resolved !== path.parse(resolved).root) {
      return resolved;
    }
  }
  const fb = path.resolve(fallbackDir);
  if (fb === path.parse(fb).root) {
    throw new Error('Refusing to use filesystem root as default workspace; pass --workspace <dir> or set AUDIT_AUTHORIZED_WORKSPACE');
  }
  return fb;
}

export function resolveAuthorizedRoot(
  workspaceOpt,
  envValue = process.env.AUDIT_AUTHORIZED_WORKSPACE
) {
  if (typeof envValue === 'string' && envValue.trim()) {
    const trimmed = envValue.trim();
    if (!path.isAbsolute(trimmed)) {
      throw new Error(`Invalid AUDIT_AUTHORIZED_WORKSPACE "${envValue}": must be a non-root absolute path`);
    }
    const resolved = path.resolve(trimmed);
    if (resolved === path.parse(resolved).root) {
      throw new Error('Invalid AUDIT_AUTHORIZED_WORKSPACE: refusing filesystem root');
    }
    return resolved;
  }
  const resolvedWs = path.resolve(workspaceOpt);
  if (resolvedWs === path.parse(resolvedWs).root) {
    throw new Error('Refusing to use filesystem root as --workspace');
  }
  return resolvedWs;
}

export const DEFAULT_WORKSPACE = resolveDefaultWorkspace();

const PROJECT_MARKERS = [
  'package.json',
  'package-lock.json',
  'pnpm-lock.yaml',
  'yarn.lock',
  'Dockerfile',
  'docker-compose.yml',
  'docker-compose.yaml',
];

function isProjectDir(dir) {
  return PROJECT_MARKERS.some((m) => fs.existsSync(path.join(dir, m)));
}

export function discoverDefaultRepos(workspaceDir, envRepos = process.env.AUDIT_DEFAULT_REPOS) {
  if (typeof envRepos === 'string' && envRepos.trim()) {
    const list = envRepos.split(',').map((s) => s.trim()).filter(Boolean);
    if (list.length > 0) return list;
  }
  if (!fs.existsSync(workspaceDir)) return [];
  if (isProjectDir(workspaceDir)) {
    return ['.'];
  }
  const entries = fs.readdirSync(workspaceDir, { withFileTypes: true });
  return entries
    .filter((ent) => ent.isDirectory() && !ent.name.startsWith('.'))
    .map((ent) => ent.name)
    .filter((name) => {
      const full = path.join(workspaceDir, name);
      return isProjectDir(full) || fs.existsSync(path.join(full, '.git'));
    })
    .sort();
}

export const DEFAULT_PUBLIC_REGISTRIES = [
  'registry.npmjs.org',
  'registry.npmmirror.com',
  'registry.npm.taobao.org',
  'registry.yarnpkg.com',
  'mirrors.huaweicloud.com',
  'mirrors.cloud.tencent.com',
  'registry.cnpmjs.org',
];

const IGNORE_DIRS = new Set([
  '.git',
  '.history',
  'node_modules',
  'dist',
  'build',
  'coverage',
  '.nuxt',
  '.next',
  '.cache',
  '.review',
  '.codegraph',
  'archive',
  'tmp',
  'vendor',
]);

const SEVERITY_ORDER = { critical: 4, high: 3, medium: 2, low: 1, info: 0 };

/**
 * Pure helper: resolve repo path and enforce strict containment inside both
 * workspaceRoot and authorizedRoot (default: DEFAULT_WORKSPACE).
 * Rejects out-of-scope --workspace, '../' traversal, outside absolute paths,
 * and symlink escapes.
 */
export function resolveAuthorizedRepoPath(workspaceRoot, repoArg, authorizedRoot = DEFAULT_WORKSPACE) {
  const isInside = (target, root) =>
    target === root || target.startsWith(root + path.sep);

  const realAuthorized = fs.existsSync(authorizedRoot)
    ? fs.realpathSync(authorizedRoot)
    : path.resolve(authorizedRoot);

  const realWorkspace = fs.existsSync(workspaceRoot)
    ? fs.realpathSync(workspaceRoot)
    : path.resolve(workspaceRoot);

  if (!isInside(realWorkspace, realAuthorized)) {
    throw new Error(`Unauthorized --workspace outside "${realAuthorized}": ${workspaceRoot}`);
  }

  const candidate = path.isAbsolute(repoArg)
    ? path.resolve(repoArg)
    : path.resolve(realWorkspace, repoArg);

  if (!isInside(candidate, realWorkspace)) {
    throw new Error(`Unauthorized repo path outside workspace "${realWorkspace}": ${repoArg}`);
  }

  if (fs.existsSync(candidate)) {
    const realCandidate = fs.realpathSync(candidate);
    if (!isInside(realCandidate, realWorkspace)) {
      throw new Error(`Symlink target escapes workspace "${realWorkspace}": ${repoArg} -> ${realCandidate}`);
    }
    return realCandidate;
  }

  return candidate;
}

/**
 * Pure helper: extract public npm (name, version) pairs from package-lock.json.
 * Handles npm lockfile v2/v3 ("packages") and v1 ("dependencies").
 * Only allows packages from allowlisted public registries (including domestic
 * mirrors like registry.npmmirror.com) to avoid leaking private registry package
 * names/versions to OSV.dev.
 */
export function extractNpmPackagesFromLockfile(lockJson, options = {}) {
  const excludeScopes = new Set(
    (options.excludeScopes || []).map((s) => (s.startsWith('@') ? s : `@${s}`))
  );
  const allowedRegistries = new Set(
    (options.allowRegistries && options.allowRegistries.length > 0
      ? options.allowRegistries
      : DEFAULT_PUBLIC_REGISTRIES
    ).map((h) => h.toLowerCase())
  );
  const dedup = new Map();
  let skippedPrivate = 0;

  const shouldSkipName = (name) => {
    if (!name || typeof name !== 'string') return true;
    for (const scope of excludeScopes) {
      if (name.startsWith(`${scope}/`)) return true;
    }
    return false;
  };

  const isPlainObj = (v) => Boolean(v) && typeof v === 'object' && !Array.isArray(v);
  if (!isPlainObj(lockJson)) {
    throw new Error('Malformed package-lock.json: root must be a JSON object');
  }
  if (lockJson.packages !== undefined && !isPlainObj(lockJson.packages)) {
    throw new Error('Malformed package-lock.json: "packages" must be an object');
  }
  if (lockJson.dependencies !== undefined && !isPlainObj(lockJson.dependencies)) {
    throw new Error('Malformed package-lock.json: "dependencies" must be an object');
  }
  if (lockJson.lockfileVersion !== undefined && ![1, 2, 3].includes(lockJson.lockfileVersion)) {
    throw new Error(`Malformed package-lock.json: unsupported lockfileVersion "${lockJson.lockfileVersion}"`);
  }
  const hasPackages = isPlainObj(lockJson.packages);
  const hasDependencies = isPlainObj(lockJson.dependencies);
  if (!hasPackages && !hasDependencies) {
    throw new Error('Malformed package-lock.json: missing packages/dependencies object');
  }
  // Valid npm v2/v3 lockfiles always contain at least the root "" object entry in packages
  if (hasPackages) {
    if (Object.keys(lockJson.packages).length === 0) {
      throw new Error('Malformed package-lock.json: "packages" object is empty');
    }
    if (!isPlainObj(lockJson.packages[''])) {
      throw new Error('Malformed package-lock.json: "packages" missing root "" entry');
    }
  }

  const checkResolved = (resolved) => {
    if (!resolved || typeof resolved !== 'string') return 'private';
    const trimmed = resolved.trim();
    if (!trimmed) return 'private';
    if (/^(file:|link:|workspace:|git\+|ssh:\/\/)/i.test(trimmed)) return 'local';
    if (/^https?:\/\//i.test(trimmed)) {
      try {
        const host = new URL(trimmed).hostname.toLowerCase();
        return allowedRegistries.has(host) ? 'ok' : 'private';
      } catch {
        return 'private';
      }
    }
    return 'private';
  };

  const record = (name, version, meta = {}) => {
    if (!name || !version || typeof version !== 'string') return;
    if (meta.link === true) return;
    if (shouldSkipName(name)) {
      skippedPrivate++;
      return;
    }
    const resolvedState = checkResolved(meta.resolved);
    if (resolvedState === 'private') {
      skippedPrivate++;
      return;
    }
    if (resolvedState === 'local') return;
    const cleanVer = version.trim();
    if (!cleanVer || /^(file:|link:|workspace:|git\+|npm:|https?:)/i.test(cleanVer)) return;
    dedup.set(`${name}@${cleanVer}`, { name, version: cleanVer });
  };

  if (hasPackages) {
    for (const [pkgPath, meta] of Object.entries(lockJson.packages)) {
      if (!isPlainObj(meta)) {
        throw new Error(`Malformed package-lock.json: packages["${pkgPath}"] must be an object`);
      }
      if (!pkgPath || meta.link === true) continue;
      const idx = pkgPath.lastIndexOf('node_modules/');
      if (idx === -1) continue; // local workspace member dir
      const name = meta.name || pkgPath.slice(idx + 'node_modules/'.length);
      record(name, meta.version, meta);
    }
  } else if (hasDependencies) {
    const walk = (deps) => {
      for (const [name, meta] of Object.entries(deps)) {
        if (!isPlainObj(meta)) {
          throw new Error(`Malformed package-lock.json: dependencies["${name}"] must be an object`);
        }
        record(name, meta.version, meta);
        if (meta.dependencies !== undefined) {
          if (!isPlainObj(meta.dependencies)) {
            throw new Error(`Malformed package-lock.json: dependencies["${name}"].dependencies must be an object`);
          }
          walk(meta.dependencies);
        }
      }
    };
    walk(lockJson.dependencies);
  }

  const packages = Array.from(dedup.values()).sort((a, b) =>
    `${a.name}@${a.version}`.localeCompare(`${b.name}@${b.version}`)
  );
  return { packages, skippedPrivate };
}

/**
 * Walk directory recursively collecting matching files while skipping IGNORE_DIRS
 * and symlinks. Records unreadable directories into errors[] (never silent).
 */
export function walkFiles(rootDir, predicate) {
  const files = [];
  const errors = [];
  const stack = [rootDir];
  while (stack.length > 0) {
    const current = stack.pop();
    let entries;
    try {
      entries = fs.readdirSync(current, { withFileTypes: true });
    } catch (err) {
      errors.push({ path: path.relative(rootDir, current) || '.', error: err?.message || String(err) });
      continue;
    }
    for (const entry of entries) {
      if (entry.isSymbolicLink()) continue;
      const fullPath = path.join(current, entry.name);
      if (entry.isDirectory()) {
        if (!IGNORE_DIRS.has(entry.name)) {
          stack.push(fullPath);
        }
      } else if (entry.isFile()) {
        if (predicate(fullPath, entry.name)) {
          files.push(fullPath);
        }
      }
    }
  }
  return { files: files.sort(), errors };
}

function isTestFile(relPath) {
  return (
    /(^|\/)(__tests__|tests?|spec|mocks?)(\/|$)/i.test(relPath) ||
    /\.(test|spec)\.[cm]?[jt]sx?$/i.test(relPath)
  );
}

/**
 * Pure helper: extract balanced parenthesized call starting at (lineIdx, openParenCol).
 * Bounded to 12 lines to stay deterministic on malformed syntax.
 */
function extractBalancedCall(lines, lineIdx, openParenCol) {
  let depth = 0;
  let out = '';
  const endLine = Math.min(lines.length, lineIdx + 12);
  for (let l = lineIdx; l < endLine; l++) {
    const text = lines[l];
    const startCol = l === lineIdx ? Math.max(0, openParenCol) : 0;
    for (let c = startCol; c < text.length; c++) {
      const ch = text[c];
      out += ch;
      if (ch === '(') depth++;
      else if (ch === ')') {
        depth--;
        if (depth === 0) return out;
      }
    }
    out += '\n';
  }
  return out;
}

function redactSnippet(rawLine) {
  return (rawLine || '')
    .trim()
    .replace(/((?:secret|password|token|api[_-]?key|authorization)\s*[:=]\s*['"])[^'"]{4,}(['"])/gi, '$1[REDACTED]$2')
    .slice(0, 160);
}

/**
 * Pure helper: scan a single file's content against deterministic static rules.
 */
export function scanFileContent(repoName, relPath, content) {
  const findings = [];
  const lines = content.split(/\r?\n/);
  const base = path.basename(relPath);
  const ext = path.extname(relPath).toLowerCase();

  const push = (ruleId, severity, lineNum, note) => {
    findings.push({
      ruleId,
      severity,
      repo: repoName,
      file: relPath,
      line: lineNum,
      snippet: redactSnippet(lines[lineNum - 1]),
      note,
    });
  };

  // 1. Docker Compose rules
  if (/^(docker-)?compose.*\.ya?ml$/i.test(base)) {
    let inPorts = false;
    let portsIndent = -1;
    for (let i = 0; i < lines.length; i++) {
      const raw = lines[i];
      const trimmed = raw.trim();
      if (!trimmed || trimmed.startsWith('#')) continue;
      const indent = raw.length - raw.trimStart().length;

      if (/\bnetwork_mode\s*:\s*["']?host["']?/i.test(trimmed)) {
        push('DOCKER-HOST-NET', 'high', i + 1, 'Container uses host network namespace; bypasses Docker network isolation.');
      }
      if (/\bprivileged\s*:\s*true\b/i.test(trimmed)) {
        push('DOCKER-PRIVILEGED', 'critical', i + 1, 'Container runs in privileged mode with full host capabilities.');
      }
      if (/:-0\.0\.0\.0\b/.test(trimmed)) {
        push('DOCKER-DEFAULT-0000', 'high', i + 1, 'Env default falls back to 0.0.0.0 wildcard bind; use required :? or explicit private IP.');
      }

      if (/^ports\s*:\s*$/.test(trimmed)) {
        inPorts = true;
        portsIndent = indent;
        continue;
      }
      if (inPorts) {
        if (indent <= portsIndent && !trimmed.startsWith('-')) {
          inPorts = false;
        } else if (trimmed.startsWith('-')) {
          const val = trimmed.replace(/^-\s*/, '').replace(/^["']|["']$/g, '').split('#')[0].trim();
          if (/^0\.0\.0\.0:/.test(val) || /^\d+:\d+/.test(val)) {
            push('DOCKER-PORT-WILDCARD', 'medium', i + 1, `Port mapping "${val}" binds all interfaces; verify if loopback/LAN bind IP is required.`);
          }
        }
      }
    }
  }

  // 2. Nginx config rules
  if (ext === '.conf' && /(nginx|conf\.d|sites-enabled|gateway)/i.test(relPath)) {
    let hasServerBlock = false;
    let hasServerTokensOff = false;
    for (let i = 0; i < lines.length; i++) {
      const trimmed = lines[i].trim();
      if (!trimmed || trimmed.startsWith('#')) continue;
      if (/^server\s*\{/.test(trimmed)) hasServerBlock = true;
      if (/server_tokens\s+off\s*;/.test(trimmed)) hasServerTokensOff = true;

      if (/^if\s*\([^)]*~[*!]?\s+[^"'\s)]*\{\d+/.test(trimmed)) {
        push('NGINX-UNQUOTED-QUANTIFIER', 'high', i + 1, 'Nginx if-regex contains unquoted {n} quantifier; must wrap regex in double quotes.');
      }
      if (/add_header\s+['"]?Access-Control-Allow-Origin['"]?\s+['"]?\*['"]?/i.test(trimmed)) {
        push('NGINX-CORS-WILDCARD', 'medium', i + 1, 'Nginx sets wildcard Access-Control-Allow-Origin *; verify no credentials/internal API exposure.');
      }
    }
    if (hasServerBlock && !hasServerTokensOff) {
      push('NGINX-SERVER-TOKENS', 'low', 1, 'Nginx server block does not explicitly declare "server_tokens off;".');
    }
  }

  // 3. Shell script rules
  if (ext === '.sh') {
    for (let i = 0; i < lines.length; i++) {
      const trimmed = lines[i].trim();
      if (!trimmed || trimmed.startsWith('#')) continue;
      if (/\bcurl\b/.test(trimmed) && /\$\{?[A-Z0-9_]*(WEBHOOK|TOKEN|SECRET|PASSWORD|API_KEY|AUTH)[A-Z0-9_]*\}?/.test(trimmed)) {
        if (!/\bcurl\b.*-K\s+-/.test(trimmed)) {
          push('SHELL-CURL-SECRET-ARG', 'medium', i + 1, 'curl passes secret/webhook variable via argv (visible in ps); prefer stdin config ("curl -K -").');
        }
      }
    }
  }

  // 4. JS/TS source rules (skip tests)
  if (/\.(?:[cm]?[jt]sx?|vue)$/i.test(relPath) && !isTestFile(relPath)) {
    for (let i = 0; i < lines.length; i++) {
      const trimmed = lines[i].trim();
      if (!trimmed || trimmed.startsWith('//') || trimmed.startsWith('*')) continue;

      const jwtMatch = /\bjwt\.verify\s*\(/.exec(trimmed);
      if (jwtMatch) {
        const callText = extractBalancedCall(lines, i, lines[i].indexOf(jwtMatch[0]) + jwtMatch[0].length - 1);
        if (!/\balgorithms\s*:/.test(callText)) {
          push('JWT-UNPINNED-VERIFY', 'high', i + 1, 'jwt.verify() call without explicit algorithms allowlist; pin e.g. { algorithms: ["HS256"] }.');
        }
      }

      const gcmMatch = /\bcreateDecipheriv\s*\(\s*['"]aes-256-gcm['"]/i.exec(trimmed);
      if (gcmMatch) {
        const callStart = lines[i].indexOf('(', lines[i].indexOf(gcmMatch[0]));
        const callText = extractBalancedCall(lines, i, callStart);
        if (!/\bauthTagLength\s*:\s*16\b/.test(callText)) {
          push('GCM-UNPINNED-TAG', 'high', i + 1, 'AES-256-GCM createDecipheriv() without explicit { authTagLength: 16 }; blocks truncated GCM tag forgery on Node 24.');
        }
      }

      if (/\borigin\s*:\s*(?:['"]\*['"]|true\b)/.test(trimmed)) {
        push('CORS-WILDCARD-ORIGIN', 'medium', i + 1, 'Permissive CORS origin ("*" or true); verify Fail-Closed production allowlist.');
      }

      if (/\bhttpOnly\s*:\s*false\b/i.test(trimmed)) {
        push('COOKIE-HTTPONLY-FALSE', 'medium', i + 1, 'Cookie explicitly sets httpOnly: false; verify not used for session/auth tokens.');
      }
      if (/\bsameSite\s*:\s*['"]none['"]/i.test(trimmed)) {
        const windowText = lines.slice(Math.max(0, i - 3), Math.min(lines.length, i + 4)).join('\n');
        if (!/\bsecure\s*:\s*true\b/i.test(windowText)) {
          push('COOKIE-SAMESITE-NONE-UNSECURE', 'high', i + 1, 'Cookie sets sameSite: "none" without secure: true.');
        }
      }

      if (/`[^`]*\b(SELECT|INSERT|UPDATE|DELETE)\b[^`]*\$\{[^}]+\}[^`]*`/i.test(trimmed)) {
        push('SQL-TEMPLATE-INTERP', 'medium', i + 1, 'Template literal interpolates expression into SQL string; manually verify identifier/clause allowlist.');
      }
    }
  }

  return findings;
}

/**
 * Query OSV.dev batch API for a list of { name, version } npm packages.
 * Enforces full-body timeout protection, strict response shape/length/pagination
 * checks, and always returns normalized vuln entries (never missing aliases/severity).
 */
export async function queryOsvBatch(packages, options = {}) {
  if (options.offline) {
    return { status: 'offline', queried: packages.length, vulns: [], detailErrors: 0 };
  }
  if (!packages || packages.length === 0) {
    return { status: 'ok', queried: 0, vulns: [], detailErrors: 0 };
  }

  const fetchImpl = options.fetchImpl || globalThis.fetch;
  if (typeof fetchImpl !== 'function') {
    return { status: 'error', queried: packages.length, vulns: [], detailErrors: 0, error: 'global fetch unavailable (require Node 18+)' };
  }

  const batchSize = options.batchSize || 400;
  const timeoutMs = options.timeoutMs || 15000;
  const hits = [];

  for (let offset = 0; offset < packages.length; offset += batchSize) {
    const chunk = packages.slice(offset, offset + batchSize);
    const body = {
      queries: chunk.map((p) => ({
        version: p.version,
        package: { name: p.name, ecosystem: 'npm' },
      })),
    };

    const controller = new AbortController();
    const timer = setTimeout(() => controller.abort(), timeoutMs);
    let data;
    try {
      const resp = await fetchImpl('https://api.osv.dev/v1/querybatch', {
        method: 'POST',
        headers: { 'content-type': 'application/json' },
        body: JSON.stringify(body),
        signal: controller.signal,
      });
      if (!resp.ok) {
        return {
          status: 'error',
          queried: packages.length,
          vulns: hits,
          detailErrors: 0,
          error: `OSV HTTP ${resp.status}`,
        };
      }
      data = await resp.json();
    } catch (err) {
      return {
        status: 'error',
        queried: packages.length,
        vulns: hits,
        detailErrors: 0,
        error: `OSV request/parse failed: ${err?.message || String(err)}`,
      };
    } finally {
      clearTimeout(timer);
    }

    if (!data || !Array.isArray(data.results) || data.results.length !== chunk.length) {
      return {
        status: 'error',
        queried: packages.length,
        vulns: hits,
        detailErrors: 0,
        error: `OSV malformed batch response (expected ${chunk.length} results, got ${Array.isArray(data?.results) ? data.results.length : 'non-array'})`,
      };
    }

    for (let i = 0; i < data.results.length; i++) {
      const entry = data.results[i];
      if (!entry || typeof entry !== 'object' || Array.isArray(entry)) {
        return {
          status: 'error',
          queried: packages.length,
          vulns: hits,
          detailErrors: 0,
          error: `OSV malformed result entry at index ${i}`,
        };
      }
      if (entry.next_page_token) {
        return {
          status: 'error',
          queried: packages.length,
          vulns: hits,
          detailErrors: 0,
          error: `OSV returned paginated results (next_page_token) for ${chunk[i].name}@${chunk[i].version}; fail-closed`,
        };
      }
      if (entry.vulns !== undefined && !Array.isArray(entry.vulns)) {
        return {
          status: 'error',
          queried: packages.length,
          vulns: hits,
          detailErrors: 0,
          error: `OSV malformed vulns field at index ${i} (expected array)`,
        };
      }
      const vulns = entry.vulns || [];
      const pkg = chunk[i];
      for (const v of vulns) {
        if (!v || typeof v !== 'object' || typeof v.id !== 'string' || !v.id.trim()) {
          return {
            status: 'error',
            queried: packages.length,
            vulns: hits,
            detailErrors: 0,
            error: `OSV malformed vuln entry missing id for ${pkg.name}@${pkg.version}`,
          };
        }
        hits.push({
          package: pkg.name,
          version: pkg.version,
          id: v.id,
          modified: v.modified || null,
          severity: 'unknown',
          summary: '',
          aliases: [],
        });
      }
    }
  }

  // Enrich unique vuln IDs with summary/severity/aliases (bounded concurrency, full-body timeout)
  const uniqueIds = Array.from(new Set(hits.map((h) => h.id)));
  const detailMap = new Map();
  let detailErrors = 0;
  const concurrency = 6;
  let idx = 0;
  const worker = async () => {
    while (idx < uniqueIds.length) {
      const id = uniqueIds[idx++];
      const controller = new AbortController();
      const timer = setTimeout(() => controller.abort(), timeoutMs);
      try {
        const r = await fetchImpl(`https://api.osv.dev/v1/vulns/${encodeURIComponent(id)}`, {
          signal: controller.signal,
        });
        if (r.ok) {
          const d = await r.json();
          const dbSev = d?.database_specific?.severity;
          detailMap.set(id, {
            summary: d?.summary || '',
            severity: normalizeSeverity(dbSev),
            aliases: Array.isArray(d?.aliases) ? d.aliases : [],
          });
        } else {
          detailErrors++;
        }
      } catch {
        detailErrors++;
      } finally {
        clearTimeout(timer);
      }
    }
  };
  await Promise.all(Array.from({ length: Math.min(concurrency, uniqueIds.length) }, worker));

  const enriched = hits.map((h) => {
    const det = detailMap.get(h.id);
    if (!det) return h;
    return {
      ...h,
      severity: det.severity,
      summary: det.summary,
      aliases: det.aliases,
    };
  });

  return { status: 'ok', queried: packages.length, vulns: enriched, detailErrors };
}

export function normalizeSeverity(raw) {
  if (!raw || typeof raw !== 'string') return 'unknown';
  const s = raw.toLowerCase();
  if (s === 'critical') return 'critical';
  if (s === 'high') return 'high';
  if (s === 'moderate' || s === 'medium') return 'medium';
  if (s === 'low') return 'low';
  return 'unknown';
}

export async function scanRepository(repoPath, options = {}) {
  const repoName = path.basename(repoPath);
  if (!fs.existsSync(repoPath)) {
    return {
      repo: repoName,
      path: repoPath,
      exists: false,
      scannedFiles: 0,
      staticFindings: [],
      lockfiles: [],
      readErrors: [],
      skippedPrivatePackages: 0,
      osv: null,
    };
  }

  // 1. Static scan
  const staticWalk = walkFiles(repoPath, (_full, name) => {
    const ext = path.extname(name).toLowerCase();
    return (
      /^(docker-)?compose.*\.ya?ml$/i.test(name) ||
      ext === '.conf' ||
      ext === '.sh' ||
      /\.(?:[cm]?[jt]sx?|vue)$/i.test(name)
    );
  });

  const readErrors = [...staticWalk.errors];
  const staticFindings = [];
  for (const fullPath of staticWalk.files) {
    const relPath = path.relative(repoPath, fullPath);
    let content;
    try {
      content = fs.readFileSync(fullPath, 'utf8');
    } catch (err) {
      readErrors.push({ path: relPath, error: err?.message || String(err) });
      continue;
    }
    staticFindings.push(...scanFileContent(repoName, relPath, content));
  }

  // 2. Lockfile discovery & OSV scan
  const lockWalk = walkFiles(repoPath, (_full, name) => name === 'package-lock.json');
  readErrors.push(...lockWalk.errors);
  const pkgMap = new Map();
  const lockfiles = [];
  let skippedPrivatePackages = 0;

  for (const lf of lockWalk.files) {
    const rel = path.relative(repoPath, lf);
    try {
      const parsed = JSON.parse(fs.readFileSync(lf, 'utf8'));
      const { packages, skippedPrivate } = extractNpmPackagesFromLockfile(parsed, options);
      skippedPrivatePackages += skippedPrivate;
      lockfiles.push({ file: rel, packages: packages.length, skippedPrivate });
      for (const p of packages) {
        pkgMap.set(`${p.name}@${p.version}`, p);
      }
    } catch (err) {
      lockfiles.push({ file: rel, packages: 0, error: err?.message || String(err) });
    }
  }

  const allPkgs = Array.from(pkgMap.values());
  const osv = await queryOsvBatch(allPkgs, options);

  return {
    repo: repoName,
    path: repoPath,
    exists: true,
    scannedFiles: staticWalk.files.length,
    staticFindings,
    lockfiles,
    readErrors,
    skippedPrivatePackages,
    osv,
  };
}

/**
 * Pure helper: determine Fail-Closed process exit code from scan results.
 *   3 = incomplete scan (missing repo, read error, broken lockfile, or OSV API error)
 *   2 = --fail-on threshold breached (unknown OSV severity conservatively breaches)
 *   0 = clean completion
 */
export function evaluateExitCode(results, options = {}) {
  if (!Array.isArray(results) || results.length === 0) return 3;
  const hasIncomplete = results.some(
    (r) =>
      !r.exists ||
      (r.readErrors && r.readErrors.length > 0) ||
      (r.lockfiles && r.lockfiles.some((lf) => Boolean(lf.error))) ||
      r.osv?.status === 'error'
  );
  if (hasIncomplete) return 3;

  if (options.failOn && SEVERITY_ORDER[options.failOn] !== undefined) {
    const threshold = SEVERITY_ORDER[options.failOn];
    const breached = results.some(
      (r) =>
        r.staticFindings.some((f) => (SEVERITY_ORDER[f.severity] || 0) >= threshold) ||
        (r.osv?.vulns || []).some((v) => {
          if (v.severity === 'unknown') return true; // Fail-Closed on unenriched advisory
          return (SEVERITY_ORDER[v.severity] || 0) >= threshold;
        })
    );
    if (breached) return 2;
  }

  return 0;
}

function escapeMdCell(str) {
  return String(str ?? '').replace(/\|/g, '\\|').replace(/\r?\n/g, ' ');
}

export function formatMarkdownReport(results) {
  const lines = [];
  lines.push('# Workspace Security Audit Baseline Scan');
  lines.push('');
  lines.push('| Repo | Files | Static Findings | Lockfiles (Pkgs) | OSV Status | OSV Vulns | Errors |');
  lines.push('| :--- | ---: | ---: | :--- | :--- | ---: | ---: |');

  const allStatic = [];
  const allOsv = [];
  const allErrors = [];

  for (const r of results) {
    if (!r.exists) {
      lines.push(`| ${escapeMdCell(r.repo)} | - | - | MISSING | skipped | - | 1 |`);
      allErrors.push(`${r.repo}: repository path missing (${r.path})`);
      continue;
    }
    const totalPkgs = r.osv?.queried ?? 0;
    const privNote = r.skippedPrivatePackages > 0 ? `, ${r.skippedPrivatePackages} private skipped` : '';
    const lfDesc = r.lockfiles.length > 0 ? `${r.lockfiles.length} (${totalPkgs}${privNote})` : '0';
    const osvStatus =
      r.osv?.status === 'error'
        ? `ERROR: ${escapeMdCell(r.osv.error)}`
        : r.osv?.detailErrors > 0
          ? `ok (${r.osv.detailErrors} detail err)`
          : (r.osv?.status || 'none');
    const osvCount = r.osv?.vulns?.length ?? 0;

    const repoErrors = [];
    for (const re of r.readErrors || []) repoErrors.push(`${r.repo}/${re.path}: ${re.error}`);
    for (const lf of r.lockfiles || []) {
      if (lf.error) repoErrors.push(`${r.repo}/${lf.file}: ${lf.error}`);
    }
    if (r.osv?.status === 'error') repoErrors.push(`${r.repo} OSV: ${r.osv.error}`);
    allErrors.push(...repoErrors);

    lines.push(
      `| ${escapeMdCell(r.repo)} | ${r.scannedFiles} | ${r.staticFindings.length} | ${escapeMdCell(lfDesc)} | ${osvStatus} | ${osvCount} | ${repoErrors.length} |`
    );

    for (const f of r.staticFindings) allStatic.push(f);
    for (const v of r.osv?.vulns || []) allOsv.push({ repo: r.repo, ...v });
  }

  if (allErrors.length > 0) {
    lines.push('');
    lines.push(`## Scan Errors / Incomplete Coverage (${allErrors.length})`);
    for (const e of allErrors) {
      lines.push(`- ${e}`);
    }
  }

  lines.push('');
  lines.push(`## OSV Dependency Advisories (${allOsv.length})`);
  if (allOsv.length === 0) {
    const anyOffline = results.some((r) => r.osv?.status === 'offline');
    if (allErrors.length > 0) {
      lines.push('- **INCOMPLETE SCAN**: Errors occurred during scanning; cannot confirm zero dependency vulnerabilities.');
    } else if (anyOffline) {
      lines.push('- **OFFLINE MODE**: OSV online advisory check was skipped.');
    } else {
      lines.push('- None detected.');
    }
  } else {
    allOsv.sort((a, b) => (SEVERITY_ORDER[b.severity] || 0) - (SEVERITY_ORDER[a.severity] || 0));
    for (const v of allOsv) {
      const aliases = Array.isArray(v.aliases) ? v.aliases : [];
      const sev = (v.severity || 'unknown').toUpperCase();
      const aliasStr = aliases.length > 0 ? ` (${aliases.join(', ')})` : '';
      lines.push(`- **[${sev}]** \`${v.repo}\` \`${v.package}@${v.version}\` — ${v.id}${aliasStr}: ${v.summary || 'No summary'}`);
    }
  }

  lines.push('');
  lines.push(`## Static Baseline Findings (${allStatic.length})`);
  if (allStatic.length === 0) {
    lines.push('- None detected.');
  } else {
    allStatic.sort((a, b) => (SEVERITY_ORDER[b.severity] || 0) - (SEVERITY_ORDER[a.severity] || 0));
    for (const f of allStatic) {
      lines.push(`- **[${f.severity.toUpperCase()}]** \`${f.ruleId}\` \`${f.repo}/${f.file}:${f.line}\` — ${f.note}`);
    }
  }

  return lines.join('\n') + '\n';
}

export function parseArgs(argv) {
  const opts = {
    workspace: DEFAULT_WORKSPACE,
    repos: null,
    offline: false,
    json: false,
    failOn: null,
    excludeScopes: [],
    allowRegistries: [],
  };
  const takeValue = (idx, flag) => {
    const val = argv[idx + 1];
    if (!val || val.startsWith('-')) {
      throw new Error(`Missing or invalid value for ${flag}`);
    }
    return val;
  };
  for (let i = 0; i < argv.length; i++) {
    const arg = argv[i];
    if (arg === '--offline') opts.offline = true;
    else if (arg === '--json') opts.json = true;
    else if (arg === '--workspace') { opts.workspace = takeValue(i, arg); i++; }
    else if (arg === '--repos') {
      const list = takeValue(i, arg).split(',').map((s) => s.trim()).filter(Boolean);
      if (list.length === 0) throw new Error('--repos must contain at least one repository name');
      opts.repos = list;
      i++;
    }
    else if (arg === '--fail-on') { opts.failOn = takeValue(i, arg).toLowerCase(); i++; }
    else if (arg === '--exclude-scopes') { opts.excludeScopes = takeValue(i, arg).split(',').map((s) => s.trim()).filter(Boolean); i++; }
    else if (arg === '--allow-registries') {
      const list = takeValue(i, arg).split(',').map((s) => s.trim()).filter(Boolean);
      if (list.length === 0) throw new Error('--allow-registries must contain at least one hostname');
      opts.allowRegistries = list;
      i++;
    }
    else if (arg === '--help' || arg === '-h') opts.help = true;
    else throw new Error(`Unknown or incomplete argument: ${arg}`);
  }
  if (opts.failOn && SEVERITY_ORDER[opts.failOn] === undefined) {
    throw new Error(`Invalid --fail-on level "${opts.failOn}". Expected one of: critical, high, medium, low, info`);
  }
  return opts;
}

async function main() {
  const opts = parseArgs(process.argv.slice(2));
  if (opts.help) {
    console.log(
      'Usage: node audit-scan.mjs [--workspace <dir>] [--repos <r1,r2,...>] [--offline] [--json] [--exclude-scopes <@scope>] [--allow-registries <host1,host2>] [--fail-on critical|high|medium|low]'
    );
    process.exit(0);
  }

  const authorizedRoot = resolveAuthorizedRoot(opts.workspace);
  // Enforce workspace containment before reading directory entries for auto-discovery
  resolveAuthorizedRepoPath(opts.workspace, '.', authorizedRoot);

  const targetNames = opts.repos || discoverDefaultRepos(opts.workspace);
  if (targetNames.length === 0) {
    console.error(
      `[audit-scan] incomplete coverage: no repositories discovered under "${opts.workspace}"; pass --repos <r1,r2,...> or set AUDIT_DEFAULT_REPOS`
    );
    process.exit(3);
  }
  const repoPaths = targetNames.map((r) => resolveAuthorizedRepoPath(opts.workspace, r, authorizedRoot));

  const results = [];
  for (const rp of repoPaths) {
    results.push(await scanRepository(rp, opts));
  }

  if (opts.json) {
    console.log(JSON.stringify({ generatedAt: new Date().toISOString(), results }, null, 2));
  } else {
    process.stdout.write(formatMarkdownReport(results));
  }

  const code = evaluateExitCode(results, opts);
  if (code !== 0) process.exit(code);
}

function isDirectExecution() {
  if (!process.argv[1]) return false;
  try {
    return import.meta.url === pathToFileURL(fs.realpathSync(process.argv[1])).href;
  } catch {
    return import.meta.url === pathToFileURL(process.argv[1]).href;
  }
}

if (isDirectExecution()) {
  main().catch((err) => {
    console.error(`[audit-scan] fatal: ${err?.message || err}`);
    process.exit(1);
  });
}
