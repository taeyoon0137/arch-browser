// The two movements of Arch Changes in the app: blocks settle as they come into view, and a list of fixes opens to its height. Without this script everything is in sight and the lists still open.
{
  const root = document.documentElement
  // Set before the first paint, so no block shows and then hides.
  if (!reduced() && 'IntersectionObserver' in window) root.classList.add('revealing')

  addEventListener('DOMContentLoaded', () => {
    if (root.classList.contains('revealing')) {
      const observer = new IntersectionObserver(entries => {
        entries.filter(entry => entry.isIntersecting).map(entry => entry.target)
          .sort((a, b) => a.compareDocumentPosition(b) & Node.DOCUMENT_POSITION_FOLLOWING ? -1 : 1)
          .forEach((block, n) => {
            observer.unobserve(block)
            const holder = block.matches('.day-date') ? block.parentElement : block // the line of a day comes with its date
            holder.style.setProperty('--wait', `${n * 50}ms`)
            block.classList.add('shown')
          })
      }, { rootMargin: '0px 0px -24px 0px' })
      for (const block of document.querySelectorAll('.day-date, .version > *')) observer.observe(block)
    }

    // The other language opens at the same version.
    const languages = document.querySelectorAll('[data-language]')
    const follow = () => { for (const link of languages) link.hash = /^#v\d/.test(location.hash) ? location.hash : '' }
    follow()
    addEventListener('hashchange', follow)
  })

  const moves = new WeakMap()
  document.addEventListener('click', event => {
    const fixes = event.target.closest?.('.fixes > summary')?.parentElement
    if (!fixes || reduced()) return
    event.preventDefault()
    const body = fixes.querySelector('.fixes-body'), opens = !fixes.open || fixes.classList.contains('closing')
    // A second press turns the movement around where it is.
    const from = fixes.open ? { height: `${body.offsetHeight}px`, opacity: getComputedStyle(body).opacity } : { height: '0px', opacity: 0 }
    moves.get(fixes)?.cancel()
    fixes.open = true
    fixes.classList.toggle('closing', !opens)
    const to = opens ? { height: `${body.scrollHeight}px`, opacity: 1 } : { height: '0px', opacity: 0 }
    const move = body.animate([from, to], { duration: opens ? 280 : 220, easing: 'cubic-bezier(0.22, 1, 0.36, 1)', fill: opens ? 'none' : 'forwards' })
    moves.set(fixes, move)
    move.onfinish = () => {
      if (opens) return
      fixes.open = false
      fixes.classList.remove('closing')
      move.cancel()
    }
  })
}
