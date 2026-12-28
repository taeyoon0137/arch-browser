// Page templates, tables and search records from taeyoon0137/design v1.6.1,
// site/build.mjs (MIT, guide/LICENSE-design). Run through scripts/build_site.py.
import { createHash } from 'node:crypto'
import { mkdirSync, readFileSync, writeFileSync } from 'node:fs'
import { dirname, join } from 'node:path'
import { fileURLToPath } from 'node:url'
import { changes } from './changes.mjs'
import { createHighlighter } from 'shiki'

// The words of code, colored by what they are, in the groups of Xcode. site.css has the colors. The last scope of a word is the most exact one.
const grammar = await createHighlighter({ themes: ['github-light-default'], langs: ['js', 'json', 'md', 'python', 'sh', 'swift'] })
const kinds = [
  [/^(comment|punctuation\.definition\.comment)/, 'note'],
  [/^(string|punctuation\.definition\.string|markup\.inline\.raw)/, 'text'],
  [/^(constant\.numeric|keyword\.other\.unit)/, 'num'],
  [/^(entity\.name\.tag|storage|constant\.language|variable\.language|markup\.heading|keyword\.(?!operator))/, 'word'],
  [/^(entity\.other\.attribute-name\.(class|id|pseudo)|entity\.name\.type|support\.type(?!\.property-name)|support\.class|entity\.other\.inherited)/, 'type'],
  [/^(entity\.other\.attribute-name|support\.type\.property-name|constant\.other\.option)/, 'attr'],
  [/^(entity\.name\.(function|command)|support\.function|variable\.(css|argument\.css))/, 'call'],
]
const kind = scopes => { for (const { scopeName } of scopes.toReversed()) { if (/^(meta\.embedded|meta\.template|punctuation\.definition\.template-expression)/.test(scopeName)) return; const found = kinds.find(([names]) => names.test(scopeName)); if (found) return found[1] } }
const colored = (text, lang) => grammar.codeToTokensBase(text, { lang, theme: 'github-light-default', includeExplanation: 'scopeName', tokenizeTimeLimit: 0 }).map(line => {
  const words = []
  for (const { content, scopes } of line.flatMap(token => token.explanation ?? [])) {
    const is = content.trim() ? kind(scopes) : words.at(-1)?.is
    if (words.at(-1)?.is === is && words.length) words.at(-1).content += content; else words.push({ is, content })
  }
  return words.map(({ is, content }) => { const html = content.replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;'); return is ? `<i class="is-${is}">${html}</i>` : html }).join('')
}).join('\n')

const here = dirname(fileURLToPath(import.meta.url)), root = join(here, '../..'), out = process.argv[2]
const { chapters, site, archive, size, revision } = JSON.parse(readFileSync(0, 'utf8'))
const repo = 'https://github.com/taeyoon0137/arch-browser', download = repo + '/releases/latest'
const load = (...path) => readFileSync(join(root, ...path), 'utf8')

const stamp = text => createHash('sha256').update(text).digest('hex').slice(0, 10)
const about = JSON.parse(readFileSync(join(here, 'about.json'), 'utf8'))
const said = {
  "Copy": "복사",
  "Text": "텍스트",
  "Release notes": "패치 노트",
  "New features and fixes in each version of Arch.": "Arch 버전별 새 기능과 수정 사항입니다.",
  "About": "소개",
  "Close": "닫기",
  "Skip to the text": "본문으로 건너뛰기",
  "Chapters": "장",
  "Back": "뒤로",
  "Sections": "목차",
  "Next chapter": "다음 장",
  "This page as Markdown": "Markdown으로 보기",
  "Search the guide": "플러그인 문서 검색",
  "Search": "검색",
  "Page not found": "페이지를 찾을 수 없습니다",
  "Check the address, or find the page here.": "주소를 확인하거나 여기에서 페이지를 찾아보세요.",
  "Download the guide": "지침 다운로드",
  "Download for macOS": "macOS용 다운로드",
  "Revision": "판본 ID",
  "Agents": "에이전트",
  "Plugins": "플러그인",
  "Page not found - Arch": "페이지를 찾을 수 없음 - Arch",
  "Arch – A sidebar-first browser for the Mac": "Arch – 사이드바 중심의 Mac용 브라우저",
  "Arch’s logo over a soft pink and violet light": "분홍빛과 보랏빛이 은은하게 움직이는 배경 위의 Arch 로고"
}
const out_ = {} // file: its text
const asset = path => `/plugins/assets/${path}?v=${stamp(readFileSync(join(here, 'assets', path)))}`
const picture = readFileSync(join(here, 'assets/share.gif')) // what a shared link shows. share/render.sh makes it. A GIF has its width and height at bytes 6 and 8

for (const language of ['en', 'ko']) {
  const ko = language === 'ko', order = chapters[language]
  const base_ = ko ? '/ko' : '', front = base_ + '/'
  const t = text => ko ? said[text] : text
  const wide_ = text => ko ? text.length + (text.match(/[\uac00-\ud7a3]/g)?.length ?? 0) * .7 : text.length // a Korean letter is almost as wide as two Latin ones
  const escape = text => text.replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;').replace(/"/g, '&quot;')
  const plain = html => html.replace(/<a class="here"[^>]*>.*?<\/a>/g, '').replace(/<[^>]+>/g, '').replace(/&lt;/g, '<').replace(/&gt;/g, '>').replace(/&quot;/g, '"').replace(/&#39;/g, "'").replace(/&ensp;|&nbsp;/g, ' ').replace(/&amp;/g, '&').replace(/\s+/g, ' ').trim()
  // In Korean, a name in code keeps the ending that follows it on its line.
  const held = html => html.replace(/(<code class="one">[^<]{1,24}<\/code>)([가-힣]+)/g, '<span class="held">$1$2</span>')
  const spoken = html => ko ? held(html) : html.split(/(<[^>]*>)/).map((part, n) => n % 2 ? part : part.replace(/[\u3131-\u318e\uac00-\ud7a3]+(?:[\s,.·~]+[\u3131-\u318e\uac00-\ud7a3]+)*/g, '<span lang="ko">$&</span>')).join('') // a screen reader changes its voice for Korean
  const listed = [[t('Plugins'), order.slice(0, 2)], [t('Agents'), order.slice(2)]]

  const symbol = name => `<svg class="symbol" fill="none" stroke="currentColor" stroke-width="1.5" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><use href="#${name}"/></svg>`
  const sprite = `<svg width="0" height="0" style="position:absolute" aria-hidden="true">
  <symbol id="s-search" viewBox="0 0 24 24"><circle cx="10.5" cy="10.5" r="6"/><path d="m15 15 5 5"/></symbol>
  <symbol id="s-close" viewBox="0 0 24 24"><path d="m6 6 12 12M18 6 6 18"/></symbol>
  <symbol id="s-more" viewBox="0 0 24 24"><path d="M5.5 12h.01M12 12h.01M18.5 12h.01" stroke-width="2.5"/></symbol>
  <symbol id="s-back" viewBox="0 0 24 24"><path d="m14.8 5-7 7 7 7"/></symbol>
  <symbol id="s-check" viewBox="0 0 24 24"><path d="m5 12.6 4.6 4.6L19 7.3"/></symbol>
  <symbol id="s-out" viewBox="0 0 12 12"><path d="M3.2 8.8 8.8 3.2M4.2 3.2h4.6v4.6"/></symbol>
  <symbol id="s-play" viewBox="0 0 24 24"><path fill="currentColor" stroke="none" d="M7 6.2v11.6c0 1 1.1 1.6 1.9 1.1l9.2-5.8c.8-.5.8-1.7 0-2.2L8.9 5.1C8.1 4.6 7 5.2 7 6.2z"/></symbol>
  <symbol id="s-pause" viewBox="0 0 24 24"><g fill="currentColor" stroke="none"><rect x="6.5" y="5.5" width="4" height="13" rx="1"/><rect x="13.5" y="5.5" width="4" height="13" rx="1"/></g></symbol>
  <symbol id="s-again" viewBox="0 0 24 24"><path stroke-width="2" d="M18.5 12a6.5 6.5 0 1 1-2.2-4.9"/><path fill="currentColor" d="M18.6 4.6v5h-5z"/></symbol>
  <symbol id="s-copy" viewBox="0 0 24 24"><rect x="8.5" y="8.5" width="11.5" height="12" rx="3"/><path d="M15.5 8.5v-2a3 3 0 0 0-3-3H7a3 3 0 0 0-3 3v6a3 3 0 0 0 3 3h1.5"/></symbol>
  </svg>`

  const found = [] // what the search knows: [kind, name, page, address, text]
  const [CHAPTER, SECTION, RULE, TOKEN, TEXT] = [0, 1, 2, 3, 4]
  for (const page of order) {
    const { url, sections } = page
    let section, atSection = 0
    const say = (kind, name, address, text) => found.push([kind, name, page.id, address, text])
    const at = () => section ? `${url}#${section.id}` : url
    const code = ({ lang, text }) => {
      const html = lang === 'text' ? escape(text) : colored(text, lang)
      say(TEXT, section?.name ?? page.title, at(), text.replace(/\s+/g, ' '))
      const lines = lang === 'text' ? html.split('\n').map(line => { const name = line.match(/^[^\s:]+:\s+/); return name ? `<span style="--name:${name[0].length}ch">${line}\n</span>` : `<span>${line}\n</span>` }).join('') : html // a long line goes on below its text, not below its name
      const name = { js: 'JavaScript', json: 'JSON', python: 'Python', md: 'Markdown', sh: 'Shell', swift: 'Swift', text: t('Text') }[lang]
      if (!name) throw new Error(`${page.title}: name the language of the code in build.mjs, not ${lang || 'none'}`)
      return `<div class="code${lang === 'text' ? ' words' : ''}"><div class="lang"><span>${name}</span><button class="icon scripted" type="button" aria-label="${t('Copy')}" data-copy><span class="swap">${symbol('s-copy')}${symbol('s-check')}</span></button></div><pre tabindex="0"><code>${lines}</code></pre></div>`
    }
    const table = ([heads, ...body]) => {
      const words = row => row.map(plain), longest = Math.max(...[heads, ...body].flatMap(row => words(row).map(wide_)))
      for (const row of body) say(TEXT, section?.name ?? page.title, at(), words(row).filter(Boolean).join(' – '))
      const short = heads.length > 2 && longest <= 24
      const prose = heads.map((_, n) => body.some(row => wide_(plain(row[n])) > 40))
      // Every column gets the room its words need. If that is more than there is, the short ones keep theirs and the long ones share the rest by the length of their texts.
      const all = [heads, ...body].map(words), needs = heads.map((_, n) => 20 + 7 * Math.max(...all.map(row => wide_(row[n]))))
      const fits = needs.reduce((a, b) => a + b) <= 800 // nearly or wholly: the browser, which knows the real widths, does it better
      let left = 688, long = heads.map((_, n) => n)
      for (let short_; (short_ = long.filter(n => needs[n] <= left / long.length)).length && short_.length < long.length;) { for (const n of short_) left -= needs[n]; long = long.filter(n => !short_.includes(n)) }
      const weight = n => Math.sqrt(all.slice(1).reduce((sum, row) => sum + wide_(row[n]), 0)), sum = long.reduce((sum, n) => sum + weight(n), 0)
      // A long column has room for its longest word before the rest is shared.
      const floor = n => Math.min(.85 * left / long.length, 20 + 8.6 * Math.max(...all.map(row => Math.max(...row[n].split(/\s+/).map(wide_))))), rest = left - long.reduce((sum, n) => sum + floor(n), 0)
      const shares = needs.map((need, n) => long.includes(n) ? floor(n) + rest * weight(n) / sum : need), total = shares.reduce((a, b) => a + b)
      const field = (html, n) => n ? `<td${prose[n] ? ' class="prose"' : ''}>${html}</td>` : `<th scope="row">${html}</th>`
      const table = `<table class="${short ? 'compare steps' : 'words'}" role="table"><thead role="rowgroup"><tr role="row">${heads.map((html, n) => `<th scope="col" role="columnheader"${short || fits ? '' : ` style="--share:${(100 * shares[n] / total).toFixed(1)}%"`}>${html}</th>`).join('')}</tr></thead><tbody role="rowgroup">${
        body.map(row => `<tr role="row">${row.map(field).join('')}</tr>`).join('')}</tbody></table>`
      return short ? `<div class="scroll" tabindex="0" role="group" aria-label="${escape(plain(heads.join(', ')))}">${table}</div>` : `<div class="cells c${Math.min(heads.length, 5)}" role="group" aria-label="${escape(plain(heads.join(', ')))}">${table}</div>`
    }
    page.description = plain(page.lead)
    say(CHAPTER, page.title, url, '')
    say(TEXT, page.title, url, page.description)
    const render = blocks => blocks.map(([kind, html]) => {
      if (kind === 'code') return code(html)
      if (kind === 'ul' || kind === 'ol') return `<${kind}>${html.map(item => `<li>${render(item)}</li>`).join('')}</${kind}>`
      if (kind === 'table') return table(html)
      if (kind.startsWith('h')) {
        section = sections[atSection++]
        say(SECTION, section.name, at(), '')
      } else {
        const text = plain(html)
        if (text) say(TEXT, section?.name ?? page.title, at(), text)
      }
      return html
    }).join('\n')
    page.body = render(page.blocks)
    if (page.id === 'plugins/agents/') page.head = `<div class="detail"><a class="main" href="${archive}" download><span>${t('Download the guide')}</span></a><p class="remark">${t('Revision')} <code class="one">${revision}</code>, ${size} KB</p></div>`
  }

  /* ---------- The pages ---------- */
  const field = `<div class="find scripted" role="search"><label class="search">${symbol('s-search')}<input type="search" aria-label="${t('Search the guide')}" placeholder="${t('Search')}" autocomplete="off" autocapitalize="off" spellcheck="false" enterkeyhint="search"></label><p class="unseen" role="status"></p></div>`
  const results = '<div class="results" hidden></div>'
  const names = (page, minor) => listed.map(([name, pages]) => {
    const rows = pages.map(entry => `<a href="${entry.url}"${entry === page ? ' aria-current="true"' : ''}><span>${escape(entry.title)}</span></a>${entry === page ? '<div class="list outline">' + page.sections.filter(({ depth }) => depth === 2).map(({ id, name }) => `<a class="part" href="#${id}"><span>${escape(name)}</span></a>`).join('') + '</div>' : ''}`).join('')
    return minor ? `<section><h2>${name}</h2><div class="list">${rows}</div></section>` : `<div class="set-of" role="group" aria-label="${name}"><p aria-hidden="true">${name}</p><div class="list">${rows}</div></div>`
  }).join('')
  const other = url => ko ? url.replace(/^\/ko/, '') || '/' : `/ko${url}` // the same page in the other language
  const change = url => `<a href="${other(url)}" hreflang="${ko ? 'en' : 'ko'}" lang="${ko ? 'en' : 'ko'}" data-language>${ko ? 'English' : '한국어'}</a>`
  const pictured = t('Arch’s logo over a soft pink and violet light')
  const shell = ({ title, share = title, description, url, body, raw, type = 'website', index = true, wait, extra = '' }) => spoken(`<!doctype html>
  <html lang="${ko ? 'ko' : 'en'}" data-design-gray="neutral">
  <meta charset="utf-8">
  <meta name="viewport" content="width=device-width, initial-scale=1, viewport-fit=cover">
  <title>${escape(title)}</title>
  <meta name="description" content="${escape(description)}">
  <meta name="color-scheme" content="light dark">
  <meta name="theme-color" content="#ffffff" media="(prefers-color-scheme: light)">
  <meta name="theme-color" content="#000000" media="(prefers-color-scheme: dark)">
  ${index ? `<link rel="canonical" href="${site}${url}">
  <link rel="alternate" hreflang="en" href="${site}${ko ? other(url) : url}">
  <link rel="alternate" hreflang="ko" href="${site}${ko ? url : other(url)}">
  <link rel="alternate" hreflang="x-default" href="${site}${ko ? other(url) : url}">
  <meta property="og:locale" content="${ko ? 'ko_KR' : 'en_US'}">
  <meta property="og:locale:alternate" content="${ko ? 'en_US' : 'ko_KR'}">
  <meta property="og:title" content="${escape(share)}">
  <meta property="og:description" content="${escape(description)}">
  <meta property="og:type" content="${type}">
  <meta property="og:url" content="${site}${url}">
  <meta property="og:site_name" content="Arch">
  <meta property="og:image" content="${site}${asset('share.gif')}">
  <meta property="og:image:type" content="image/gif">
  <meta property="og:image:width" content="${picture.readUInt16LE(6)}">
  <meta property="og:image:height" content="${picture.readUInt16LE(8)}">
  <meta property="og:image:alt" content="${escape(pictured)}">
  <meta name="twitter:card" content="summary_large_image">
  <meta name="twitter:image:alt" content="${escape(pictured)}">` : '<meta name="robots" content="noindex">'}
  <link rel="icon" href="/logo.svg" type="image/svg+xml">
  <link rel="icon" href="${asset('icon.png')}" type="image/png" sizes="96x96">
  <link rel="apple-touch-icon" href="${asset('touch-icon.png')}">
  ${raw ? `<link rel="alternate" type="text/markdown" href="${raw}" title="Markdown">\n` : ''}<style>@media (prefers-reduced-motion: no-preference) { @view-transition { navigation: auto } }</style>
  <link rel="stylesheet" href="${asset('tokens.css')}">
  <link rel="stylesheet" href="${asset('controls.css')}">
  <link rel="stylesheet" href="${asset('guide.css')}">
  <link rel="stylesheet" href="${asset('scenes.css')}">
  <link rel="stylesheet" href="${asset('home.css')}">${wait ? `
  <link rel="expect" href="#${wait}" blocking="render">` : ''}
  <script src="${asset('moves.js')}"></script><script src="${asset('scenes.js')}"></script>
  <script src="${asset('glow.js')}" defer></script><script src="${asset('home.js')}" defer></script>${extra}
  <body data-chapters="${order.map(page => page.url).join(' ')}" data-index="${base_}/search.json?v=INDEX" data-text="${base_}/search-text.json?v=TEXT">
  <div class="glow" aria-hidden="true"><canvas aria-hidden="true"></canvas></div>
  ${body}
  </html>
  `)
  const scripts = `<script src="${asset('guide.js')}"></script>`
  const skip = '<a class="skip" href="#reading">' + t('Skip to the text') + '</a>'
  const sheet = (id, title, inside) => `<dialog class="sheet" id="${id}" closedby="any" aria-labelledby="${id}-title"><div class="top"><h2 lang="en" id="${id}-title" tabindex="-1" autofocus>${title}</h2><button class="icon" type="button" aria-label="${t('Close')}" commandfor="${id}" command="close">${symbol('s-close')}</button></div>${inside}</dialog>`

  // The year stands in LICENSE only.
  const github = `<a href="${repo}">GitHub<svg class="symbol out" fill="none" stroke="currentColor" stroke-width="1.25" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><use href="#s-out"/></svg></a>`
  const rights = url => `<div class="rights"><p>Copyrights ${load('LICENSE').match(/Copyright \(c\) (\d+)/)[1]} Taeyoon Lee. <a href="${repo}/blob/main/LICENSE">MIT License</a>.</p><span>${change(url)}${github}</span></div>`
  const foot = url => `<footer class="foot">${rights(url)}</footer>`

  const book = (page, article, sections) => `<main class="split book">
  <nav class="chapters" aria-label="${t('Chapters')}"><div class="head">${field}</div>${results}<div class="names">${names(page)}</div></nav>
  ${article}
  </main>
  ${sheet('sections', 'Sections', `<nav class="list" aria-label="${t('Sections')}">${sections}</nav>`)}
  ${sheet('finder', 'Search', `${field}${results}<div class="names"></div>`)}`

  const chapterPage = page => {
    const next = order[order.indexOf(page) + 1], parts = page.sections.filter(({ depth }) => depth === 2)
    const sections = parts.map(({ id, name }) => `<a href="#${id}"><span>${escape(name)}</span></a>`).join('')
    const navTitle = chapters.en.find(entry => entry.id === page.id).title
    const article = `<article class="read" id="reading" tabindex="-1">
  <div class="top"><a class="icon" href="${front}" aria-label="${t('Back')}">${symbol('s-back')}</a><b><button type="button" commandfor="sections" command="show-modal" lang="en" aria-label="${escape(navTitle)}, sections"><span>${escape(navTitle)}</span><span class="more"></span></button></b><button class="icon scripted" type="button" aria-label="${t('Search the guide')}" data-search>${symbol('s-search')}</button></div>
  <header id="beginning"><h1><span class="titled">${escape(page.title)}</span></h1>${page.lead}${page.head ?? ''}${parts.length ? `<div class="panel jump"><button type="button" commandfor="sections" command="show-modal"><span>${t('Sections')}</span></button></div>` : ''}</header>
  ${page.body}
  <footer>${next ? `<nav class="panel" aria-label="${t('Next chapter')}"><a href="${next.url}" rel="next"><span><small>${t('Next chapter')}</small> <span class="titled">${escape(next.title)}</span></span></a></nav>` : ''}<p><a href="/${page.file}">${t('This page as Markdown')}</a></p></footer>
  </article>`
    const title = `${page.title} - Arch`, raw = `/${page.file}`
    // A chapter link can keep the site bar, search and the chapter list in place.
    out_[`${page.url.slice(1)}chapter.json`] = JSON.stringify({ title, description: page.description, raw, other: other(page.url), article: spoken(article), sections: spoken(sections) })
    return shell({
      title, description: page.description, url: page.url, raw, type: 'article', wait: 'beginning', // the names, their script and the title are there before the first picture, so they can travel to their places
      body: `${skip}${sprite}
  ${bar}
  ${scripts}
  ${book(page, article, sections)}${foot(page.url)}`,
    })
  }

  const summary = about[language][0]
  const told = about[language].map(words => {
    const lead = words.match(/^.+?[.](?=\s|$)/)?.[0] ?? words
    return `<p><b>${escape(lead)}</b>${escape(words.slice(lead.length))}</p>`
  }).join('')
  const ways = kind => `<a data-guides href="${base_}/plugins/">Plugins</a><a${kind} href="${base_}/changes/">Changes</a><a${kind} href="${download}">Download</a>`
  const bar = `<header class="site" lang="en"><a class="name" href="${front}"><span>Arch Browser</span></a><nav aria-label="Site"><a class="scripted" data-about href="#about" aria-expanded="false" aria-controls="told" aria-label="About"><span class="swap"><span>About</span><span>Close</span></span></a>${ways(' class="wide"')}<button class="icon others" type="button" aria-label="More" popovertarget="others">${symbol('s-more')}</button></nav><div popover id="others">${ways('')}</div></header>
  <section class="told" id="told" aria-label="${t('About')}" tabindex="-1" inert>${told}</section>`
  const chooser = `<div class="results" hidden></div><div class="names minor" id="names">${names(null, true)}</div>`

  const folder = ko ? 'ko/' : ''
  const home = `<main class="home" id="reading" tabindex="-1">
  <div class="layers">
  <div class="layer">
  <img id="mark" src="/logo.svg" width="48" height="48" alt="">
  <h1>Arch. Outlasting.</h1>
  <a class="download" href="${download}">${t('Download for macOS')}</a>
  </div>
  </div>
  </main>`
  const landing = { title: 'Arch – Arch. Outlasting.', share: t('Arch – A sidebar-first browser for the Mac'), description: summary, url: front }
  out_[`${folder}home.json`] = JSON.stringify({ ...landing, other: other(front), home: spoken(home) })
  out_[`${folder}book.json`] = JSON.stringify({ book: spoken(book(null, '', '')) })

  const pagesOut = {
    'index.html': shell({
      ...landing, wait: 'mark',
      body: `${skip}${sprite}
  ${bar}
  ${scripts}
  ${home}${foot(front)}` }),
    'changes/index.html': shell({
      title: t('Release notes') + ' – Arch', description: t('New features and fixes in each version of Arch.'), url: base_ + '/changes/',
      extra: `
  <link rel="stylesheet" href="${asset('changes.css')}">
  <script src="${asset('changes.js')}"></script>`,
      body: `${skip}${sprite}
  ${bar}
  ${scripts}
  <main class="changes" id="reading" tabindex="-1">
    <h1 lang="en">Arch Changes</h1>
    ${changes(join(root, 'Packages/ARCH/Sources/Browsing/Resources'), out, ko, escape)}
  </main>${foot(base_ + '/changes/')}` }),
    '404.html': shell({
      title: t('Page not found - Arch'), description: t('Check the address, or find the page here.'), url: `${base_}/404`, index: false,
      body: `${skip}${sprite}
  ${bar}
  ${scripts}
  <main class="home" id="reading" tabindex="-1"><header><div class="detail"><h1>${t('Page not found')}</h1><p>${t('Check the address, or find the page here.')}</p></div></header>${field}${chooser}</main>${foot(front)}` }),
  }
  for (const page of order) pagesOut[page.id + 'index.html'] = chapterPage(page)

  const kinds = order.map(page => [page.id, page.title])
  // The names come first, because they are a small file and answer most searches. The text follows.
  const entry = ([kind, name, page, address, text]) => [kind, name, kinds.findIndex(([id]) => id === page), address.split('#')[1] ?? '', kind === TOKEN && text !== name ? text : '']
  const named = found.filter(([kind]) => kind !== TEXT)
  const index = JSON.stringify({ pages: kinds, found: named.map(entry) })
  const inside = JSON.stringify({ texts: named.map(([kind, name, , , text]) => kind === RULE && text !== name ? text : 0), found: found.filter(([kind]) => kind === TEXT).map(one => [...entry(one).slice(0, 4), one[4] === one[1] ? '' : one[4]]) })
  out_[`${folder}search.json`] = index
  out_[`${folder}search-text.json`] = inside
  for (const [name, html] of Object.entries(pagesOut)) out_[folder + name] = html.replace('INDEX', stamp(index)).replace('TEXT', stamp(inside))
}

grammar.dispose()
for (const [path, text] of Object.entries(out_)) {
  mkdirSync(dirname(join(out, path)), { recursive: true })
  writeFileSync(join(out, path), text)
}
