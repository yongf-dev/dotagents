---
name: ui-layout-audit
description: >-
  Multi-viewport real-browser UI layout, wrapping, clipping, and overlap audit
  (zero-dependency Chrome CDP CLI + injectable browser audit function). Use when
  auditing web pages, forms, tables, or modals for unexpected single-line control
  wrapping, input placeholder/value clipping, horizontal overflow, ancestor
  container clipping, element overlap/occlusion, modal footer offscreen issues,
  or touch ergonomics across viewports (1440x900, 1024x768, 768x1024, 390x844).
---

# UI Multi-Viewport Layout, Wrapping & Occlusion Audit

## 1. When to Use

- Doing pre-release or post-fix visual/layout verification on any web app (React, Vue, Next.js, Django/HTMX, static HTML).
- Checking for single-line controls wrapping into 2+ lines, truncated input placeholders/values, clipped table action columns, overlapping form hints/buttons, or modal footers pushed below the fold at `1024×768`.
- Adding a reusable layout-regression gate to an existing Playwright/Puppeteer suite or running a quick zero-dependency audit against a live dev/staging URL.

## 2. Seven Layout Invariants Checked

1. **Single-line wrapping (`single_line_wrap` / `th_wrap` / `label_wrap`)**: Uses `Range.getClientRects()` clustered by line midpoint Y to count true visual lines on tabs, nav links, buttons, badges/tags/pills, `th`, and `label` (automatically skips multi-block card buttons containing `div/p/ul/br` and long checkbox/radio descriptions > 26 chars).
2. **Input placeholder / value clipping (`input_placeholder_clip` / `input_value_clip`)**: Measures rendered text width via Canvas 2D using the input's computed `font` against `clientWidth - paddingLeft - paddingRight` (tolerance `6px`).
3. **Viewport & container clipping (`page_horizontal_overflow` / `viewport_overflow` / `text_clipped` / `container_clip`)**: Checks `documentElement.scrollWidth > innerWidth + 2`, single-line controls with `scrollWidth > clientWidth + 4` under `overflow: hidden/clip`, and up to 6 ancestor layers with `overflowX: hidden/clip` cutting off child bounds.
4. **Element overlap / occlusion (`element_overlap`)**: Pairwise bounding-box intersection among visible inputs, selects, textareas, buttons, labels, hints, and badges; ignores ancestor-descendant pairs and different `position: fixed` layers; flags intersections `> 4×4px` covering `> 12%` of the smaller element's area.
5. **Modal footer first-screen visibility (`modal_footer_offscreen`)**: When `--scope` targets a modal/dialog, asserts `.modal-footer` / `.dialog-footer` / `.modal-actions` buttons stay within `window.innerHeight + 2`.
6. **Table layout, column width & row wrapping (`table_overflow_no_scroll` / `th_clipped` / `td_clipped` / `td_overlap` / `td_actions_wrap` / `td_wrap` / `col_width_skew`)**:
   - Column width skew (`col_width_skew`): per table (Element Plus header/body tables are paired), compares each column's actual width with the width its content needs; flags when ≥1 column is over-wide (actual > 2× need and surplus > 90px) while ≥2 other columns are packed tight (surplus ≤ 16px). Typical cause: many columns with fixed `width` and only 1–2 `min-width` columns absorbing all surplus. Fix: change numeric columns to `min-width` so surplus is shared proportionally.
   - Wide tables clipped by an `overflow: hidden` ancestor or overflowing the viewport without an `overflow-x: auto/scroll` wrapper (`table_overflow_no_scroll`).
   - Header cells (`th`) clipped because column width is narrower than header text (`th_clipped`).
   - Body cells (`td`) with `scrollWidth > clientWidth + 4` clipped without a `title` tooltip fallback (`td_clipped`), or child controls overflowing into adjacent columns (`td_overlap`).
   - Action-column buttons/links forced onto 2+ stacked rows (`td_actions_wrap`).
   - In-row text wrapping (`td_wrap`): automatically flags short/structured cells (≤ 16 chars, numbers/amounts/dates/codes, or `.nowrap`/`[data-nowrap]`) that wrap into 2+ lines; pass `--strict-table` to flag **all** wrapped cells except explicit `--ignore` allowlists.
7. **Optional touch ergonomics (`touch_target_small` / `input_font_small`)**: Enabled via `--check-touch` for tablet/mobile viewports (`height >= 44px`, input/select `fontSize >= 16px`).

## 3. Quick Start (Zero-Dependency CLI)

Bundled script: `scripts/audit_layout.mjs` (Node 22+/24 built-in `fetch` + `WebSocket` + local Chrome/Chromium on macOS or Linux, no `npm install`). Auto-detects macOS Chrome/Chromium and Linux `google-chrome` / `chromium` on `PATH` (or override via `--chrome-bin` / `CHROME_BIN`).

```bash
node ~/.gemini/config/skills/ui-layout-audit/scripts/audit_layout.mjs \
  --url "http://127.0.0.1:3000/" \
  --url "http://127.0.0.1:3000/settings" \
  --viewports "1440x900,1024x768" \
  --out-dir /tmp/ui_layout_audit
```

