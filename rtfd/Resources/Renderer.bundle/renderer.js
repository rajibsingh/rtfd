(function () {
  "use strict";

  const rootEl = document.getElementById("rtfd-root");
  let lastRenderToken = 0;
  let scrollTimer = null;
  let mermaidLoadPromise = null;

  const COPY_ICON_SVG =
    '<svg viewBox="0 0 16 16" width="14" height="14" fill="none" stroke="currentColor" stroke-width="1.4" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true">' +
    '<rect x="5.25" y="5.25" width="8.5" height="8.5" rx="1.6"></rect>' +
    '<path d="M3.25 10.75H3a1.5 1.5 0 0 1-1.5-1.5V3A1.5 1.5 0 0 1 3 1.5h6.25a1.5 1.5 0 0 1 1.5 1.5v.25"></path>' +
    "</svg>";

  const CHECK_ICON_SVG =
    '<svg viewBox="0 0 16 16" width="14" height="14" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true">' +
    '<path d="M3.25 8.5 6.5 11.75 12.75 4.75"></path>' +
    "</svg>";

  function escapeHtml(str) {
    return String(str)
      .replace(/&/g, "&amp;")
      .replace(/</g, "&lt;")
      .replace(/>/g, "&gt;")
      .replace(/"/g, "&quot;");
  }

  function slugifyHeading(text) {
    return String(text)
      .toLowerCase()
      .replace(/<[^>]+>/g, "")
      .replace(/[^\w\s-]/g, "")
      .trim()
      .replace(/\s+/g, "-");
  }

  function ensureMermaidLoaded() {
    if (typeof window.mermaid !== "undefined") {
      return Promise.resolve(window.mermaid);
    }
    if (mermaidLoadPromise) {
      return mermaidLoadPromise;
    }
    mermaidLoadPromise = new Promise(function (resolve, reject) {
      const script = document.createElement("script");
      script.src = "rtfd-asset://bundle/vendor/mermaid.min.js";
      script.onload = function () {
        resolve(window.mermaid);
      };
      script.onerror = function () {
        mermaidLoadPromise = null;
        reject(new Error("Failed to load bundled Mermaid renderer."));
      };
      document.head.appendChild(script);
    });
    return mermaidLoadPromise;
  }

  // Extract LaTeX math while skipping fenced code blocks and inline code spans.
  // Early-returns in O(1) when no math delimiters appear in the document.
  function extractMathExpressions(markdown) {
    if (
      !markdown.includes("$") &&
      !markdown.includes("\\(") &&
      !markdown.includes("\\[")
    ) {
      return { markdown, tokens: [] };
    }

    const tokens = [];
    const chunks = [];

    function stash(tex, displayMode, rawOriginal) {
      const id = `RTFDMATHTOKEN${tokens.length}END`;
      tokens.push({ id, tex: tex.trim(), displayMode, rawOriginal });
      return id;
    }

    let i = 0;
    let literalStart = 0;
    const len = markdown.length;

    function flushLiteral(end) {
      if (end > literalStart) {
        chunks.push(markdown.slice(literalStart, end));
      }
    }

    while (i < len) {
      // Skip fenced code blocks (``` or ~~~) at start of line
      if (
        (i === 0 || markdown[i - 1] === "\n") &&
        (markdown.startsWith("```", i) || markdown.startsWith("~~~", i))
      ) {
        const fence = markdown.slice(i, i + 3);
        const endFence = markdown.indexOf("\n" + fence, i + 3);
        if (endFence !== -1) {
          const lineEnd = markdown.indexOf("\n", endFence + 4);
          i = lineEnd === -1 ? len : lineEnd + 1;
          continue;
        } else {
          i = len;
          break;
        }
      }

      // Skip inline code spans
      if (markdown[i] === "`") {
        let ticks = 0;
        while (i + ticks < len && markdown[i + ticks] === "`") ticks++;
        const closer = "`".repeat(ticks);
        const endTick = markdown.indexOf(closer, i + ticks);
        if (endTick !== -1) {
          i = endTick + ticks;
          continue;
        }
      }

      // Display math: $$ ... $$
      if (markdown.startsWith("$$", i) && (i === 0 || markdown[i - 1] !== "\\")) {
        const endIdx = markdown.indexOf("$$", i + 2);
        if (endIdx !== -1) {
          flushLiteral(i);
          const rawOrig = markdown.slice(i, endIdx + 2);
          chunks.push("\n\n" + stash(markdown.slice(i + 2, endIdx), true, rawOrig) + "\n\n");
          i = endIdx + 2;
          literalStart = i;
          continue;
        }
      }

      // Display math: \[ ... \]
      if (markdown.startsWith("\\[", i)) {
        const endIdx = markdown.indexOf("\\]", i + 2);
        if (endIdx !== -1) {
          flushLiteral(i);
          const rawOrig = markdown.slice(i, endIdx + 2);
          chunks.push("\n\n" + stash(markdown.slice(i + 2, endIdx), true, rawOrig) + "\n\n");
          i = endIdx + 2;
          literalStart = i;
          continue;
        }
      }

      // Inline math: \( ... \)
      if (markdown.startsWith("\\(", i)) {
        const endIdx = markdown.indexOf("\\)", i + 2);
        if (endIdx !== -1) {
          flushLiteral(i);
          const rawOrig = markdown.slice(i, endIdx + 2);
          chunks.push(stash(markdown.slice(i + 2, endIdx), false, rawOrig));
          i = endIdx + 2;
          literalStart = i;
          continue;
        }
      }

      // Inline math: $ ... $ (no leading/trailing space, single line, not escaped)
      if (
        markdown[i] === "$" &&
        markdown[i + 1] !== "$" &&
        markdown[i + 1] !== " " &&
        markdown[i + 1] !== "\t" &&
        markdown[i + 1] !== "\n" &&
        (i === 0 || markdown[i - 1] !== "\\")
      ) {
        let j = i + 1;
        let found = -1;
        while (j < len && markdown[j] !== "\n") {
          if (markdown[j] === "$" && markdown[j - 1] !== "\\" && markdown[j - 1] !== " ") {
            if (j + 1 < len && /\d/.test(markdown[j + 1])) {
              j++;
              continue;
            }
            found = j;
            break;
          }
          j++;
        }
        if (found !== -1 && found > i + 1) {
          flushLiteral(i);
          const rawOrig = markdown.slice(i, found + 1);
          chunks.push(stash(markdown.slice(i + 1, found), false, rawOrig));
          i = found + 1;
          literalStart = i;
          continue;
        }
      }

      i++;
    }

    flushLiteral(len);
    return { markdown: chunks.join(""), tokens };
  }

  function restoreRawTokenText(text, tokens) {
    if (!tokens || tokens.length === 0 || !text.includes("RTFDMATHTOKEN")) return text;
    let out = text;
    for (const token of tokens) {
      if (out.includes(token.id)) {
        out = out.replace(token.id, token.rawOriginal);
      }
    }
    return out;
  }

  function restoreMathExpressions(html, tokens) {
    if (tokens.length === 0 || !html.includes("RTFDMATHTOKEN")) return html;
    let result = html;
    for (const token of tokens) {
      if (!result.includes(token.id)) continue;
      let rendered;
      try {
        if (typeof katex !== "undefined") {
          rendered = katex.renderToString(token.tex, {
            displayMode: token.displayMode,
            throwOnError: false,
            strict: "ignore"
          });
          if (token.displayMode) {
            rendered = `<div class="rtfd-math-block">${rendered}</div>`;
          }
        } else {
          rendered = `<code>${escapeHtml(token.tex)}</code>`;
        }
      } catch (_) {
        rendered = `<span class="rtfd-math-error">${escapeHtml(token.tex)}</span>`;
      }
      result = result.replace(`<p>${token.id}</p>`, rendered);
      result = result.replace(token.id, rendered);
    }
    return result;
  }

  function renderFrontmatterHtml(entries) {
    if (!entries || entries.length === 0) return "";
    const rows = entries
      .map(
        (entry) =>
          `<tr><th>${escapeHtml(entry.key)}</th><td>${escapeHtml(entry.value)}</td></tr>`
      )
      .join("");
    return `<details class="rtfd-frontmatter" open><summary>Frontmatter</summary><table><tbody>${rows}</tbody></table></details>`;
  }

  // Configure marked once at shell boot instead of reallocating per render
  const markedRenderer = new marked.Renderer();

  markedRenderer.heading = function ({ tokens, depth }) {
    const html = this.parser.parseInline(tokens);
    const id = slugifyHeading(html);
    return `<h${depth} id="${escapeHtml(id)}">${html}</h${depth}>\n`;
  };

  markedRenderer.code = function ({ text, lang }) {
    const language = (lang || "").trim().toLowerCase();
    if (language === "mermaid") {
      return `<div class="rtfd-mermaid-block"><div class="mermaid">${escapeHtml(text)}</div></div>\n`;
    }

    let highlighted;
    if (language && typeof hljs !== "undefined" && hljs.getLanguage(language)) {
      try {
        highlighted = hljs.highlight(text, { language }).value;
      } catch (_) {
        highlighted = escapeHtml(text);
      }
    } else {
      highlighted = escapeHtml(text);
    }

    const langClass = language ? ` language-${escapeHtml(language)}` : "";
    return (
      `<div class="rtfd-code-block">` +
      `<pre><code class="hljs${langClass}">${highlighted}</code></pre>` +
      `<button type="button" class="rtfd-copy-button" aria-label="Copy code" title="Copy code">${COPY_ICON_SVG}</button>` +
      `</div>\n`
    );
  };

  markedRenderer.image = function ({ href, title, text }) {
    let resolvedSrc = (href || "").trim();
    if (resolvedSrc && !/^(https?:|data:|rtfd-asset:)/i.test(resolvedSrc)) {
      resolvedSrc = `rtfd-asset://project/?ref=${encodeURIComponent(resolvedSrc)}`;
    }
    const titleAttr = title ? ` title="${escapeHtml(title)}"` : "";
    return `<img src="${escapeHtml(resolvedSrc)}" alt="${escapeHtml(text || "")}"${titleAttr}>`;
  };

  markedRenderer.link = function ({ href, title, tokens }) {
    const label = this.parser.parseInline(tokens);
    const rawHref = href || "";
    const titleAttr = title ? ` title="${escapeHtml(title)}"` : "";
    return `<a href="${escapeHtml(rawHref)}" data-rtfd-href="${escapeHtml(rawHref)}"${titleAttr}>${label}</a>`;
  };

  marked.setOptions({
    gfm: true,
    breaks: false,
    renderer: markedRenderer
  });

  // Render top-level tokens while stamping exact UTF-16 body offsets onto each block element
  function buildAnnotatedDocumentFragment(originalMarkdown, safeMarkdown, mathTokens, frontmatter) {
    const fragment = document.createDocumentFragment();

    const fmHtml = renderFrontmatterHtml(frontmatter);
    if (fmHtml) {
      const fmWrap = document.createElement("div");
      fmWrap.innerHTML = fmHtml;
      while (fmWrap.firstChild) {
        fragment.appendChild(fmWrap.firstChild);
      }
    }

    const lexerTokens = marked.lexer(safeMarkdown);
    const links = lexerTokens.links || {};
    const scratchDiv = document.createElement("div");
    let bodyCursor = 0;

    for (let i = 0; i < lexerTokens.length; i++) {
      const tok = lexerTokens[i];
      if (tok.type === "space" || tok.type === "def") {
        continue;
      }

      const rawRestored = restoreRawTokenText(tok.raw || "", mathTokens);
      const trimmedProbe = rawRestored.trimStart();
      let blockOffset = bodyCursor;

      if (trimmedProbe.length > 0) {
        const firstLine = trimmedProbe.split("\n")[0];
        let found = originalMarkdown.indexOf(trimmedProbe, bodyCursor);
        if (found === -1 && firstLine.length > 0) {
          found = originalMarkdown.indexOf(firstLine, bodyCursor);
        }
        if (found !== -1) {
          blockOffset = found;
          bodyCursor = Math.min(originalMarkdown.length, found + Math.max(1, firstLine.length));
        }
      }

      const singleList = [tok];
      singleList.links = links;
      let blockHtml = marked.parser(singleList);
      blockHtml = restoreMathExpressions(blockHtml, mathTokens);

      scratchDiv.innerHTML = blockHtml;
      const blockLen = Math.max(1, trimmedProbe.length);

      while (scratchDiv.firstChild) {
        const child = scratchDiv.firstChild;
        if (child.nodeType === Node.ELEMENT_NODE) {
          child.setAttribute("data-rtfd-offset", String(blockOffset));
          child.setAttribute("data-rtfd-length", String(blockLen));
        }
        fragment.appendChild(child);
      }
    }

    return fragment;
  }

  // Locate the raw Markdown source offset corresponding to a right-click at (clientX, clientY)
  window.rtfdLocateClick = function (clientX, clientY) {
    const el = document.elementFromPoint(clientX, clientY);
    if (el && el.closest(".rtfd-frontmatter")) {
      return {
        isFrontmatter: true,
        isBlockStartOnly: true,
        blockBodyUTF16Offset: 0,
        blockBodyUTF16Length: 0,
        beforeText: "",
        afterText: ""
      };
    }

    let blockEl = el ? el.closest("[data-rtfd-offset]") : null;
    if (!blockEl) {
      // Fallback: find the nearest block vertically to the click point
      const blocks = rootEl.querySelectorAll("[data-rtfd-offset]");
      let bestDist = Infinity;
      for (let i = 0; i < blocks.length; i++) {
        const rect = blocks[i].getBoundingClientRect();
        const dist = clientY < rect.top ? rect.top - clientY : (clientY > rect.bottom ? clientY - rect.bottom : 0);
        if (dist < bestDist) {
          bestDist = dist;
          blockEl = blocks[i];
        }
      }
    }

    const blockOffset = blockEl ? parseInt(blockEl.getAttribute("data-rtfd-offset") || "0", 10) : 0;
    const blockLength = blockEl ? parseInt(blockEl.getAttribute("data-rtfd-length") || "0", 10) : 0;

    // Non-text elements (Mermaid, LaTeX math, SVG, images, copy button) land cleanly at block start
    const isNonText = Boolean(
      el && (
        el.tagName === "IMG" ||
        el.tagName === "SVG" ||
        el.closest(".rtfd-mermaid-block, .rtfd-math-block, .katex, .rtfd-copy-button, svg")
      )
    );
    if (isNonText || !blockEl) {
      return {
        isFrontmatter: false,
        isBlockStartOnly: true,
        blockBodyUTF16Offset: blockOffset,
        blockBodyUTF16Length: blockLength,
        beforeText: "",
        afterText: ""
      };
    }

    let beforeText = "";
    let afterText = "";
    if (document.caretRangeFromPoint) {
      const range = document.caretRangeFromPoint(clientX, clientY);
      if (range && range.startContainer && range.startContainer.nodeType === Node.TEXT_NODE) {
        const full = range.startContainer.textContent || "";
        const pos = Math.max(0, Math.min(full.length, range.startOffset));
        beforeText = full.slice(Math.max(0, pos - 28), pos);
        afterText = full.slice(pos, Math.min(full.length, pos + 28));
      }
    }

    return {
      isFrontmatter: false,
      isBlockStartOnly: false,
      blockBodyUTF16Offset: blockOffset,
      blockBodyUTF16Length: blockLength,
      beforeText,
      afterText
    };
  };

  // Vi scroll helper for Formatted view navigation
  window.rtfdViScroll = function (command) {
    switch (command) {
      case "down":
        window.scrollBy({ top: 64, behavior: "instant" });
        break;
      case "up":
        window.scrollBy({ top: -64, behavior: "instant" });
        break;
      case "halfDown":
        window.scrollBy({ top: Math.round(window.innerHeight * 0.5), behavior: "instant" });
        break;
      case "halfUp":
        window.scrollBy({ top: -Math.round(window.innerHeight * 0.5), behavior: "instant" });
        break;
      case "top":
        window.scrollTo({ top: 0, behavior: "instant" });
        break;
      case "bottom":
        window.scrollTo({ top: document.documentElement.scrollHeight, behavior: "instant" });
        break;
    }
  };

  // Intercept code copy buttons and link clicks via a single delegated handler
  document.addEventListener("click", function (event) {
    const copyBtn = event.target.closest(".rtfd-copy-button");
    if (copyBtn) {
      event.preventDefault();
      const wrapper = copyBtn.closest(".rtfd-code-block");
      const codeEl = wrapper ? wrapper.querySelector("pre > code") : null;
      const rawCode = codeEl ? (codeEl.textContent || "") : "";

      if (window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.rtfdCopyCode) {
        window.webkit.messageHandlers.rtfdCopyCode.postMessage(rawCode);
      } else if (navigator.clipboard && navigator.clipboard.writeText) {
        navigator.clipboard.writeText(rawCode).catch(function () {});
      }

      copyBtn.classList.add("copied");
      copyBtn.innerHTML = CHECK_ICON_SVG;
      copyBtn.setAttribute("aria-label", "Copied");
      copyBtn.setAttribute("title", "Copied");

      if (copyBtn._rtfdCopyTimer) {
        clearTimeout(copyBtn._rtfdCopyTimer);
      }
      copyBtn._rtfdCopyTimer = setTimeout(function () {
        copyBtn.classList.remove("copied");
        copyBtn.innerHTML = COPY_ICON_SVG;
        copyBtn.setAttribute("aria-label", "Copy code");
        copyBtn.setAttribute("title", "Copy code");
        copyBtn._rtfdCopyTimer = null;
      }, 1500);
      return;
    }

    const anchor = event.target.closest("a[data-rtfd-href]");
    if (!anchor) return;

    const rawHref = anchor.getAttribute("data-rtfd-href") || "";
    if (!rawHref) return;

    if (rawHref.startsWith("#")) {
      event.preventDefault();
      const targetId = decodeURIComponent(rawHref.slice(1));
      const target = document.getElementById(targetId) || document.getElementById(slugifyHeading(targetId));
      if (target) {
        target.scrollIntoView({ behavior: "smooth", block: "start" });
      }
      return;
    }

    event.preventDefault();
    if (window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.rtfdLink) {
      window.webkit.messageHandlers.rtfdLink.postMessage(rawHref);
    }
  });

  // Report debounced vertical scroll offset back to Swift for per-tab restoration
  window.addEventListener(
    "scroll",
    function () {
      if (scrollTimer) clearTimeout(scrollTimer);
      scrollTimer = setTimeout(function () {
        if (window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.rtfdScroll) {
          window.webkit.messageHandlers.rtfdScroll.postMessage(window.scrollY || 0);
        }
      }, 120);
    },
    { passive: true }
  );

  window.rtfdRender = async function (payload) {
    const token = ++lastRenderToken;
    const markdown = payload.markdown || "";
    const frontmatter = payload.frontmatter || [];
    const isDarkMode = Boolean(payload.isDarkMode);
    const scrollY = Number(payload.scrollY || 0);
    const fragment = payload.fragment || null;

    const { markdown: safeMarkdown, tokens: mathTokens } = extractMathExpressions(markdown);
    const docFragment = buildAnnotatedDocumentFragment(markdown, safeMarkdown, mathTokens, frontmatter);

    rootEl.replaceChildren(docFragment);

    // Lazy-load and execute Mermaid only when the document actually contains Mermaid blocks
    const mermaidNodes = rootEl.querySelectorAll(".mermaid");
    if (mermaidNodes.length > 0) {
      try {
        const mermaidLib = await ensureMermaidLoaded();
        if (token !== lastRenderToken) return;

        mermaidLib.initialize({
          startOnLoad: false,
          securityLevel: "strict",
          theme: isDarkMode ? "dark" : "default",
          fontFamily: '-apple-system, BlinkMacSystemFont, "SF Pro Text", sans-serif'
        });

        for (let idx = 0; idx < mermaidNodes.length; idx++) {
          if (token !== lastRenderToken) return;
          const node = mermaidNodes[idx];
          const source = node.textContent || "";
          const diagramId = `rtfd-mermaid-${token}-${idx}`;
          try {
            const { svg } = await mermaidLib.render(diagramId, source);
            if (token !== lastRenderToken) return;
            node.innerHTML = svg;
          } catch (err) {
            node.innerHTML = `<div class="rtfd-mermaid-error">Mermaid diagram error:\n${escapeHtml(err.message || String(err))}</div>`;
          }
        }
      } catch (err) {
        for (let idx = 0; idx < mermaidNodes.length; idx++) {
          mermaidNodes[idx].innerHTML = `<div class="rtfd-mermaid-error">${escapeHtml(err.message || String(err))}</div>`;
        }
      }
    }

    if (token !== lastRenderToken) return;

    if (fragment) {
      const target = document.getElementById(fragment) || document.getElementById(slugifyHeading(fragment));
      if (target) {
        target.scrollIntoView({ behavior: "instant", block: "start" });
        return;
      }
    }

    window.scrollTo(0, scrollY);
  };
})();
