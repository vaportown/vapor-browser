// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: FSL-1.1-MIT

import Foundation

/// A read of one selected, already loaded document. The source is always
/// the address WebKit committed, never a canonical URL supplied by the page.
public struct SessionArticle: Codable, Equatable, Sendable {
    public let documentId: String
    public let url: String
    public let title: String
    public let markdown: String

    public static func source(_ url: URL) -> String? {
        guard url.query == nil, url.fragment == nil,
              let source = BrowserHistoryPrivacy.location(url), source.utf8.count <= 2048 else { return nil }
        return source
    }

    public init?(documentId: String, address: URL, extraction: String) {
        struct Text: Decodable { let title: String; let markdown: String }
        guard UUID(uuidString: documentId) != nil, let url = Self.source(address),
              extraction.utf8.count <= 1024 * 1024,
              let text = try? JSONDecoder().decode(Text.self, from: Data(extraction.utf8)),
              let title = BrowserHistoryPrivacy.text(text.title, max: 480), title.utf8.count <= 512,
              !text.markdown.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        self.documentId = documentId
        self.url = url
        self.title = title
        self.markdown = text.markdown
    }

    /// Isolated-world DOM walk. Don't clone the document, activate embedded
    /// resources, read form values, or copy HTML or image URLs into Markdown.
    public static let script = #"""
    if (location.href !== expected || !['text/html','application/xhtml+xml'].includes(document.contentType)
        || document.readyState !== 'complete' || !document.body) return null;
    const ignore = 'script,style,noscript,template,aside,nav,footer,form,button,input,select,textarea,' +
      'iframe,object,embed,video,audio,canvas,svg,[hidden],[inert],[aria-hidden="true"],[contenteditable],' +
      '[role="navigation"],[role="banner"],[role="contentinfo"],[role="dialog"],[role="textbox"],' +
      '[role="complementary"],.ad,.ads,.advertisement,.comments,.related,.share,.social,.sidebar';
    function visible(element) {
      if (element.closest(ignore)) return false;
      for (let node = element; node; node = node.parentElement) {
        const style = getComputedStyle(node);
        if (style.display === 'none' || style.visibility !== 'visible' || style.opacity === '0') return false;
      }
      return true;
    }
    let remaining = 200000, nodes = 24000;
    const take = s => { if ((remaining -= s.length) < 0) throw Error(); return s; };
    const plain = s => s.replace(/[\\!`*_\[\]<>#|~]/g, '\\$&');
    const compact = s => s.replace(/\s+/g, ' ').trim();
    const space = s => '\n\n' + s.trim() + '\n\n';
    function read(node, depth = 0, raw = false) {
      if (--nodes < 0 || depth > 72) throw Error();
      if (node.nodeType === Node.TEXT_NODE) {
        const value = take(node.data).replace(/[\u0000-\u0008\u000b-\u001f\u007f-\u009f\u2028-\u202e\u2066-\u2069]/g,' ');
        return raw ? value : plain(value.replace(/\s+/g, ' '));
      }
      if (node.nodeType !== Node.ELEMENT_NODE || node.matches(ignore)) return '';
      const style = getComputedStyle(node);
      if (style.display === 'none' || style.visibility !== 'visible' || style.opacity === '0') return '';
      const tag = node.localName;
      if (tag === 'br') return '\n';
      if (tag === 'img') return node.alt ? ' (' + plain(compact(take(node.alt))) + ') ' : '';
      const pre = tag === 'pre' || tag === 'code';
      let content = '';
      for (const child of node.childNodes) content += read(child, depth + 1, raw || pre);
      if (raw || !content.trim()) return content;
      const label = compact(content);
      if (pre) {
        const fence = '`'.repeat(Math.max(tag === 'pre' ? 3 : 1, ...(content.match(/`+/g) || []).map(t => t.length + 1)));
        return tag === 'pre' ? space(fence + '\n' + content.trimEnd() + '\n' + fence) : fence + ' ' + label + ' ' + fence;
      }
      if (/^h[1-6]$/.test(tag)) return space('#'.repeat(+tag[1]) + ' ' + label);
      if (tag === 'a') {
        const href = node.getAttribute('href');
        if (!href || href.length > 2048) return content;
        let link;
        try { link = new URL(href, document.baseURI); } catch { return content; }
        if (!['http:', 'https:'].includes(link.protocol) || link.username || link.password ||
            link.search || link.hash || link.href.length > 2048) return content;
        return '[' + label + '](<' + take(link.href) + '>)';
      }
      if (tag === 'strong' || tag === 'b') return '**' + label + '**';
      if (tag === 'em' || tag === 'i') return '*' + label + '*';
      if (tag === 'blockquote') return space(content.trim().split('\n').map(l => '> ' + l).join('\n'));
      if (tag === 'li') return '\n' + (node.parentElement.localName === 'ol' ? '1. ' : '- ') + label;
      if (tag === 'td' || tag === 'th') return label + ' | ';
      if (tag === 'tr') return '\n| ' + label + (node.rowIndex === 0 ? '\n|' + ' --- |'.repeat(node.cells.length) : '');
      if (['p','div','section','article','ul','ol','figure','figcaption','table','dl','dt','dd'].includes(tag))
        return space(content);
      return content;
    }
    try {
      const roots = document.querySelectorAll('article,[role="article"],[itemprop="articleBody"],main,[role="main"]');
      if (roots.length > 64) return null;
      let root = null, score = 0;
      for (const candidate of roots) {
        if (!visible(candidate)) continue;
        const weight = candidate.matches('main,[role="main"]') ? 1 : 2;
        const length = Math.min(candidate.innerText.length, 200000) * weight;
        if (length > score) { root = candidate; score = length; }
      }
      if (!root && !roots.length && document.body.querySelector('p')) root = document.body;
      if (!root) return null;
      const markdown = read(root).trim().replace(/\n[ \t]+\n/g,'\n\n').replace(/\n{3,}/g,'\n\n');
      const heading = root.querySelector('h1');
      const title = compact((heading && visible(heading)
        ? heading.innerText : '') || document.title || location.hostname);
      return markdown && markdown.length <= 400000 ? JSON.stringify({title:title.slice(0,480), markdown}) : null;
    } catch { return null; }
    """#
}