### Useful Options

- `--url <url>`: Repeatable; audits each URL across every configured viewport.
- `--urls-file <json>`: JSON array of URLs or `{ "url": "...", "label": "...", "scope": "#modal", "click": "#open-btn" }` objects.
- `--viewports <list>`: Comma-separated `WxH` list (default `1440x900,1024x768`).
- `--scope <selector>`: Audit only inside a container (e.g., modal/drawer) and check modal footer visibility.
- `--ignore <selector>`: Comma-separated CSS selectors to exclude from audit (e.g., `.allow-wrap,.rich-card-btn`).
- `--check-touch`: Also enforce `>=44px` touch target height and `>=16px` input font size.
- `--strict-table`: Enforce single-line cells across all table `<td>` elements (except `--ignore` allowlists) and flag clipped cells even if `title` is present.
- `--cookie <name=value>`: Repeatable cookie header injected via CDP `Network.setExtraHTTPHeaders`.
- `--spki <base64>`: Pin a self-signed CA SPKI hash (`--ignore-certificate-errors-spki-list`) without disabling TLS globally.
- `--chrome-bin <path>` / `CHROME_BIN`: Explicit Chrome/Chromium binary path (auto-detected on macOS and Linux by default).
- `--port <num>` / `CDP_PORT`: Local Chrome DevTools debugging port (default `9239`).
- `--out-dir <dir>`: Output directory for issue PNG screenshots and `report.json` (default `/tmp/ui_layout_audit`).
- Exit code: `0` when 0 layout issues and 0 console/page errors; `1` otherwise.

## 4. Playwright / Puppeteer Integration

Import `auditStrictLayout` directly from `scripts/audit_layout.mjs` and pass it to `page.evaluate`:

```js
import { auditStrictLayout } from "/path/to/dotagents/skills/ui-layout-audit/scripts/audit_layout.mjs";

const issues = await page.evaluate(auditStrictLayout, {
  scopeSelector: "", // or '[role="dialog"]'
  ignoreSelectors: [".allow-wrap"],
});
expect(issues, JSON.stringify(issues, null, 2)).toEqual([]);
```

## 5. Six Root-Cause CSS Rules & Table Display Standard

When fixing reported issues or building new pages/tables, apply root-cause CSS rather than patching pixel widths blindly:

### General Layout Rules
1. **Single-line controls**: Add `white-space: nowrap; flex-shrink: 0;` to nav tabs, buttons, badges, `th`, and action-column wrappers.
2. **Flex/Grid children**: Add `min-width: 0` on shrinking flex/grid items so inputs and titles do not force horizontal overflow.
3. **Input placeholders**: Keep toolbar/filter placeholders concise (≤ 6–8 CJK chars) or set an adequate `min-width`; move full instructions to helper text or tooltips.
4. **Modals on `1024×768`**: Use `max-height: 90vh; display: flex; flex-direction: column;` on the dialog and `overflow-y: auto; flex: 1; min-height: 0;` on the body so footer buttons stay visible on screen.
5. **Screen-only responsive rules**: Scope narrow-screen breakpoints to `@media screen and (max-width: ...)` so print layouts are unaffected.

### Table Display Standard (表格显示规范)
1. **Scroll wrapper mandatory**: Always wrap data tables in `.table-wrap { overflow-x: auto; max-width: 100%; }`; never clip wide tables with `overflow: hidden`.
2. **Header single-line & concise**: All `th` use `white-space: nowrap;`; keep header labels concise (2–6 CJK chars) and put long explanations in a tooltip rather than the header cell.
3. **Column width tiering** (avoid mixing many fixed `width` columns with only 1–2 flexible ones — use `min-width` on all columns so surplus is shared; `col_width_skew` checks this):
   - **Structured short columns** (ID/code, date/time, status badge, amount, quantity, person name): `white-space: nowrap;` + sensible `min-width` so values never split across lines.
   - **Numeric/date alignment**: Right-align amounts and quantities with `font-variant-numeric: tabular-nums;`.
   - **Long text columns** (notes, descriptions, addresses): Either allow clean wrapping with a defined `min-width` / `max-width` (mark `.allow-wrap` if using `--strict-table`), **or** apply `max-width` + `overflow: hidden; text-overflow: ellipsis; white-space: nowrap;` **together with** a `title` attribute so full text remains accessible on hover.
4. **Action column discipline**: Wrap action controls in `display: inline-flex; align-items: center; gap: 6px; flex-wrap: nowrap; white-space: nowrap;`. When a table scrolls horizontally on `1024×768`, optionally pin the action column with `position: sticky; right: 0;` + an opaque background and subtle left shadow so text never bleeds through.
5. **Fixed vs. auto layout**: Default to `table-layout: auto` for admin tables with mixed content; only use `table-layout: fixed` when every column has an explicit width budget verified at `1024×768` so headers and cells are never silently truncated.

## 6. Delivery Reporting

After running the audit and fixing issues, report:
- Audited URLs/modals and viewport matrix (e.g., `1440×900`, `1024×768`).
- Issue count before/after (`0` layout issues, `0` `console.error`, `0` `pageerror`) and path to `report.json` / screenshots if any.
