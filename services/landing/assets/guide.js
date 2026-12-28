/* Adapted from taeyoon0137/design, site/site.js.

MIT License

Copyright (c) 2026 taeyoon0137

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
*/

// Search, About, the present section and copying. How things arrive and move is in scenes.js.
{
  const root = document.documentElement, $ = (one, within = document) => within.querySelector(one), $$ = (all, within = document) => [...within.querySelectorAll(all)]
  root.classList.add('scripting')
  const korean = root.lang === 'ko', base = korean ? '/ko' : '', t = (text, ...parts) => (korean && {
    'Search inside the chapters is not available.': '지금은 장의 본문을 검색할 수 없습니다.', 'Try again': '다시 시도', 'There is more. Add a word to narrow it down.': '결과가 더 있습니다. 낱말을 더해 좁혀 보세요.',
    'Nothing with “{0}”.': '‘{0}’ 검색 결과가 없습니다.', 'Similar names': '비슷한 이름', 'Clear search': '검색어 지우기', '{0} results': '결과 {0}개', 'No results': '결과 없음',
    'Copied': '복사됨', 'Could not copy': '복사하지 못함', 'Could not copy.': '복사하지 못했습니다.',
  }[text] || text).replace(/\{(\d)\}/g, (_, n) => parts[n])
  const store = { get: key => { try { return JSON.parse(sessionStorage.getItem(key)) } catch { return null } }, set: (key, value) => { try { value === null ? sessionStorage.removeItem(key) : sessionStorage.setItem(key, JSON.stringify(value)) } catch {} } }
  const wide = () => matchMedia('(width >= 56rem) and (height >= 30rem)').matches
  const telling = () => root.classList.contains('telling') // About is open
  let current = location.pathname // the page that is shown. While another one loads, the address is ahead of it
  const came = performance.getEntriesByType('navigation')[0]?.type

  /* ---------- Search ---------- */

  // The names come first and are searched at once. The text of the chapters follows.
  let guide = null, asking = null, reading = null
  const load = (address, signal) => fetch(address, { signal }).then(answer => { if (!answer.ok) throw answer; return answer.json() }), entry = ([kind, name, page, hash, text]) => ({ kind, name, page, hash, text, low: even(name), all: even(text) })
  const ask = () => asking ??= load(document.body.dataset.index).then(({ pages, found }) => { guide = { pages, found: found.map(entry), whole: false } }).catch(() => { asking = null; throw 0 })
  const askText = () => reading ??= Promise.all([load(document.body.dataset.text), ask()]).then(([{ texts, found }]) => {
    texts.forEach((text, n) => { if (text) { guide.found[n].text = text; guide.found[n].all = even(text) } })
    guide.found.push(...found.map(entry)); guide.whole = true
  }).catch(() => { reading = null; throw 0 })
  const even = text => text.toLowerCase().replace(/[-\u2013]/g, ' ').replace(/[\u2018\u2019]/g, "'").normalize('NFC') // the same length, so a place in one is a place in the other
  const safe = text => text.replace(/[&<>"]/g, sign => `&#${sign.charCodeAt()};`)
  const lit = (text, words) => { // the found letters stay dark
    const low = even(text), marks = []
    for (const word of words) for (let at = low.indexOf(word); at >= 0; at = low.indexOf(word, at + word.length)) marks.push([at, at + word.length])
    marks.sort((a, b) => a[0] - b[0])
    let html = '', end = 0
    for (const [from, to] of marks) { if (to <= end) continue; const start = Math.max(from, end); html += safe(text.slice(end, start)) + `<mark>${safe(text.slice(start, to))}</mark>`; end = to }
    return html + safe(text.slice(end))
  }
  const close = text => text.replace(/\s/g, ''), hangul = /[\uac00-\ud7a3]/
  const rank = (entry, words, whole) => {
    const how = place(entry, words, whole)
    if (how >= 0 || !hangul.test(whole)) return how
    // In Korean, spaces make no difference.
    const one = close(whole)
    return one.length < 2 ? -1 : (entry.low_ ??= close(entry.low)).includes(one) ? 3 : close(entry.all).includes(one) ? 5 : -1
  }
  const place = (entry, words, whole) => {
    if (words.every(word => entry.low.includes(word))) {
      if (entry.low.startsWith(whole)) return 0
      if (words.every(word => (` ${entry.low}`).includes(` ${word}`))) return entry.low.includes(whole) ? 1 : 2
      return 3
    }
    if (entry.all.includes(whole)) return 4
    const both = `${entry.low} ${entry.all}`
    return words.every(word => both.includes(word)) ? 5 : -1
  }
  const apart = (a, b) => { // how many letters differ
    let row = [...Array(b.length + 1).keys()]
    for (let i = 1; i <= a.length; i++) { const next = [i]; for (let j = 1; j <= b.length; j++) next[j] = Math.min(next[j - 1] + 1, row[j] + 1, row[j - 1] + (a[i - 1] !== b[j - 1])); row = next }
    return row[b.length]
  }
  const link = ({ kind, name, page, hash, text }, words, how) => {
    const [id, title] = guide.pages[page], to = `${base}/${id}${hash ? `#${hash}` : ''}`, open = to === location.pathname + location.hash ? ' aria-current="true"' : ''
    const inside = how >= 4 && words.some(word => even(text).includes(word)) ? (() => { const low = even(text), at = Math.min(...words.map(word => low.indexOf(word)).filter(place => place >= 0)), from = at < 36 ? 0 : text.lastIndexOf(' ', at - 24) + 1; return `${from ? '… ' : ''}${lit(text.slice(from, from + 130).replace(/\s\S*$/, end => from + 130 < text.length ? ' …' : end), words)}` })() : ''
    return `<a href="${to}"${open}${how < 4 ? ' class="named"' : ''}><span>${how < 4 ? lit(name, words) : safe(name)}${kind || inside ? `<small>${kind && name !== title ? safe(title) : ''}${kind && name !== title && inside ? ': ' : ''}${inside}</small>` : ''}</span></a>`
  }
  const small = new Set(['a', 'an', 'the', 'of', 'in', 'on', 'to', 'for', 'and', 'or', 'under', 'with', 'is'])
  const asked = text => even(text.trim()).replace(/\s+/g, ' ')
  const search = (words, whole) => {
    const seen = new Set(), all = []
    for (const entry of guide.found) {
      const how = rank(entry, words, whole)
      if (how >= 0) all.push([how, entry, words])
    }
    // Few places have every word, so those with most of them follow.
    const main = [...new Set(words)].filter(word => !small.has(word) && word.length > 1)
    if (all.length < 5 && main.length > 1) for (const entry of guide.found) {
      const inName = main.filter(word => entry.low.includes(word)).length, inText = main.filter(word => entry.all.includes(word) || entry.low.includes(word)).length
      if (inName && inText * 2 >= Math.min(main.length, words.length)) all.push([9 - inText - inName / 2 + 3, entry, main])
    }
    all.sort((a, b) => a[0] - b[0] || a[1].kind - b[1].kind)
    return all.filter(([how, { page, hash, kind }]) => { const key = `${page}#${hash}${kind === 4 ? how : ''}`; if (seen.has(key) || seen.has(`${page}#${hash}`)) return false; seen.add(key); return true })
  }
  const near = whole => {
    const best = guide.found.filter(({ kind }) => kind < 2).map(entry => [Math.min(...entry.low.split(' ').map(word => apart(word, whole))), entry]).filter(([far]) => far <= Math.min(2, Math.floor(whole.length / 4))).sort((a, b) => a[0] - b[0] || a[1].kind - b[1].kind)
    return best.slice(0, 5).map(([, entry]) => entry)
  }

  const equip = find => {
    const input = $('input', find), status = $('[role="status"]', find), home = find.closest('.chapters, #finder, .layer, main'), results = $('.results', home), names = $('.names', home)
    let pause
    const clear = () => { input.value = ''; show(); input.focus() }
    const show = failed => {
      if (!input.isConnected) return
      const text = input.value.trim(), whole = asked(text), words = whole.split(' ').filter(Boolean)
      names.hidden = !!text
      results.hidden = !text
      clearTimeout(pause)
      if (!text) {
        results.replaceChildren(); status.textContent = ''
        if (history.state?.search) history.replaceState({ ...history.state, search: '' }, '')
        return
      }
      if (!guide && !failed) { // the names of the chapters are known at once
        const rows = $$('.names a:not(.part)', home).filter(row => even(row.textContent).includes(whole))
        results.innerHTML = rows.length ? `<div class="list">${rows.map(row => `<a class="named" href="${row.getAttribute('href')}"><span>${lit(row.textContent, words)}</span></a>`).join('')}</div>` : ''
        ask().then(() => show(), () => show(true))
        return
      }
      if (guide && !guide.whole && failed !== 'text') askText().then(() => { if (input.value.trim() === text) show() }, () => { if (input.value.trim() === text) show('text') })
      const all = guide ? search(words, whole) : [], list = rows => `<div class="list">${rows.join('')}</div>`, some = all.slice(0, 40)
      if (!guide) results.insertAdjacentHTML('beforeend', '<p>' + t('Search inside the chapters is not available.') + '</p><button type="button" class="again">' + t('Try again') + '</button>')
      else if (all.length) results.innerHTML = list(some.map(([how, entry, words]) => link(entry, words, how))) + (all.length > 40 ? `<p>${t('There is more. Add a word to narrow it down.')}</p>` : '')
      else if (!guide.whole && !failed) results.innerHTML = '' // nothing is said before the text has been searched
      else {
        const like = near(whole)
        results.innerHTML = `<p>${t('Nothing with “{0}”.', safe(text))}</p>${like.length ? `<section class="minor"><h3>${t('Similar names')}</h3>${list(like.map(entry => link(entry, [], 0).replace(' class="named"', '')))}</section>` : `<button type="button" class="clear">${t('Clear search')}</button>`}`
      }
      if (failed === 'text') results.insertAdjacentHTML('beforeend', '<p>' + t('Search inside the chapters is not available.') + '</p><button type="button" class="again">' + t('Try again') + '</button>')
      $('.again', results)?.addEventListener('click', () => { input.focus(); show() })
      $('.clear', results)?.addEventListener('click', clear)
      history.replaceState({ ...history.state, search: text }, '')
      if (guide?.whole) pause = setTimeout(() => { status.textContent = all.length ? t('{0} results', all.length) : t('No results') }, 700)
    }
    input.addEventListener('focus', () => askText().catch(() => {}), { once: true })
    input.addEventListener('input', () => { show(); if (home.matches('.chapters')) home.scrollTop = 0; if (home.matches('dialog')) home.scrollTop = 0 })
    home.addEventListener('keydown', event => {
      const rows = $$(results.hidden ? '.names a' : '.results a', home).filter(row => row.offsetParent), at = rows.indexOf(document.activeElement)
      if (event.isComposing || event.keyCode === 229) return
      if (event.key === 'Enter' && document.activeElement === input && input.value.trim()) { event.preventDefault(); if (matchMedia('(hover: hover)').matches) rows[0]?.click(); else input.blur() }
      else if ((event.key === 'ArrowDown' || event.key === 'ArrowUp') && (at >= 0 || document.activeElement === input)) {
        event.preventDefault()
        const to = at + (event.key === 'ArrowDown' ? 1 : -1)
        if (to < 0) input.focus(); else rows[Math.min(to, rows.length - 1)]?.focus()
      }
      else if (event.key === 'Escape' && input.value) { event.preventDefault(); event.stopPropagation(); clear() }
    })
    // Back shows the same words and the same results.
    return { input, show, names, results }
  }

  const mount = navigationType => {
    const events = new AbortController()
    const on = (type, listen, options) => addEventListener(type, listen, { ...options, signal: events.signal })
    const onPlace = listen => on('hashchange', event => { if (![event.oldURL, event.newURL].some(url => new URL(url).hash === '#about')) listen() }) // opening and closing About leads nowhere else
    /* ---------- The chapters beside the text ---------- */

    const side = $('.chapters')
    let refreshSearch, goal = null // where the list is scrolling to
    let follows = false // the opened result stays in sight, until people move through the list themselves
    // Bring a chosen row clear of the search field and its fade. A chapter comes to rest below the field with its sections under it. A section brings the next rows along. A found place moves only as far as it has to.
    const bring = (row, always) => {
      if (!wide() || !row?.offsetHeight) return
      const { scrollPaddingTop, scrollPaddingBottom } = getComputedStyle(side), now = goal ?? side.scrollTop
      const high = restingPlace(row, side) + side.scrollTop - parseFloat(scrollPaddingTop), low = high + parseFloat(scrollPaddingTop) + row.offsetHeight + parseFloat(scrollPaddingBottom) - side.clientHeight
      if (!always && now <= high + 1 && now >= low - 1) return
      const ahead = 2 * row.offsetHeight, to = row.matches('.part') ? now > high ? high - ahead : low + ahead : row.closest('.results') && now < low ? low : high
      const top = Math.max(0, Math.min(to, side.scrollHeight - side.clientHeight))
      side.scrollTo({ top, behavior: reduced() || !side.classList.contains('moving') ? 'instant' : 'smooth' })
      goal = Math.abs(top - side.scrollTop) < 1 ? null : top
    }
    if (side) {
      for (const type of ['scrollend', 'wheel', 'touchmove', 'pointerdown']) side.addEventListener(type, () => { goal = null }, { passive: true, signal: events.signal })
      for (const type of ['wheel', 'touchmove', 'focusin']) side.addEventListener(type, () => { follows = false }, { passive: true, signal: events.signal })
      const finder = equip($('.find', side)), kept = store.get('search'), place = store.get('chapters'), row = $('[aria-current="true"]', side)
      // The results stay beside the text for who opened one of them, and for who comes back to them. Any other way leads to the chapters.
      const here = () => location.pathname + location.hash, open = kept?.text && (kept.to === here() || came === 'back_forward' && history.state?.search === kept.text)
      const point = () => { for (const row of $$('a', finder.results)) row.getAttribute('href') === here() ? row.setAttribute('aria-current', 'true') : row.removeAttribute('aria-current'); follows = true; bring($('[aria-current]', finder.results)) }
      if (open) { finder.input.value = kept.text; finder.results.innerHTML = kept.html; finder.results.hidden = false; finder.names.hidden = true; side.scrollTop = kept.top; point() }
      else {
        store.set('search', null)
        if (row) {
          const from = place?.to === location.pathname ? place.at : null
          if (from !== null) side.scrollTop = row.offsetTop - from; else if (place) side.scrollTop = place.top
          bring(row)
        }
      }
      finder.results.addEventListener('click', event => { const to = event.target.closest('a')?.getAttribute('href'); if (to) store.set('search', { text: finder.input.value.trim(), html: finder.results.innerHTML, to, top: side.scrollTop }) })
      refreshSearch = () => { if (!finder.input.value) return; if (store.get('search')?.to === here()) point(); else if (document.activeElement !== finder.input) { finder.input.value = ''; finder.show(); store.set('search', null); bringPart() } }
      onPlace(refreshSearch)
      side.addEventListener('click', event => { const to = event.target.closest('.names a:not(.part)'); if (to) store.set('chapters', { to: to.pathname, at: to.offsetTop - side.scrollTop, top: side.scrollTop }) })
      on('pagehide', () => { const last = store.get('chapters'); store.set('chapters', { ...(last?.to && last.at !== undefined ? last : {}), top: side.scrollTop }) })
    }

    // The section people read, beside the text and in the sheet
    let parts, heads
    const scan = () => {
      parts = $$('.chapters .outline:not([inert]) .part, #sections a')
      heads = $$('.read > h2[id]')
      present = null
    }
    let present = null
    let foot = 0 // how much of the footer is in sight. The list beside the text ends above it
    const mark = () => {
      if ($('.foot.held')) return // the footer is not in its own place
      const shown = side ? Math.max(0, innerHeight - $('.foot').getBoundingClientRect().top) : 0, less = shown > foot
      if (shown !== foot) { foot = shown; side.style.setProperty('--foot', `${foot}px`) }
      // Only where the page is counts, also on the way to a pressed section. No section is selected through the introduction, and the last one is at the end.
      const edge = parseFloat(getComputedStyle(root).scrollPaddingTop) + 1
      const end = scrollY > 0 && innerHeight + scrollY >= root.scrollHeight - 4
      const now = end ? heads.at(-1)?.id : heads.findLast(head => head.getBoundingClientRect().top <= edge)?.id
      if (now === present) { if (less) bringPart(); return }
      present = now
      for (const part of parts) part.hash.slice(1) === present ? part.setAttribute('aria-current', part.matches('.part') ? 'location' : 'true') : part.removeAttribute('aria-current')
      bringPart()
    }
    const bringPart = () => {
      if (!side) return
      const results = $('.results', side)
      if (results.hidden) bring($('.outline:not([inert]) .part[aria-current]', side) ?? $('.names a[aria-current="true"]', side)); else if (follows) bring($('[aria-current]', results))
    }
    scan()
    if (side) { on('resize', () => { mark(); bringPart() }); on('scroll', mark, { passive: true }); mark() }

    // A rule that is gone leads to its section, and a section that is gone to the beginning.
    const aim = () => {
      let id
      try { id = decodeURIComponent(location.hash.slice(1)) } catch { return }
      if (!id || document.getElementById(id) || id === 'about') return
      const section = id.split('--')[0]
      history.replaceState(history.state, '', document.getElementById(section) ? `#${section}` : location.pathname + location.search)
      document.getElementById(section)?.scrollIntoView()
    }
    aim(); on('hashchange', aim)

    // The sheets of a phone
    const sections = $('#sections'), finder = $('#finder')
    if (sections) {
      // Keep the native dialog commands where supported, including after an article changes.
      if (!('commandForElement' in HTMLButtonElement.prototype)) on('click', event => {
        const button = event.target.closest('button[commandfor]')
        if (!button) return
        const sheet = document.getElementById(button.getAttribute('commandfor'))
        if (button.getAttribute('command') === 'close') sheet.close()
        else sheet.showModal()
      })
      drag(sections)
      sections.addEventListener('click', event => { if (event.target.closest('a')) sections.close() })
      sections.addEventListener('toggle', () => $('[aria-current]', sections)?.scrollIntoView({ block: 'center' }))
    }
    if (finder) {
      drag(finder)
      $('.names', finder).append(...$$('.chapters .names > .set-of').map(list => { const copy = list.cloneNode(true); $('.outline', copy)?.remove(); return copy }))
      const { input } = equip($('.find', finder))
      on('click', event => { if (event.target.closest('[data-search]')) { finder.showModal(); input.focus() } })
      finder.addEventListener('click', event => { if (event.target.closest('a')) finder.close() })
    }
    const first = $('main.home .find')
    if (first) {
      const { input, show } = equip(first), back = came === 'back_forward' || navigationType === 'traverse'
      input.addEventListener('focus', () => { if (!wide() && matchMedia('(pointer: coarse)').matches) setTimeout(() => first.scrollIntoView({ block: 'start', behavior: reduced() ? 'auto' : 'smooth' }), 100) })
      store.set('search', null); store.set('chapters', null)
      if (back && history.state?.search) {
        input.value = history.state.search
        const place = scrollY
        ask().then(() => { if (input.isConnected) { show(); scrollTo(0, place) } }, () => show(true))
      }
    }
    const field = () => { if (first) return $('input', first); if (side && wide()) return $('.find input', side); if (finder && !finder.open) finder.showModal(); return finder && $('input', finder) }
    on('keydown', event => { if (event.key.toLowerCase() === 'k' && (event.metaKey || event.ctrlKey) && !event.shiftKey && !event.altKey) {
      if (!$('.find')) return
      event.preventDefault()
      const seek = () => { const input = field(); input.focus(); input.select() }
      if (telling()) close()
      telling() ? on('popstate', () => setTimeout(seek), { once: true }) : seek() // Back closes About a moment later
    } })

    /* ---------- About ---------- */

    // It takes the place of the text on any page. The page below keeps its layout and its scroll, and the bar and the footer stay in sight.
    const button = $('[data-about]'), told = $('#told'), bar = $('.site'), footer = $('.foot')
    let lifted = false // the footer was further down and has come up for About
    const fit = () => { told.style.insetBlock = `${bar.offsetHeight}px ${footer.offsetHeight}px` }
    const drop = () => { footer.classList.remove('held'); lifted = false; if (side) mark() }
    const hold = (open, still) => {
      const calm = reduced()
      for (const move of footer.getAnimations()) move.cancel()
      if (open) {
        const was = footer.getBoundingClientRect().top
        footer.classList.add('held')
        lifted ||= Math.abs(footer.getBoundingClientRect().top - was) > 1
        if (lifted && !still) footer.animate({ opacity: [0, 1] }, { duration: calm ? 150 : 260, delay: calm ? 90 : 100, easing: 'ease-out', fill: 'backwards' })
      } else if (lifted && !still) footer.animate({ opacity: [1, 0] }, { duration: calm ? 90 : 140, easing: 'ease-out' }).finished.then(drop, () => {})
      else drop()
    }
    const turn = (open, still) => {
      if (open === telling()) return
      const calm = reduced()
      const main = $('main'), back = !open && !still && (told.contains(document.activeElement) || document.activeElement === document.body)
      button.setAttribute('aria-expanded', open)
      button.setAttribute('aria-label', open ? 'Close' : 'About')
      root.style.scrollbarGutter = open && innerWidth > root.clientWidth ? 'stable' : '' // the page keeps its width without its scrollbar
      root.classList.toggle('telling', open)
      hold(open, still)
      if (open) { fit(); told.scrollTop = 0 }
      if (still) { for (const layer of [main, told]) for (const move of layer.getAnimations()) move.cancel(); main.inert = open; told.inert = !open } else {
        open ? giveWay(main, told) : giveWay(told, main, true)
        // On the way back, and always without the blur, one text is gone before the other can be read, so two are never on each other.
        if (!open || calm) {
          const [gone, here] = open ? [main, told] : [told, main]
          for (const move of gone.getAnimations()) move.effect.updateTiming({ duration: calm ? 90 : 140 })
          for (const move of here.getAnimations()) move.effect.updateTiming({ delay: calm ? 90 : 100, duration: calm ? 150 : 260, fill: 'backwards' })
        }
      }
      if (open && !still) told.focus({ preventScroll: true })
      if (back) button.focus({ preventScroll: true, focusVisible: false })
    }
    const close = () => { if (history.state?.about) history.back(); else { history.replaceState(null, '', location.pathname + location.search); turn(false) } }
    on('click', event => {
      if (event.target.closest('#others a')) $('#others').hidePopover?.()
      if (!button.contains(event.target) || event.metaKey || event.ctrlKey || event.shiftKey || event.altKey) return
      event.preventDefault()
      if (telling()) close(); else { history.pushState({ about: true }, '', '#about'); turn(true) }
    })
    // A link to this very page leads to its beginning. The browser would load the page anew.
    on('click', event => {
      const link = event.target.closest?.('a[href]')
      if (!link || event.defaultPrevented || event.button || event.metaKey || event.ctrlKey || event.shiftKey || event.altKey || link.hasAttribute('download') || !['', '_self'].includes(link.target) || link.href !== location.href.split('#')[0]) return
      event.preventDefault()
      if (telling()) return close()
      if (!location.hash) { refreshSearch?.(); return scrollTo({ top: 0, behavior: reduced() ? 'instant' : 'smooth' }) }
      if (!reduced()) {
        root.style.scrollBehavior = 'smooth'
        clearTimeout(root.scrolling); root.scrolling = setTimeout(() => { root.style.scrollBehavior = '' }, 100) // as in scenes.js
      }
      location.hash = '' // the browser goes to the beginning itself and keeps the way back
      history.replaceState(history.state, '', link.href) // without the # that is left
    })
    on('popstate', () => { if (location.pathname === current) turn(location.hash === '#about') }) // on the way to another page, settle() does it
    on('keydown', event => { if (event.key === 'Escape' && telling() && !$('dialog[open], :is(:popover-open)')) close() })
    on('resize', () => { if (telling()) fit() })
    told.addEventListener('click', event => { if (event.target === told && !getSelection().toString()) close() }, { signal: events.signal })
    if (location.hash === '#about') turn(true, true)

    /* ---------- The other language ---------- */

    // The same section of the page in the other language, with nothing left over from the search in this one
    on('click', event => { if (event.target.closest('[data-language]')) store.set('search', null) })

    /* ---------- Copying ---------- */

    const say = document.body.appendChild(Object.assign(document.createElement('p'), { className: 'unseen' }))
    say.setAttribute('role', 'status')
    const copy = async (words, done) => {
      try { await navigator.clipboard.writeText(words); say.textContent = ''; requestAnimationFrame(() => { say.textContent = t('Copied') }); done(true) } catch { say.textContent = t('Could not copy.'); done(false) }
    }
    on('click', event => {
      const here = event.target.closest('.here'), from = event.target.closest('[data-copy]')
      if (here) {
        const sign = $('span', here)
        if (!event.metaKey && !event.ctrlKey && !event.shiftKey && !event.altKey) { event.preventDefault(); history.replaceState(history.state, '', here.href) } // the address is there to be shared, and the text stays under the pointer
        copy(here.href, ok => {
          const place = here.parentElement // what the address leads to lights up
          refocus(sign, () => { sign.textContent = t(ok ? 'Copied' : 'Could not copy') })
          here.classList.add('done'); place.classList.toggle('lit', ok)
          clearTimeout(here.back); here.back = setTimeout(() => { refocus(sign, () => { sign.textContent = '#' }); here.classList.remove('done'); place.classList.remove('lit') }, 1600)
        })
      } else if (from) {
        const swap = $('.swap', from)
        copy(from.dataset.copy || $('code', from.closest('.code') ?? from.parentElement).textContent, ok => {
          const last = swap.lastElementChild
          if (last.localName === 'span') last.textContent = t(ok ? 'Copied' : 'Could not copy.')
          if (ok || last.localName === 'span') swap.classList.add('on')
          clearTimeout(swap.back); swap.back = setTimeout(() => swap.classList.remove('on'), 1600)
        })
      }
    })

    // The first column of a narrow table stays while the others go under it. What gets the focus there comes to rest beside it.
    const tables = new ResizeObserver(all => {
      const found = all.map(({ target }) => { const first = $('tr > :first-child', target); return [target, first && getComputedStyle(first).position === 'sticky' ? `${parseFloat(getComputedStyle(target).paddingInlineStart) + first.offsetWidth + 4}px` : ''] })
      for (const [table, room] of found) table.style.scrollPaddingInlineStart = room
    })
    const prepare = () => {
      tables.disconnect()
      for (const table of $$('.cells, .scroll')) tables.observe(table)
    }
    prepare()

    return {
      redraw(row, links) {
        refreshSearch()
        unfold(side, row, links)
        bring(row, true)
        prepare()
        scan()
      },
      settle() { aim(); mark(); turn(location.hash === '#about', true) },
      leave() { turn(false, true) },
      remove() { events.abort(); tables.disconnect(); say.remove() },
    }
  }

  // A direct visit still works without scripts. Once here, load just the new
  // text, and the chapter list only when coming from the front page.
  const fragment = html => {
    const template = document.createElement('template')
    template.innerHTML = html
    return template.content
  }
  const describe = (url, page) => {
    document.title = page.title
    for (const meta of $$('meta[name="description"], meta[property="og:description"]')) meta.content = page.description
    $('meta[property="og:title"]').content = page.share ?? page.title
    $('meta[property="og:type"]').content = page.home ? 'website' : 'article'
    const canonical = $('link[rel="canonical"]'), at = path => new URL(path, canonical.href).href // a link element has no pathname to set, unlike an anchor
    canonical.href = at(url.pathname)
    $('meta[property="og:url"]').content = canonical.href
    for (const link of $$('link[hreflang]')) link.href = at((link.hreflang === 'ko') === korean ? url.pathname : page.other)
    $('.foot [data-language]').href = page.other
    $('link[type="text/markdown"]')?.remove()
    if (page.raw) document.head.append(Object.assign(document.createElement('link'), { rel: 'alternate', type: 'text/markdown', title: 'Markdown', href: page.raw }))
  }

  addEventListener('DOMContentLoaded', () => {
    let screen = mount()
    if (!window.navigation || !$('.book, .home > .layers')) return
    const front = base + '/', chapters = new Set(document.body.dataset.chapters.split(/\s+/))
    const change = (url, page, frame, navigationType) => {
      $('#others')?.hidePopover?.()
      screen.leave()
      const switching = !!(frame || page.home)
      if (switching) {
        screen.remove()
        $('#sections')?.remove()
        $('#finder')?.remove()
        $('main').replaceWith(fragment(page.home || frame.book))
      }
      const main = $('main')
      if (!page.home) {
        const article = fragment(page.article).querySelector('article')
        if (frame) main.append(article)
        else $('#reading').replaceWith(article)
        barTitle($('.top', article))
        const nav = $('#sections nav')
        nav.innerHTML = page.sections
        let selected
        for (const link of $$('.names a:not(.part)')) {
          if (link.pathname === url.pathname) {
            link.setAttribute('aria-current', 'true')
            if (link.closest('.chapters')) selected = link
          } else link.removeAttribute('aria-current')
        }
        if (frame) {
          const outline = document.createElement('div')
          outline.className = 'list outline'
          outline.innerHTML = page.sections
          for (const link of outline.children) link.className = 'part'
          selected.after(outline)
        } else screen.redraw(selected, nav.children)
      }
      if (switching) {
        screen = mount(navigationType)
        watchLists()
      }
      describe(url, page)
      current = url.pathname
      if (!reduced()) {
        if (frame) $('.chapters', main).classList.add('opening')
        $('#reading').classList.add('opening')
      }
    }
    navigation.addEventListener('navigate', event => {
      const url = new URL(event.destination.url), home = url.pathname === front
      if (event.navigationType === 'reload' || !event.canIntercept || event.downloadRequest != null || event.formData || url.origin !== location.origin) return
      if (current === url.pathname || !home && !chapters.has(url.pathname)) return
      event.intercept({ handler: async () => {
        try {
          const [page, frame] = await Promise.all([
            load(home ? base + '/home.json' : url.pathname + 'chapter.json', event.signal),
            current === front && load(base + '/book.json', event.signal),
          ])
          if (event.signal.aborted) return
          change(url, page, frame, event.navigationType)
          event.scroll()
          screen.settle()
        } catch {
          if (!event.signal.aborted) location.reload()
        }
      } })
    })
  })
}
