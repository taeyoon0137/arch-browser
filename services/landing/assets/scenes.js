/* Adapted from taeyoon0137/design, site/scenes.js.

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

// On entry, use the first language the browser and the guide share.
// Keep a direct link to Korean and remember only a choice made on the site.
{
  const key = 'arch-language'
  const korean = document.querySelector('link[rel="alternate"][hreflang="ko"]')
  if (korean && document.documentElement.lang === 'en' && !document.referrer.startsWith(`${location.origin}/`)) {
    let language
    try { language = localStorage.getItem(key) } catch {}
    const languages = navigator.languages?.length ? navigator.languages : [navigator.language]
    language ||= languages.map(tag => tag.toLowerCase().split('-')[0]).find(tag => tag === 'en' || tag === 'ko')
    if (language === 'ko') location.replace(new URL(korean.href).pathname + location.search + location.hash)
  }
  addEventListener('click', event => {
    const link = event.target.closest?.('[data-language]')
    if (!link || event.defaultPrevented) return
    link.search = location.search
    link.hash = location.hash
    try { localStorage.setItem(key, link.hreflang) } catch {}
  })
}

// How the site answers. The rest only watches: search, About and the present section work without it, and so does every page.
{
  const root = document.documentElement, $ = (one, within = document) => within.querySelector(one), $$ = (all, within = document) => [...within.querySelectorAll(all)]
  const wide = () => matchMedia('(width >= 56rem)').matches, plainly = event => !event.button && !event.metaKey && !event.ctrlKey && !event.shiftKey && !event.altKey
  // A movement of the tokens, for element.animate()
  const pace = name => { const [time, ...curve] = getComputedStyle(root).getPropertyValue(`--design-motion-${name}`).trim().split(/\s(?=linear|cubic|ease)/); return { duration: parseFloat(time) * (/^[\d.]+s/.test(time) ? 1000 : 1), easing: curve.join(' ') || 'ease-out' } }

  // Who comes from outside or loads the page anew. Between two pages of the site, scenes.css changes the text.
  // Everything has its place from the start and gets sharp there: the title first, then one group after the other in the order of reading, each with its heading. In a tab nobody sees yet, it waits.
  const from = document.referrer.startsWith(`${location.origin}/`), came = performance.getEntriesByType('navigation')[0]?.type
  const arrives = !reduced() && (came === 'reload' || came === 'navigate' && !from) && location.hash !== '#about'
  if (arrives) {
    root.classList.add('arriving')
    const begin = () => {
      const title = $('main.home h1')
      root.classList.add('arrives')
      if (title) read(title, 0, 40)
      // What is in sight, in its order. The bar and the list beside the text are there with the first of it.
      const groups = $$(title ? '.home #mark, .home .download, .home .find, .home .names section, .home .names > .list, .foot' : '.read > header > *, .read > :not(header), .foot').filter(group => { const box = group.getBoundingClientRect(); return box.height && box.top < innerHeight && box.bottom > 0 })
      const pause = Math.min(45, 360 / groups.length)
      groups.forEach((group, n) => { group.classList.add('comes'); group.style.setProperty('--turn', `${(title ? 160 : 0) + n * pause}ms`) })
      Promise.allSettled(document.getAnimations().filter(move => move.animationName === 'come').map(move => move.finished)).then(() => { root.classList.remove('arriving', 'arrives'); for (const group of groups) { group.classList.remove('comes'); group.style.removeProperty('--turn') } })
    }
    addEventListener('DOMContentLoaded', () => document.hidden ? document.addEventListener('visibilitychange', begin, { once: true }) : begin())
  }

  // Where a row of the list will be once the outlines above it have folded, from the top of the list
  window.restingPlace = (row, list) => $$('.outline[inert]', list).reduce((top, old) => old.compareDocumentPosition(row) & Node.DOCUMENT_POSITION_FOLLOWING ? top - old.offsetHeight : top, row.getBoundingClientRect().top - list.getBoundingClientRect().top)

  // Open the next outline while the previous one folds. The list keeps its final height
  // on the way, so it can already scroll to where the selected chapter comes to rest.
  window.unfold = (side, row, links) => {
    for (const old of $$('.outline[inert]', side)) old.remove()
    const names = $('.names', side), previous = $('.outline', side), outline = document.createElement('div')
    outline.className = 'list outline'
    for (const link of links) { const part = link.cloneNode(true); part.className = 'part'; outline.append(part) }
    row.after(outline)
    names.style.minHeight = ''
    if (reduced() || !row.offsetHeight) return previous?.remove()
    const height = previous?.offsetHeight ?? 0, next = outline.offsetHeight, timing = pace('move'), moves = []
    names.style.minHeight = `${names.offsetHeight - height}px`
    if (previous) {
      previous.inert = true
      const fold = previous.animate({ height: [height + 'px', '0px'] }, timing).finished
      fold.then(() => previous.remove())
      moves.push(fold)
    }
    if (next) moves.push(outline.animate({ height: ['0px', next + 'px'] }, timing).finished)
    Promise.allSettled(moves).then(() => { if (outline.isConnected && !outline.inert) names.style.minHeight = '' })
  }

  // On the same page, a picture of the window before and one of it afterwards
  const change = (kind, act) => {
    if (reduced() || !document.startViewTransition) return act()
    root.dataset.turn = kind
    const move = document.startViewTransition(act), over = () => { if (root.moving === move) delete root.dataset.turn }
    root.moving = move
    move.finished.then(over, over)
  }
  window.blend = act => change('blend', act)

  window.watchLists = () => {
    /* ---------- The list beside the text ---------- */

    const list = $('.chapters .names')
    if (list) requestAnimationFrame(() => requestAnimationFrame(() => list.parentElement.classList.add('moving'))) // it does not scroll smoothly to where it starts

    /* ---------- Search ---------- */

    // From letter to letter, what is still found goes to its new place if that is near. Whatever would cross the page or another row appears in its place instead, because people type faster than they watch and read the first result at once.
    for (const input of $$('.find input')) {
      const home = input.closest('.chapters, #finder, .layer, main'), results = $('.results', home), names = $('.names', home), key = row => row.getAttribute('href')
      let were = new Map() // where each row is: its place, and what is left of its way there
      const places = () => { const all = new Map(); for (const row of $$('a:not(.part)', results.hidden ? names : results).slice(0, 60)) { const box = row.getBoundingClientRect(); if (box.height && box.bottom > 0 && box.top < innerHeight && !all.has(key(row))) all.set(key(row), { x: box.x, y: box.y }) } return all }
      const from = place => { const left = place.move ? 1 - (place.move.effect.getComputedTiming().progress ?? 1) : 0; return { x: place.x + left * (place.dx ?? 0), y: place.y + left * (place.dy ?? 0) } }
      const arrange = () => {
        if (reduced()) return
        const rows = $$('a:not(.part)', results.hidden ? names : results), begins = were.size > 0, next = new Map(), move = { ...pace('move'), duration: 260 }
        let above = -Infinity
        const now = new Map(rows.slice(0, 60).map(row => [row, row.getBoundingClientRect()]))
        for (const [row, box] of now) {
          if (!box.height || box.top > innerHeight || next.has(key(row))) continue
          const place = { x: box.x, y: box.y }, was = were.get(key(row))
          next.set(key(row), place)
          const start = was && from(was), dx = start?.x - box.x, dy = start?.y - box.y
          if (was && Math.abs(dx) < 1 && Math.abs(dy) < 160 && start.y >= above) {
            above = start.y + box.height
            if (Math.abs(dy) > 1) Object.assign(place, { dx, dy, move: row.animate({ translate: [`${dx}px ${dy}px`, '0 0'] }, move) })
          } else if (begins) row.animate({ opacity: [0, 1] }, { duration: 140, delay: next.size > 1 ? 80 : 0, easing: 'ease-out', fill: 'backwards' })
        }
        were = next
        if (!rows.length && results.firstElementChild && !results.dataset.empty) results.animate({ opacity: [0, 1], filter: ['blur(6px)', 'blur(0)'] }, { duration: 250, easing: 'ease-out' })
        rows.length ? delete results.dataset.empty : results.dataset.empty = ''
      }
      const note = () => { were = places() }
      input.addEventListener('beforeinput', note)
      input.addEventListener('focus', note)
      // This runs before the browser draws what has changed.
      new MutationObserver(arrange).observe(results, { childList: true, subtree: true, attributes: true, attributeFilter: ['hidden'] })
    }

  }

  // The bar and the footer are as wide as the window on the first page and as wide as the text in a chapter. One spring moves both,
  // so their edges stay in line. Turned around on its way, it goes on from the width and the speed it has, also in another document.
  const watchWidth = () => {
    const wideNow = () => $('.site').getBoundingClientRect().width, hold = size => { for (const end of $$('.site, .foot')) end.style.maxWidth = size }
    let width = 0, goal = 0, speed = 0, response = 0, frame = 0, last = 0
    const rest = () => { cancelAnimationFrame(frame); frame = speed = response = last = 0; width = goal; hold('') }
    const step = now => {
      const [left, fast] = spring(width - goal, speed, response)(last ? Math.min(now - last, 32) : 0) // a slow frame does not make it leap
      if (reduced() || Math.abs(left) < .5 && Math.abs(fast) < .01) return rest()
      last = now; width = goal + left; speed = fast
      hold(`${width}px`)
      frame = requestAnimationFrame(step)
    }
    const aim = turned => {
      if (frame) width = wideNow()
      hold('')
      goal = wideNow()
      const way = Math.abs(goal - width)
      if (reduced() || !frame && (!turned || way < 1)) return rest() // at rest it follows the window at once
      // The response of motion.move up to 120 px. Beyond that it grows with the root of the way, so a long way starts no harder than a short one.
      response = Math.max(response, 350, 350 * Math.sqrt(way / 120))
      hold(`${width}px`)
      frame ||= requestAnimationFrame(step)
    }
    addEventListener('DOMContentLoaded', () => {
      if (!$('.site')) return
      aim()
      new MutationObserver(() => aim(true)).observe(document.body, { childList: true }) // guide.js puts in another main, and this runs before the browser draws it
      new ResizeObserver(() => aim()).observe(document.body)
    })
    // The next document takes over before its first picture. One that comes back from memory does so too.
    addEventListener('pagehide', () => { try { sessionStorage.setItem('bar', JSON.stringify([width, speed, response])) } catch {} })
    addEventListener('pagereveal', event => {
      let were = null
      try { were = JSON.parse(sessionStorage.getItem('bar')); sessionStorage.removeItem('bar') } catch {}
      if (!were?.[0] || !event.viewTransition || !$('.site')) return
      rest();
      [width, speed, response] = were
      aim(true)
    })
  }
  watchWidth()

  addEventListener('DOMContentLoaded', () => {
    watchLists()
    /* ---------- To another place on the same page ---------- */

    // A section chosen in the table of contents is reached by scrolling, however far it is, so people see which way it lies. Any other place is, if it is near.
    addEventListener('click', event => {
      const link = event.target.closest('a[href*="#"]'), contents = link?.matches('.chapters .part, #sections a')
      if (!link || !$('.read') || !plainly(event) || event.defaultPrevented || !contents && link.closest('dialog, .here') || link.pathname !== location.pathname || reduced()) return
      const goal = document.getElementById(decodeURIComponent(link.hash.slice(1)))
      if (!goal || !contents && Math.abs(goal.getBoundingClientRect().top) >= innerHeight * 1.1) return
      root.style.scrollBehavior = 'smooth'
      clearTimeout(root.scrolling); root.scrolling = setTimeout(() => { root.style.scrollBehavior = '' }, 100) // it has begun by then, and a wheel takes over
    })

    // A link that is pressed and pulled is let go, like every other control. Nobody drags the name of a chapter somewhere.
    addEventListener('dragstart', event => { if (event.target.closest?.('.site a, .list > a, .panel > a, .here, a.main, .icon')) event.preventDefault() })
  })
}
