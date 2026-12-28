// Render the same dated releases that ship with Arch. Pending changesets stay private.
import { copyFileSync, existsSync, mkdirSync, readFileSync } from 'node:fs'
import { join } from 'node:path'

export function changes(resources, out, ko, escape) {
  const folder = ko ? join(resources, 'ko.lproj') : resources
  const source = readFileSync(join(folder, 'WhatsNew.md'), 'utf8').replace(/<!--[\s\S]*?-->/g, '')
  const days = []
  let release, feature, inParagraph = false
  for (const raw of source.split('\n')) {
    const line = raw.trim()
    const continues = inParagraph
    inParagraph = false
    if (!line) continue
    if (line.startsWith('## ')) days.push({ date: line.slice(3), versions: [] })
    else if (line.startsWith('### ')) {
      release = { number: line.slice(4), summary: [], features: [], fixes: [] }
      days.at(-1).versions.push(release)
      feature = null
    } else if (line.startsWith('#### ')) {
      feature = { title: line.slice(5), paragraphs: [], steps: [] }
      release.features.push(feature)
    } else if (line.startsWith('* ')) release.summary.push(line.slice(2))
    else if (line.startsWith('- ')) release.fixes.push(line.slice(2))
    else if (line.startsWith('> ')) feature.steps.push(line.slice(2))
    else if (line.startsWith('^ ')) feature.credit = line.slice(2)
    else if (line.startsWith('![')) {
      const image = line.match(/^!\[.*\]\(([a-z0-9-]+)\)$/)
      if (!image) throw Error('Invalid release image: ' + line)
      feature.image = image[1]
    } else {
      // Lines without an empty one between them are one paragraph, as in the app.
      if (continues) feature.paragraphs.push(feature.paragraphs.pop() + ' ' + line)
      else feature.paragraphs.push(line)
      inParagraph = true
    }
  }

  const screenshot = (name, mode) => {
    const file = 'WhatsNew-' + name + '-' + mode + '.png'
    const local = ko && existsSync(join(folder, file))
    const to = local ? 'ko/changes/images' : 'changes/images'
    mkdirSync(join(out, to), { recursive: true })
    const path = join(local ? folder : resources, file)
    copyFileSync(path, join(out, to, file))
    // Reserve the PNG's dimensions before lazy loading so a version link stays in place.
    const png = readFileSync(path)
    return `src${mode === 'dark' ? 'set' : ''}="/${to}/${file}" width="${png.readUInt32BE(16)}" height="${png.readUInt32BE(20)}"`
  }
  // The inline Markdown the app draws. The text is escaped first, so the notes cannot add markup.
  const inline = text => escape(text).split(/`([^`]+)`/).map((part, n) => n % 2 ? `<code>${part}</code>` : part
    .replace(/\[([^\]]+)\]\((https:\/\/[^)\s]+)\)/g, '<a href="$2">$1</a>')
    .replace(/\*\*(.+?)\*\*/g, '<strong>$1</strong>')
    .replace(/\*([^*\s](?:[^*]*[^*\s])?)\*/g, '<em>$1</em>')).join('')
  // Safari needs the role, because the lists draw their own bullets.
  const list = lines => '<ul role="list">' + lines.map(line => '<li>' + inline(line) + '</li>').join('') + '</ul>'
  const item = ({ title, image, credit, paragraphs, steps }) => `<article class="item">
    <h3>${escape(title)}</h3>
    ${image ? `<figure><picture>
      <source media="(prefers-color-scheme: dark)" ${screenshot(image, 'dark')}>
      <img loading="lazy" decoding="async" alt="${escape(title)}" ${screenshot(image, 'light')}>
    </picture>${credit ? `<figcaption>${inline(credit)}</figcaption>` : ''}</figure>` : ''}
    ${paragraphs.map(text => `<p>${inline(text)}</p>`).join('')}
    ${steps.length ? `<div class="note-box note-guide"><h4 class="note-name">${ko ? '사용법' : 'How to Use'}</h4>${steps.map(step => `<p>${inline(step)}</p>`).join('')}</div>` : ''}
  </article>`
  // The names are those of the app. A closed list says how many fixes it holds.
  const corrections = lines => {
    const label = open => ko ? `수정 사항 ${lines.length}개 ${open ? '숨기기' : '보기'}` : `${open ? 'Hide' : 'Show'} ${lines.length} ${lines.length === 1 ? 'Fix' : 'Fixes'}`
    return `<details class="fixes"><summary><span class="show">${label(false)}</span><span class="hide">${label(true)}</span><span class="note-name">${ko ? '수정' : 'Fixes'}</span></summary><div class="fixes-body">${list(lines)}</div></details>`
  }
  const version = ({ number, summary, features, fixes }) => {
    const id = 'v' + escape(number)
    return `<section class="version" id="${id}">
      <h2><a href="#${id}">${ko ? '버전' : 'Version'} ${escape(number)}</a></h2>
      ${summary.length ? `<div class="note-box sum"><h3 class="note-name">${ko ? '요약' : 'Summary'}</h3>${list(summary)}</div>` : ''}
      ${features.map(item).join('')}
      ${fixes.length ? corrections(fixes) : ''}
    </section>`
  }
  return '<div class="timeline">' + days.map(({ date, versions }) => {
    const parts = date.match(/^(\d{4})\. (\d{1,2})\. (\d{1,2})\.$/)
    if (!parts) throw Error('Invalid release date: ' + date)
    const day = [parts[1], parts[2].padStart(2, '0'), parts[3].padStart(2, '0')].join('-')
    return `<section class="day" aria-labelledby="d${day}">
    <time class="day-date" id="d${day}" datetime="${day}">${escape(date)}</time>
    <div class="day-versions">${versions.map(version).join('')}</div>
  </section>`
  }).join('') + '</div>'
}
