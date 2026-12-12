(function () {
  "use strict";

  const rootEl = document.getElementById("rtfd-root");
  let lastRenderToken = 0;
  let scrollTimer = null;
  let mermaidLoadPromise = null;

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

    function stash(tex, displayMode) {
      const id = `RTFDMATHTOKEN${tokens.length}END`;
      tokens.push({ id, tex: tex.trim(), displayMode });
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
          chunks.push("\n\n" + stash(markdown.slice(i + 2, endIdx), true) + "\n\n");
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
          chunks.push("\n\n" + stash(markdown.slice(i + 2, endIdx), true) + "\n\n");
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
          chunks.push(stash(markdown.slice(i + 2, endIdx), false));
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
          chunks.push(stash(markdown.slice(i + 1, found), false));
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

  function restoreMathExpressions(html, tokens) {
    if (tokens.length === 0) return html;
    let result = html;
    for (const token of tokens) {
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
      // Avoid expensive highlightAuto across all grammars for unlabeled blocks (logs, ASCII diagrams)
      highlighted = escapeHtml(text);
    }

    const langClass = language ? ` language-${escapeHtml(language)}` : "";
    return `<pre><code class="hljs${langClass}">${highlighted}</code></pre>\n`;
  };

  markedRenderer.image = function ({ href, title, text }) {
    let resolvedSrc = (href || "").trim();
    if (resolvedSrc && !/^(https?:|data:|rtfd-asset:)/i.test(resolvedSrc)) {
      // Delegate relative path resolution and traversal safety to Swift's MarkdownPathResolver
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

  // Intercept link clicks cleanly so relative links keep their original un-mutated href
  document.addEventListener("click", function (event) {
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
    let html = marked.parse(safeMarkdown);
    html = restoreMathExpressions(html, mathTokens);

    rootEl.innerHTML = renderFrontmatterHtml(frontmatter) + html;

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
