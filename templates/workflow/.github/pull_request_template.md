## Summary / 改动说明

<!-- What changed & why; reference issues with Closes <ID> -->

## Verification / 验证

- `make verify` / `make verify-full`：<!-- paste summary line -->
- `make smoke` / `make e2e-p0`：<!-- required when touching covered UI pages or high-risk business flows; N/A otherwise -->
- `make risk`：<!-- high / low / none -->

## Review Executor / 审核执行方（required when risk=high）

- [ ] Codex
- [ ] Claude Code (Codex fallback)
- [ ] Independent review (both failed)
- [ ] Exempt (low-risk/docs)

## Scripted Business-Flow / UI Smoke（required when `.workflow/pr-checks.conf` matches）

- [ ] Core business-flow/UI smoke passed (`make smoke` / `make e2e-p0`)
<!-- Only for non-mandatory cases (e.g. offline/docs-only tweak): replace line above with [Smoke test skipped: reason] -->
