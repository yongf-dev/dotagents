#!/usr/bin/env node
/**
 * Zero-dependency multi-viewport real Chrome CDP layout, wrapping, clipping & overlap auditor.
 * Also exports `auditStrictLayout` for direct reuse inside Playwright / Puppeteer `page.evaluate()`.
 *
 * Requires: Node 22+/24 (built-in fetch + WebSocket) and local Google Chrome / Chromium.
 */
import { spawn, spawnSync } from "node:child_process";
import { existsSync, mkdirSync, readFileSync, realpathSync, rmSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import { fileURLToPath } from "node:url";

/**
 * Pure browser-side DOM & geometry audit function.
 * Safe to pass directly into `page.evaluate(auditStrictLayout, options)`.
 */
export function auditStrictLayout(options = {}) {
  const {
    scopeSelector = "",
    singleLineSelectors = [
      "nav a",
      ".nav-tab",
      ".underline-tab",
      ".tab-btn",
      "[role='tab']",
      ".btn",
      "button",
      ".badge",
      ".pill",
      ".tag",
      ".status-badge",
      "th",
      "label",
    ],
    ignoreSelectors = [],
    checkTouch = false,
    strictTable = false,
  } = options;

  const root = scopeSelector ? document.querySelector(scopeSelector) : document.body;
  if (!root) {
    return [{ type: "missing_scope", selector: scopeSelector, text: "", detail: "scope not found" }];
  }

  const results = [];
  const canvas = document.createElement("canvas");
  const ctx2d = canvas.getContext("2d");
  const ignoreSel = Array.isArray(ignoreSelectors) ? ignoreSelectors.filter(Boolean).join(", ") : "";

  function isIgnored(el) {
    return Boolean(ignoreSel && el.closest && el.closest(ignoreSel));
  }

  function isVisible(el) {
    if (!el || el.nodeType !== 1 || isIgnored(el)) return false;
    const r = el.getBoundingClientRect();
    if (r.width < 1 || r.height < 1) return false;
    let p = el;
    while (p && p !== document.body) {
      const st = getComputedStyle(p);
      if (st.display === "none" || st.visibility === "hidden" || parseFloat(st.opacity) === 0) {
        return false;
      }
      p = p.parentElement;
    }
    return true;
  }

  function shortSel(el) {
    const tid = el.getAttribute("data-testid");
    if (tid) return `[data-testid="${tid}"]`;
    if (el.id) return `#${el.id}`;
    const tag = el.tagName.toLowerCase();
    const cls = (typeof el.className === "string" ? el.className : "")
      .trim()
      .split(/\s+/)
      .filter(Boolean)
      .slice(0, 2)
      .join(".");
    const name = el.getAttribute("name");
    return tag + (cls ? `.${cls}` : "") + (name ? `[name="${name}"]` : "");
  }

  function cleanText(el) {
    return (el.innerText || el.textContent || el.getAttribute("placeholder") || el.value || "")
      .replace(/\s+/g, " ")
      .trim()
      .slice(0, 50);
  }

  function countTextLines(el) {
    const walker = document.createTreeWalker(el, NodeFilter.SHOW_TEXT);
    const tops = [];
    let node;
    while ((node = walker.nextNode())) {
      if (!node.nodeValue || !node.nodeValue.trim()) continue;
      const pe = node.parentElement;
      if (pe && !isVisible(pe)) continue;
      const range = document.createRange();
      range.selectNodeContents(node);
      const rects = range.getClientRects();
      for (const r of rects) {
        if (r.width < 1 || r.height < 1) continue;
        const midY = r.top + r.height / 2;
        if (!tops.some((y) => Math.abs(y - midY) < Math.max(6, r.height * 0.55))) {
          tops.push(midY);
        }
      }
    }
    return tops.length;
  }

  // 0. Page-level horizontal overflow
  if (!scopeSelector && document.documentElement.scrollWidth > window.innerWidth + 2) {
    const wide = Array.from(document.querySelectorAll("*"))
      .filter(isVisible)
      .map((el) => ({ el, r: el.getBoundingClientRect() }))
      .filter((x) => x.r.right > window.innerWidth + 2)
      .sort((a, b) => b.r.right - a.r.right)[0];
    results.push({
      type: "page_horizontal_overflow",
      selector: wide ? shortSel(wide.el) : "html",
      text: window.location.pathname,
      detail: `scrollWidth(${document.documentElement.scrollWidth}) > innerWidth(${window.innerWidth})` +
        (wide ? ` culpritRight=${Math.round(wide.r.right)}px` : ""),
    });
  }

  // 1. Single-line controls wrapping
  const singleLineList = Array.isArray(singleLineSelectors) ? singleLineSelectors.filter(Boolean).join(", ") : "";
  if (singleLineList) {
    const singleLineEls = Array.from(root.querySelectorAll(singleLineList)).filter(isVisible);
    for (const el of singleLineEls) {
      if (el.querySelector("div, p, ul, br")) continue;
      const txt = cleanText(el);
      if (!txt) continue;
      const tag = el.tagName.toLowerCase();
      const lines = countTextLines(el);
      if (lines > 1) {
        const isLongCheckboxLabel =
          tag === "label" &&
          el.querySelector('input[type="checkbox"], input[type="radio"]') &&
          txt.length > 26;
        if (isLongCheckboxLabel) continue;
        const r = el.getBoundingClientRect();
        results.push({
          type: tag === "label" ? "label_wrap" : tag === "th" ? "th_wrap" : "single_line_wrap",
          selector: shortSel(el),
          text: txt,
          detail: `折成 ${lines} 行 (w=${Math.round(r.width)}px, h=${Math.round(r.height)}px)`,
        });
      }
    }
  }

  // 2. Input placeholder & value clipping
  const inputs = Array.from(
    root.querySelectorAll('input:not([type="hidden"]):not([type="checkbox"]):not([type="radio"]):not([type="file"])')
  ).filter(isVisible);
  for (const inp of inputs) {
    const st = getComputedStyle(inp);
    const padL = parseFloat(st.paddingLeft) || 0;
    const padR = parseFloat(st.paddingRight) || 0;
    const availW = inp.clientWidth - padL - padR;
    if (availW <= 0) continue;
    ctx2d.font = st.font || `${st.fontSize} ${st.fontFamily}`;
    const ph = (inp.getAttribute("placeholder") || "").trim();
    if (ph && !inp.value) {
      const phW = ctx2d.measureText(ph).width;
      if (phW > availW + 6) {
        results.push({
          type: "input_placeholder_clip",
          selector: shortSel(inp),
          text: ph.slice(0, 50),
          detail: `placeholder需 ${Math.round(phW)}px > 可用宽 ${Math.round(availW)}px`,
        });
      }
    }
    if (inp.value) {
      const valW = ctx2d.measureText(inp.value).width;
      if (valW > availW + 6) {
        results.push({
          type: "input_value_clip",
          selector: shortSel(inp),
          text: inp.value.slice(0, 50),
          detail: `输入值需 ${Math.round(valW)}px > 可用宽 ${Math.round(availW)}px`,
        });
      }
    }
  }

  // 3. Viewport overflow, text clipping, ancestor overflow clipping
  const checkClipEls = Array.from(
    root.querySelectorAll('input:not([type="hidden"]), select, textarea, .btn, button, .badge, .pill, .tag, th, label')
  ).filter(isVisible);
  for (const el of checkClipEls) {
    const r = el.getBoundingClientRect();
    const st = getComputedStyle(el);
    if (r.right > window.innerWidth + 2 || r.left < -2) {
      results.push({
        type: "viewport_overflow",
        selector: shortSel(el),
        text: cleanText(el),
        detail: `超出视口 (left=${Math.round(r.left)}, right=${Math.round(r.right)}, vw=${window.innerWidth})`,
      });
    }
    if (["button", "a", "span", "th", "label"].includes(el.tagName.toLowerCase())) {
      if (
        el.scrollWidth > el.clientWidth + 4 &&
        (st.overflowX === "hidden" || st.overflowX === "clip" || st.textOverflow === "ellipsis")
      ) {
        results.push({
          type: "text_clipped",
          selector: shortSel(el),
          text: cleanText(el),
          detail: `文本被裁切 (scrollW=${el.scrollWidth} > clientW=${el.clientWidth})`,
        });
      }
    }
    let p = el.parentElement;
    let hops = 0;
    while (p && p !== document.body && hops < 6) {
      const pst = getComputedStyle(p);
      if (pst.overflowX === "hidden" || pst.overflowX === "clip") {
        const pr = p.getBoundingClientRect();
        if (pr.width > 10 && (r.right > pr.right + 4 || r.left < pr.left - 4)) {
          results.push({
            type: "container_clip",
            selector: shortSel(el),
            text: cleanText(el),
            detail: `被父容器 ${shortSel(p)} 横向裁切 (elRight=${Math.round(r.right)} > parentRight=${Math.round(pr.right)})`,
          });
          break;
        }
      }
      p = p.parentElement;
      hops++;
    }
  }

  // 4. Modal footer first-screen visibility (when auditing a modal scope)
  if (scopeSelector) {
    const footerBtns = Array.from(
      root.querySelectorAll('.modal-footer button, .modal-footer .btn, .dialog-footer button, .modal-actions button, .modal-actions .btn')
    ).filter(isVisible);
    for (const btn of footerBtns) {
      const r = btn.getBoundingClientRect();
      if (r.bottom > window.innerHeight + 2) {
        results.push({
          type: "modal_footer_offscreen",
          selector: shortSel(btn),
          text: cleanText(btn),
          detail: `弹窗底栏按钮超出首屏 (bottom=${Math.round(r.bottom)} > vh=${window.innerHeight})`,
        });
      }
    }
  }

  // 5. Pairwise element overlap / occlusion
  const overlapTargets = Array.from(
    root.querySelectorAll(
      'input:not([type="hidden"]):not([type="checkbox"]):not([type="radio"]), select, textarea, .btn, button, label, .field-hint, .help-text, .form-hint, small.muted, .badge, .pill'
    )
  )
    .filter(isVisible)
    .map((el) => ({ el, r: el.getBoundingClientRect() }))
    .filter((x) => x.r.width >= 8 && x.r.height >= 8);

  for (let i = 0; i < overlapTargets.length; i++) {
    const a = overlapTargets[i];
    for (let j = i + 1; j < overlapTargets.length; j++) {
      const b = overlapTargets[j];
      if (a.el.contains(b.el) || b.el.contains(a.el)) continue;
      const aPos = getComputedStyle(a.el).position;
      const bPos = getComputedStyle(b.el).position;
      if ((aPos === "fixed" || bPos === "fixed") && aPos !== bPos) continue;
      const iw = Math.min(a.r.right, b.r.right) - Math.max(a.r.left, b.r.left);
      const ih = Math.min(a.r.bottom, b.r.bottom) - Math.max(a.r.top, b.r.top);
      if (iw > 4 && ih > 4) {
        const interArea = iw * ih;
        const minArea = Math.min(a.r.width * a.r.height, b.r.width * b.r.height);
        if (interArea / minArea > 0.12) {
          results.push({
            type: "element_overlap",
            selector: `${shortSel(a.el)} ∩ ${shortSel(b.el)}`,
            text: `${cleanText(a.el)} / ${cleanText(b.el)}`,
            detail: `重叠 ${Math.round(iw)}x${Math.round(ih)}px`,
          });
        }
      }
    }
  }

  // 6. Table layout, column width clipping, row wrapping & overflow audit
  const tables = Array.from(root.querySelectorAll("table")).filter(isVisible);
  const structuredPattern = /^[\d\s.,:%¥$￥+\-/—()（）A-Za-z_#]+$/;
  for (const tbl of tables) {
    const tblRect = tbl.getBoundingClientRect();
    // 6a. Wide table without horizontal scroll wrapper
    let hasScrollWrapper = false;
    let clipAncestor = null;
    let p = tbl.parentElement;
    let hops = 0;
    while (p && p !== document.body && hops < 4) {
      const pst = getComputedStyle(p);
      if (pst.overflowX === "auto" || pst.overflowX === "scroll") {
        hasScrollWrapper = true;
        break;
      }
      if ((pst.overflowX === "hidden" || pst.overflowX === "clip") && !clipAncestor) {
        const pr = p.getBoundingClientRect();
        if (tblRect.right > pr.right + 4 || tbl.scrollWidth > p.clientWidth + 4) {
          clipAncestor = { el: p, pr };
        }
      }
      p = p.parentElement;
      hops++;
    }
    if (!hasScrollWrapper && clipAncestor) {
      results.push({
        type: "table_overflow_no_scroll",
        selector: shortSel(tbl),
        text: `tableW=${Math.round(tblRect.width)}px`,
        detail: `宽表被父容器 ${shortSel(clipAncestor.el)} 裁切且未包 overflow-x:auto (tableRight=${Math.round(tblRect.right)} > parentRight=${Math.round(clipAncestor.pr.right)})`,
      });
    } else if (!hasScrollWrapper && tblRect.right > window.innerWidth + 2) {
      results.push({
        type: "table_overflow_no_scroll",
        selector: shortSel(tbl),
        text: `tableW=${Math.round(tblRect.width)}px`,
        detail: `宽表超出视口且未包 overflow-x:auto (tableRight=${Math.round(tblRect.right)} > vw=${window.innerWidth})`,
      });
    }

    // 6b. Table header width / clipping check
    const ths = Array.from(tbl.querySelectorAll("th")).filter(isVisible);
    for (const th of ths) {
      const st = getComputedStyle(th);
      const padL = parseFloat(st.paddingLeft) || 0;
      const padR = parseFloat(st.paddingRight) || 0;
      const availW = th.clientWidth - padL - padR;
      const txt = cleanText(th);
      if (th.scrollWidth > th.clientWidth + 2) {
        results.push({
          type: "th_clipped",
          selector: shortSel(th),
          text: txt,
          detail: `表头列宽不足被裁切 (scrollW=${th.scrollWidth} > clientW=${th.clientWidth})`,
        });
      } else if (txt && availW > 0 && !th.querySelector("input, button, select")) {
        ctx2d.font = st.font || `${st.fontSize} ${st.fontFamily}`;
        const txtW = ctx2d.measureText(txt).width;
        if (txtW > availW + 6 && (st.overflowX === "hidden" || st.overflowX === "clip" || st.textOverflow === "ellipsis")) {
          results.push({
            type: "th_clipped",
            selector: shortSel(th),
            text: txt,
            detail: `表头文字需 ${Math.round(txtW)}px > 列可用宽 ${Math.round(availW)}px`,
          });
        }
      }
    }

    // 6c. Table body cell clipping, overlap & in-row wrapping check
    const rows = Array.from(tbl.querySelectorAll("tbody tr, tr")).filter(isVisible);
    const seenRows = new Set();
    for (const tr of rows) {
      if (seenRows.has(tr)) continue;
      seenRows.add(tr);
      const cells = Array.from(tr.children).filter((c) => c.tagName === "TD" && isVisible(c));
      for (let ci = 0; ci < cells.length; ci++) {
        const td = cells[ci];
        const tdRect = td.getBoundingClientRect();
        const st = getComputedStyle(td);
        const txt = cleanText(td);

        // Cell content clipped without tooltip/title fallback
        const hasTitle = Boolean(td.getAttribute("title") || td.querySelector("[title]"));
        const isClippedStyle =
          st.overflowX === "hidden" || st.overflowX === "clip" || st.textOverflow === "ellipsis";
        if (td.scrollWidth > td.clientWidth + 4 && (isClippedStyle || !hasTitle)) {
          if (!hasTitle || strictTable) {
            results.push({
              type: "td_clipped",
              selector: shortSel(td),
              text: txt,
              detail: `单元格列宽不足内容被遮挡 (scrollW=${td.scrollWidth} > clientW=${td.clientWidth})`,
            });
          }
        }

        // Child elements overflowing cell bounds into adjacent column
        const childControls = Array.from(td.querySelectorAll("a, button, .btn, .badge, .tag, .pill, input, select")).filter(isVisible);
        for (const ch of childControls) {
          const cr = ch.getBoundingClientRect();
          if (cr.right > tdRect.right + 4 || cr.left < tdRect.left - 4) {
            results.push({
              type: "td_overlap",
              selector: shortSel(ch),
              text: cleanText(ch) || txt,
              detail: `单元格内元素溢出列边界 (elRight=${Math.round(cr.right)} > tdRight=${Math.round(tdRect.right)})`,
            });
          }
        }

        // Action column buttons/links wrapped onto multiple rows inside a cell
        const actionControls = Array.from(td.querySelectorAll("button, .btn, a.action-link, a.btn-link")).filter(isVisible);
        if (actionControls.length >= 2) {
          const tops = actionControls.map((el) => el.getBoundingClientRect().top);
          const minTop = Math.min(...tops);
          const maxTop = Math.max(...tops);
          if (maxTop - minTop > 8) {
            results.push({
              type: "td_actions_wrap",
              selector: shortSel(td),
              text: txt,
              detail: `操作列 ${actionControls.length} 个按钮折成多行 (top差=${Math.round(maxTop - minTop)}px, w=${Math.round(tdRect.width)}px)`,
            });
          }
        }

        // In-row text wrapping check (skip multi-block structured cells with div/p/ul/br unless strictTable)
        if (!txt) continue;
        if (!strictTable && td.querySelector("div, p, ul, br")) continue;
        const lines = countTextLines(td);
        if (lines > 1) {
          const isExplicitNoWrap =
            td.classList.contains("nowrap") ||
            td.classList.contains("text-nowrap") ||
            td.hasAttribute("data-nowrap");
          const isShortOrStructured = txt.length <= 16 || structuredPattern.test(txt);
          if (strictTable || isExplicitNoWrap || isShortOrStructured) {
            results.push({
              type: "td_wrap",
              selector: shortSel(td),
              text: txt,
              detail: `表格行内折成 ${lines} 行 (w=${Math.round(tdRect.width)}px, h=${Math.round(tdRect.height)}px)`,
            });
          }
        }
      }
    }
  }

  // 6d. Column width skew: surplus width piled onto a few columns while others are packed tight.
  // Element Plus splits header/body into two <table>s: audit once from the body table, pairing header cells.
  for (const tbl of tables) {
    const epRoot = tbl.closest(".el-table");
    if (epRoot && tbl.closest(".el-table__header-wrapper, .el-table__footer-wrapper, .el-table__fixed, .el-table__fixed-right")) continue;
    const bodyRows = Array.from(tbl.querySelectorAll("tbody tr")).filter(isVisible).slice(0, 20);
    const headRow = epRoot ? epRoot.querySelector(".el-table__header-wrapper thead tr") : tbl.querySelector("thead tr");
    const colN = headRow ? headRow.children.length : bodyRows[0] ? bodyRows[0].children.length : 0;
    if (colN < 3 || bodyRows.length === 0) continue;
    const rowsForCols = [...(headRow ? [headRow] : []), ...bodyRows];
    const cols = [];
    for (let ci = 0; ci < colN; ci++) {
      let w = 0;
      let need = 0;
      for (const r of rowsForCols) {
        const c = r.children[ci];
        if (!c || c.colSpan > 1 || !isVisible(c)) continue;
        w = Math.max(w, c.getBoundingClientRect().width);
        const padOf = (el) => (parseFloat(getComputedStyle(el).paddingLeft) || 0) + (parseFloat(getComputedStyle(el).paddingRight) || 0);
        const inner = c.querySelector(".cell") || c;
        const range = document.createRange();
        range.selectNodeContents(inner);
        const contentW = Math.min(range.getBoundingClientRect().width, inner.scrollWidth);
        need = Math.max(need, contentW + padOf(c) + (inner !== c ? padOf(inner) : 0));
      }
      const label = headRow && headRow.children[ci] ? cleanText(headRow.children[ci]) : `col${ci + 1}`;
      cols.push({ w, need, label });
    }
    const tight = cols.filter((c) => c.w > 0 && c.w - c.need <= 16);
    const loose = cols.filter((c) => c.w > 0 && c.w - c.need > 90 && c.w > c.need * 2);
    // Dominant case: >=1 over-wide column AND >=2 columns packed tight (no breathing room)
    if (loose.length > 0 && tight.length >= 2) {
      results.push({
        type: "col_width_skew",
        selector: shortSel(tbl),
        text: loose.map((c) => c.label).join("/"),
        detail: `列宽分摊不均：${loose.map((c) => `${c.label} ${Math.round(c.w)}px(内容仅需${Math.round(c.need)}px)`).join("、")}；另有 ${tight.length} 列紧贴内容宽度。建议固定 width 列改 min-width 让余量按比例分摊`,
      });
    }
  }

  // 7. Optional touch ergonomics
  if (checkTouch) {
    const touchEls = Array.from(root.querySelectorAll('button, .btn, input:not([type="hidden"]), select, [role="tab"]')).filter(isVisible);
    for (const el of touchEls) {
      const r = el.getBoundingClientRect();
      if (r.height < 44) {
        results.push({
          type: "touch_target_small",
          selector: shortSel(el),
          text: cleanText(el),
          detail: `触控高度 ${Math.round(r.height)}px < 44px`,
        });
      }
    }
    for (const inp of inputs) {
      const fs = parseFloat(getComputedStyle(inp).fontSize) || 0;
      if (fs < 16) {
        results.push({
          type: "input_font_small",
          selector: shortSel(inp),
          text: cleanText(inp),
          detail: `输入框字号 ${fs}px < 16px`,
        });
      }
    }
  }

  // Deduplicate
  const seen = new Set();
  return results.filter((item) => {
    const k = `${item.type}|${item.selector}|${item.text}|${item.detail}`;
    if (seen.has(k)) return false;
    seen.add(k);
    return true;
  });
}

// ---------------- CLI Runner (Zero-dependency Chrome CDP) ----------------

function detectChromeBin() {
  if (process.env.CHROME_BIN) return process.env.CHROME_BIN;
  const macCandidates = [
    "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome",
    "/Applications/Chromium.app/Contents/MacOS/Chromium",
  ];
  for (const p of macCandidates) {
    if (existsSync(p)) return p;
  }
  const pathCandidates = [
    "google-chrome",
    "google-chrome-stable",
    "chromium",
    "chromium-browser",
  ];
  for (const bin of pathCandidates) {
    const res = spawnSync("which", [bin], { encoding: "utf-8" });
    if (res.status === 0 && res.stdout.trim()) return res.stdout.trim();
  }
  return macCandidates[0];
}

function parseCliArgs(argv) {
  const opts = {
    urls: [],
    urlsFile: "",
    viewports: "1440x900,1024x768",
    scope: "",
    ignore: "",
    outDir: "/tmp/ui_layout_audit",
    cookies: [],
    spki: "",
    checkTouch: false,
    strictTable: false,
    port: Number(process.env.CDP_PORT || 9239),
    chromeBin: detectChromeBin(),
  };
  for (let i = 2; i < argv.length; i++) {
    const a = argv[i];
    if (a === "--url") opts.urls.push(argv[++i]);
    else if (a === "--urls-file") opts.urlsFile = argv[++i];
    else if (a === "--viewports") opts.viewports = argv[++i];
    else if (a === "--scope") opts.scope = argv[++i];
    else if (a === "--ignore") opts.ignore = argv[++i];
    else if (a === "--out-dir") opts.outDir = argv[++i];
    else if (a === "--cookie") opts.cookies.push(argv[++i]);
    else if (a === "--spki") opts.spki = argv[++i];
    else if (a === "--port") opts.port = Number(argv[++i]);
    else if (a === "--chrome-bin") opts.chromeBin = argv[++i];
    else if (a === "--check-touch") opts.checkTouch = true;
    else if (a === "--strict-table") opts.strictTable = true;
    else if (a === "--help" || a === "-h") {
      console.log(`Usage: node audit_layout.mjs --url <url> [--url <url2>] [--urls-file targets.json]
  [--viewports 1440x900,1024x768] [--scope "#modal"] [--ignore ".allow-wrap"]
  [--check-touch] [--strict-table] [--cookie "sid=xxx"] [--spki <hash>]
  [--chrome-bin <path>] [--port 9239] [--out-dir /tmp/ui_layout_audit]
  Env overrides: CHROME_BIN, CDP_PORT`);
      process.exit(0);
    }
  }
  return opts;
}

class CdpClient {
  constructor(ws) {
    this.ws = ws;
    this.nextId = 1;
    this.pending = new Map();
    this.consoleErrors = [];
    this.pageErrors = [];
    ws.addEventListener("message", (ev) => {
      const msg = JSON.parse(ev.data.toString());
      if (msg.id && this.pending.has(msg.id)) {
        const { resolve, reject } = this.pending.get(msg.id);
        this.pending.delete(msg.id);
        if (msg.error) reject(new Error(msg.error.message));
        else resolve(msg.result);
      } else if (msg.method === "Runtime.exceptionThrown") {
        this.pageErrors.push(msg.params.exceptionDetails.text || "Runtime exception");
      } else if (msg.method === "Log.entryAdded" && msg.params.entry.level === "error") {
        this.consoleErrors.push(msg.params.entry.text);
      } else if (msg.method === "Runtime.consoleAPICalled" && msg.params.type === "error") {
        const txt = (msg.params.args || []).map((a) => a.value || a.description).join(" ");
        this.consoleErrors.push(txt);
      }
    });
  }

  send(method, params = {}) {
    const id = this.nextId++;
    return new Promise((resolve, reject) => {
      this.pending.set(id, { resolve, reject });
      this.ws.send(JSON.stringify({ id, method, params }));
    });
  }

  async evalJs(expression) {
    const res = await this.send("Runtime.evaluate", {
      expression,
      awaitPromise: true,
      returnByValue: true,
    });
    if (res.exceptionDetails) {
      throw new Error(`JS eval error: ${res.exceptionDetails.text}`);
    }
    return res.result ? res.result.value : undefined;
  }

  async setViewport(width, height) {
    await this.send("Emulation.setDeviceMetricsOverride", {
      width,
      height,
      deviceScaleFactor: 1,
      mobile: width <= 480,
    });
    await new Promise((r) => setTimeout(r, 150));
  }

  async navigate(url) {
    await this.send("Page.navigate", { url });
    for (let i = 0; i < 40; i++) {
      await new Promise((r) => setTimeout(r, 150));
      const rs = await this.evalJs("document.readyState");
      if (rs === "complete") break;
    }
    await new Promise((r) => setTimeout(r, 250));
  }

  async screenshot(filepath) {
    const { data } = await this.send("Page.captureScreenshot", { format: "png" });
    writeFileSync(filepath, Buffer.from(data, "base64"));
  }
}

async function waitForCdp(port) {
  for (let i = 0; i < 50; i++) {
    try {
      const r = await fetch(`http://127.0.0.1:${port}/json/list`);
      const list = await r.json();
      const page = list.find((t) => t.type === "page");
      if (page?.webSocketDebuggerUrl) return page.webSocketDebuggerUrl;
    } catch {
      // retry
    }
    await new Promise((r) => setTimeout(r, 150));
  }
  throw new Error(`Timed out waiting for Chrome DevTools on port ${port}`);
}

async function runCli() {
  const opts = parseCliArgs(process.argv);
  const targets = opts.urls.map((u) => ({ url: u, label: u, scope: opts.scope, click: "" }));
  if (opts.urlsFile) {
    const raw = JSON.parse(readFileSync(opts.urlsFile, "utf-8"));
    for (const item of raw) {
      if (typeof item === "string") targets.push({ url: item, label: item, scope: opts.scope, click: "" });
      else targets.push({ url: item.url, label: item.label || item.url, scope: item.scope ?? opts.scope, click: item.click || "" });
    }
  }
  if (targets.length === 0) {
    console.error("Error: provide at least one --url or --urls-file");
    process.exit(2);
  }

  const viewports = opts.viewports.split(",").map((s) => {
    const [w, h] = s.trim().split("x").map(Number);
    if (!w || !h) throw new Error(`Invalid viewport: ${s}`);
    return { w, h, label: `${w}x${h}` };
  });

  const ignoreSelectors = opts.ignore ? opts.ignore.split(",").map((s) => s.trim()).filter(Boolean) : [];
  mkdirSync(opts.outDir, { recursive: true });
  const profileDir = `/tmp/ui_layout_audit_chrome_${Date.now()}`;

  const chromeFlags = [
    "--headless=new",
    "--disable-gpu",
    "--no-first-run",
    "--no-default-browser-check",
    `--remote-debugging-port=${opts.port}`,
    `--user-data-dir=${profileDir}`,
  ];
  if (opts.spki) {
    chromeFlags.push(`--ignore-certificate-errors-spki-list=${opts.spki}`);
  }
  chromeFlags.push("about:blank");

  const chrome = spawn(opts.chromeBin, chromeFlags, { stdio: "ignore" });
  const allIssues = [];
  const checks = [];
  let shotIdx = 1;
  let fatalErr = null;
  let cdp = null;

  try {
    const wsUrl = await waitForCdp(opts.port);
    const ws = new WebSocket(wsUrl);
    await new Promise((res, rej) => {
      ws.addEventListener("open", res);
      ws.addEventListener("error", rej);
    });
    cdp = new CdpClient(ws);
    await cdp.send("Page.enable");
    await cdp.send("Runtime.enable");
    await cdp.send("Log.enable");
    if (opts.cookies.length > 0) {
      await cdp.send("Network.enable");
      await cdp.send("Network.setExtraHTTPHeaders", {
        headers: { Cookie: opts.cookies.join("; ") },
      });
    }

    for (const vp of viewports) {
      await cdp.setViewport(vp.w, vp.h);
      for (const target of targets) {
        await cdp.navigate(target.url);
        if (target.click) {
          await cdp.evalJs(`document.querySelector(${JSON.stringify(target.click)})?.click()`);
          await new Promise((r) => setTimeout(r, 250));
        }
        const evalOptions = {
          scopeSelector: target.scope || "",
          ignoreSelectors,
          checkTouch: opts.checkTouch,
          strictTable: opts.strictTable,
        };
        const issues = await cdp.evalJs(`(${auditStrictLayout.toString()})(${JSON.stringify(evalOptions)})`);
        const ok = issues.length === 0;
        let screenshot = "";
        if (!ok) {
          const safeName = `${String(shotIdx++).padStart(2, "0")}_${vp.label}_${target.label.replace(/[^a-zA-Z0-9\u4e00-\u9fa5]+/g, "_").slice(0, 40)}.png`;
          screenshot = join(opts.outDir, safeName);
          await cdp.screenshot(screenshot);
          for (const iss of issues) {
            allIssues.push({ viewport: vp.label, target: target.label, screenshot: safeName, ...iss });
          }
        }
        checks.push({ viewport: vp.label, target: target.label, ok, issueCount: issues.length, screenshot });
        console.log(`${ok ? "✅" : "❌"} [${vp.label}] ${target.label} -> ${issues.length} issue(s)`);
      }
    }
    ws.close();
  } catch (err) {
    fatalErr = err;
    console.error("Audit fatal error:", err.message);
  } finally {
    chrome.kill("SIGKILL");
    try {
      rmSync(profileDir, { recursive: true, force: true });
    } catch {
      // ignore cleanup error
    }
  }

  const consoleErrors = cdp ? cdp.consoleErrors : [];
  const pageErrors = cdp ? cdp.pageErrors : [];
  const report = {
    summary: {
      totalChecks: checks.length,
      passedChecks: checks.filter((c) => c.ok).length,
      issueCount: allIssues.length,
      consoleErrorCount: consoleErrors.length,
      pageErrorCount: pageErrors.length,
    },
    checks,
    issues: allIssues,
    consoleErrors,
    pageErrors,
  };
  const reportPath = join(opts.outDir, "report.json");
  writeFileSync(reportPath, JSON.stringify(report, null, 2));
  console.log(`\nReport written to ${reportPath}`);

  if (fatalErr || allIssues.length > 0 || consoleErrors.length > 0 || pageErrors.length > 0) {
    process.exit(1);
  }
}

const isDirectRun =
  Boolean(process.argv[1]) &&
  realpathSync(process.argv[1]) === realpathSync(fileURLToPath(import.meta.url));
if (isDirectRun) {
  runCli();
}
